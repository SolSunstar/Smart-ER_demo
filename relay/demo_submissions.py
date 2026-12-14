"""Bounded, in-memory receiver for fictional Smart-ER reports. No outbound HTTP."""
import datetime
import re
import threading

RIDERS = ('R-001', 'R-002')
BASE = {'event', 'tripToken', 'driverToken', 'reportedBy', 'status'}


class SubmissionStore:
    def __init__(self, limit=1000):
        self.limit = limit
        self.lock = threading.Lock()
        self.records = {}
        self.retired = {}  # Bounded deduplication history for cleared reports.

    # Allowlist event fields to keep tokens/addresses/explanations out of this
    # demonstration evidence log. The key below deduplicates per reporting role.
    def add(self, data):
        if not isinstance(data, dict):
            return 400, {'error': 'Invalid submission'}
        event = data.get('event')
        trip = data.get('tripToken')
        role = data.get('reportedBy')
        rider = data.get('riderToken')
        if (not isinstance(trip, str) or not re.fullmatch(r'DEMO-[0-9a-f]{12}', trip)
                or data.get('driverToken') != 'D-001' or role not in ('driver', 'rider')):
            return 400, {'error': 'Invalid demo identifiers'}
        if event == 'handshake_confirmed':
            valid = (set(data) == BASE | {'riderToken'} and rider in RIDERS
                     and data.get('status') == 'confirmed')
        elif event == 'ride_completed':
            elapsed = data.get('elapsedSeconds')
            valid = (set(data) == BASE | {'riderToken', 'elapsedSeconds', 'simulated'}
                     and rider in RIDERS and data.get('status') == 'completed'
                     and data.get('simulated') is True and type(elapsed) is int
                     and 0 <= elapsed <= 86400)
        elif event == 'commute_cancelled':
            affected = data.get('affectedRiderTokens')
            onboard = data.get('onboardRiderTokens')
            valid = (set(data) == BASE | {'affectedRiderTokens', 'onboardRiderTokens',
                                        'beforeDeparture', 'simulated'}
                     and role == 'driver' and data.get('status') == 'cancelled'
                     and data.get('simulated') is True and type(data.get('beforeDeparture')) is bool
                     and self.valid_riders(affected) and self.valid_riders(onboard)
                     and all(r in affected for r in onboard))
        else:
            valid = False
        if not valid:
            return 400, {'error': 'Invalid or unexpected submission fields'}
        key = (trip, event, role, rider)
        with self.lock:
            previous = self.records.get(key) or self.retired.get(key)
            if previous is not None:
                if previous['payload'] != data:
                    return 409, {'error': 'Conflicting duplicate'}
                return 200, {'status': 'duplicate', 'id': previous['id']}
            if len(self.records) >= self.limit:
                return 503, {'error': 'Demo receiver full; reset submissions between demos'}
            item = {'id': len(self.records) + 1,
                    'receivedAt': datetime.datetime.now(datetime.timezone.utc).isoformat(),
                    'payload': data}
            self.records[key] = item
            return 201, {'status': 'received', 'id': item['id']}

    @staticmethod
    def valid_riders(value):
        return (isinstance(value, list) and len(value) <= len(RIDERS)
                and all(r in RIDERS for r in value) and len(set(value)) == len(value))

    def snapshot(self):
        with self.lock:
            return list(self.records.values())

    def clear(self):
        """Clear the visible log atomically, keeping recent duplicate protection."""
        with self.lock:
            count = len(self.records)
            self.retired.update(self.records)
            while len(self.retired) > self.limit:
                self.retired.pop(next(iter(self.retired)))
            self.records.clear()
            return count
