"""Smart-ER demo relay: in-memory, loopback by default; opt-in trusted LAN."""
import argparse
import copy
import json
import html
import secrets
from urllib.parse import parse_qs
import threading
import time
import uuid
import erh_policy
import erh_destinations
import erh_home_tokens
import erh_dispatch
from demo_submissions import SubmissionStore
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

RELAY_PROTOCOL = 'phase7-demo-v1'

PARTICIPANTS = ('D-001', 'R-001', 'R-002')
RIDERS = PARTICIPANTS[1:]
# Each entry is a leg ending at the corresponding stop. Simulated seconds.
DURATIONS = {1: 720, 2: 180, 3: 900, 4: 720}
SCHEDULED_PICKUPS = {'R-001': DURATIONS[1], 'R-002': DURATIONS[1] + DURATIONS[2]}
PICKUPS = {1: 'R-001', 2: 'R-002'}
DROPOFFS = {3: 'R-002', 4: 'R-001'}
TTL = 1800
GRACE = 300
MAX_DELAY = 300
CONFIRM_WINDOW = 300
ARRIVAL_NOTICE_WINDOW = 300  # Simulated seconds before each individual pickup.
NOTICE_SKIP_LEAD = 5  # Legacy alert-only command.
PICKUP_DEMO_LEAD = 10  # Five seconds for notification polling before BLE becomes eligible.
# Wall-clock seconds, not simulated journey time.
RESET_MIN_WAIT = 10
RESET_FALLBACK = 45

# The authoritative state machine for one simulated commute. All mutations
# from HTTP requests and periodic reset work are serialized with TRIP.lock.
# Participant IDs are demo identifiers, not authenticated user identities.
class Trip:
    def __init__(self, clock=time.monotonic):
        self.clock = clock
        self.lock = threading.Lock()
        self.reset()

    # Allocate a fresh trip identity and new per-rider state. A driver reset
    # must not discard an unresolved archived recovery session.
    def reset(self, preserve_recovery=False):
        if not preserve_recovery:
            self.recovery_trip = None
            self.recovery_riders = set()
        self.token = 'DEMO-' + uuid.uuid4().hex[:12]
        self.revision = 0
        self.stage = 0  # 0 ready, 1..4 travelling to stop, 5 complete
        self.elapsed = 0
        self.leg_elapsed = 0
        self.movement_elapsed = 0
        self.delay_remaining = 0
        self.durations = DURATIONS.copy()
        self.riders = {r: {'status': 'waiting', 'pickedAt': None, 'droppedAt': None,
                           'riderConfirmed': False, 'driverConfirmed': False,
                           'confirmationRequested': False, 'arrivalNoticeReached': False,
                           'graceStart': None, 'graceSkipped': False} for r in RIDERS}
        self.visited = [0]
        self.leg_base = 0
        self.messages = []
        self.message_ids = set()
        self.delay_used = 0
        self.reports = {r: set() for r in RIDERS}
        # Reserve one external completion POST per trip, passenger and reporter.
        self.completion_claims = {}
        self.driver_cancellation = None
        self.pending_cancellation = set()
        # Private, per-trip evidence; not included in snapshots or Webhook reports.
        self.erh_driver_reasons = {}
        self.erh_bookings = {}
        self.cancellation_claim_id = None
        self.completion_acks = set()
        self.finished_at = None
        self.seen = {}
        self.last_tick = self.last_activity = self.clock()

    @property
    def auto_reset_pending(self):
        # A missed pickup still has an active ERH recovery flow. Do not erase it.
        return self.stage == 5 and all(r['status'] in ('completed', 'cancelled')
                                       for r in self.riders.values())

    def reset_cancelled_driver(self):
        # Keep the old trip (including claims and messages) separate from the
        # new driver session. There can only be one unresolved recovery trip.
        old = copy.copy(self)
        old.recovery_trip = None
        old.recovery_riders = set()
        self.recovery_trip = old
        self.recovery_riders = {r for r in RIDERS
            if r in old.pending_cancellation or old.riders[r]['status'] in ('driver_cancelled', 'missed') or
            (old.riders[r]['status'] == 'completed' and r not in old.completion_acks)}
        self.reset(preserve_recovery=True)
        return True

    def for_participant(self, participant):
        if participant in self.recovery_riders and self.recovery_trip is not None:
            return self.recovery_trip
        return self

    def view(self, participant, notifications=False):
        self.last_activity = self.clock()
        selected = self.for_participant(participant)
        result = (selected.notifications(participant) if notifications
                  else selected.snapshot(participant))
        if not notifications and selected is not self:
            result['recoveryArchived'] = True
        return result

    def dispatch(self, path, participant, data):
        # Old claims remain valid after driver reset. Never apply an old
        # command to a new trip, even when the participant token is reused.
        self.last_activity = self.clock()
        old = self.recovery_trip
        if path == '/command' and data.get('action') == 'release_recovery':
            if old is None or data.get('tripToken') != old.token or participant not in self.recovery_riders:
                return 409, {'error': 'Recovery session unavailable'}
            if old.riders[participant]['status'] not in ('driver_cancelled', 'missed', 'cancelled'):
                return 403, {'error': 'Finish the completion notice first'}
            self.recovery_riders.remove(participant)
            self.revision += 1
            return 200, self.snapshot(participant)
        selected = self.for_participant(participant)
        if selected is old and path == '/message':
            return 409, {'error': 'Previous commute conversation closed'}
        if (old is not None and data.get('tripToken') == old.token
                and path in ('/completion_claim', '/cancellation_claim')):
            selected = old
        # Delayed cancellation acknowledgement is harmless after driver reset.
        if (old is not None and participant == 'D-001' and path == '/completion_ack'
                and data.get('tripToken') == old.token):
            return 200, {'acknowledged': True, 'reset': True}
        operation = {'/command': selected.command, '/pickup': selected.pickup,
                     '/message': selected.message, '/completion_claim': selected.completion_claim,
                     '/completion_ack': selected.completion_ack,
                     '/cancellation_claim': selected.cancellation_claim,
                     '/erh_assess': selected.erh_assess,
                     '/erh_options': selected.erh_options,
                     '/erh_destination': selected.erh_destination,
                     '/erh_book': selected.erh_book,
                     '/erh_tracking': selected.erh_tracking}[path]
        status, result = operation(participant, data)
        if (status == 200 and selected is old and path == '/completion_ack'
                and participant in self.recovery_riders):
            self.recovery_riders.remove(participant)
            self.revision += 1
        if status == 200 and selected is old and path == '/command':
            result['recoveryArchived'] = True
        return status, result

    def maybe_auto_reset(self):
        if self.driver_cancellation is not None and self.finished_at is not None:
            age = self.clock() - self.finished_at
            if 'D-001' in self.completion_acks or age >= RESET_FALLBACK:
                return self.reset_cancelled_driver()
            return False
        if not self.auto_reset_pending or self.finished_at is None:
            return False
        age = self.clock() - self.finished_at
        required = {'D-001'} | {r for r in RIDERS if self.riders[r]['status'] == 'completed'}
        if age >= RESET_FALLBACK or (age >= RESET_MIN_WAIT and required <= self.completion_acks):
            old_token = self.token
            self.reset()
            print(f'Demo automatically reset: {old_token} -> {self.token}', flush=True)
            return True
        return False

    def completion_ack(self, participant, data):
        # No revision check: multiple phones can finish their independent notices.
        if data.get('tripToken') != self.token:
            return 409, {'error': 'Wrong trip'}
        if participant == 'D-001':
            if self.stage != 5:
                return 409, {'error': 'Commute not completed'}
        elif participant not in RIDERS or self.riders[participant]['status'] != 'completed':
            return 409, {'error': 'Ride not completed'}
        self.completion_acks.add(participant)
        # Archived rider acknowledgements must not create another demo.
        reset = self.maybe_auto_reset() if self.driver_cancellation is None or participant == 'D-001' else False
        return 200, {'acknowledged': True, 'reset': reset}

    def expire(self):
        if self.clock() - self.last_activity >= TTL:
            self.reset()

    def planned(self):
        return [i for i in range(self.stage if self.stage else 1, 5)
                if ((i in PICKUPS and self.riders[PICKUPS[i]]['status'] == 'waiting') or
                    (i in DROPOFFS and self.riders[DROPOFFS[i]]['status'] in ('waiting', 'onboard')))]

    def base_duration(self, start, target):
        if target == start + 1:
            return DURATIONS[target]
        # Illustrative direct-route travel times (not live traffic).
        return {(0, 2): 780, (0, 3): 900, (0, 4): 1080,
                (1, 3): 900, (1, 4): 1080, (2, 4): 1020}.get((start, target), DURATIONS[target])

    # Advance to the next required stop, skipping cancelled pickups and
    # excluding their drop-offs. Visited stops remain useful for impact estimates.
    def _next_leg(self, reached=True):
        if reached and self.stage in DURATIONS and self.visited[-1] != self.stage:
            self.visited.append(self.stage)
        self.stage += 1
        options = self.planned()
        self.stage = options[0] if options else 5
        if self.stage == 5:
            self.finished_at = self.clock()
        self.leg_elapsed = self.movement_elapsed = self.delay_remaining = 0
        self.delay_used = 0
        self.leg_base = self.base_duration(self.visited[-1], self.stage) if self.stage in DURATIONS else 0
        if self.stage in DURATIONS:
            self.durations[self.stage] = self.leg_base
        self.last_tick = self.clock()
        self.revision += 1

    def _start_grace(self, token):
        record = self.riders[token]
        if record['graceStart'] is None:
            record['graceStart'] = self.clock()
            self.revision += 1

    def grace_remaining(self, record):
        if record['graceStart'] is None:
            return None
        if record['graceSkipped']:
            return 0
        return max(0, GRACE - int(self.clock() - record['graceStart']))

    def _message(self, sender, recipient, text, kind="chat"):
        self.messages.append({'id': uuid.uuid4().hex, 'from': sender, 'to': recipient, 'text': text, 'kind': kind})
        self.messages = self.messages[-200:]

    # Simulated time drives ETAs, wait thresholds and automatic stop changes;
    # it is distinct from the monotonic clock used to advance the simulation.
    def _advance_time(self, seconds):
        if self.stage not in DURATIONS:
            return
        delta = min(max(0, seconds), self.durations[self.stage] - self.leg_elapsed)
        self.leg_elapsed += delta
        held = min(delta, self.delay_remaining)
        self.delay_remaining -= held
        self.movement_elapsed += delta - held
        self.elapsed += delta
        if self.stage in PICKUPS and self.remaining == 0:
            self._start_grace(PICKUPS[self.stage])
        if self.stage in DROPOFFS and self.remaining == 0:
            rider = self.riders[DROPOFFS[self.stage]]
            rider.update(status='completed', droppedAt=self.elapsed)
            self._next_leg()

    def tick(self):
        now = self.clock()
        delta = int(now - self.last_tick)
        if delta > 0:
            self.last_tick += delta
            # At a pickup stop the vehicle can wait while passengers already
            # onboard continue accruing simulated ride time.
            waiting_extra = max(0, delta - self.remaining) if self.stage in PICKUPS else 0
            self._advance_time(delta)
            self.elapsed += waiting_extra
            self._check_max_wait()

    def _check_max_wait(self):
        if self.stage == 0:
            return
        for token, scheduled in SCHEDULED_PICKUPS.items():
            record = self.riders[token]
            pickup = 1 if token == 'R-001' else 2
            # Departure offers readiness immediately. Retain the window fallback
            # and never revoke an offered confirmation if ETA increases.
            if record['status'] == 'waiting' and not record['confirmationRequested'] and self.eta(pickup) <= CONFIRM_WINDOW:
                record['confirmationRequested'] = True
                self.revision += 1
            if (self.stage in PICKUPS and record['status'] == 'waiting'
                    and record['driverConfirmed'] and 0 < self.eta(pickup) <= ARRIVAL_NOTICE_WINDOW):
                record['arrivalNoticeReached'] = True
            if token not in self.pending_cancellation and self.riders[token]['status'] == 'waiting' and self.elapsed >= scheduled + MAX_DELAY:
                self._start_grace(token)

    @property
    def remaining(self):
        return self.durations[self.stage] - self.leg_elapsed if self.stage in DURATIONS else 0

    @property
    # Exactly one waiting rider is eligible for a pickup handshake at a time.
    def eligible(self):
        token = PICKUPS.get(self.stage)
        if token and self.remaining <= 5:
            record = self.riders[token]
            if record['status'] == 'waiting' and record['riderConfirmed'] and record['driverConfirmed']:
                return token
        return None

    def eta(self, target):
        if self.stage > target or self.stage == 5:
            return 0
        options = self.planned()
        if target not in options:
            return 0
        seconds = 0
        start = self.visited[-1]
        for stop in options:
            seconds += self.remaining if stop == self.stage else self.base_duration(start, stop)
            if stop == target:
                return seconds
            start = stop
        return seconds

    def next_arrival_notice(self):
        """Next upcoming five-minute threshold reachable on this leg.

        Keep the next skip blocked during the final five seconds, so a second
        tap cannot skip the first notification. Natural progression works too.
        """
        if self.stage not in PICKUPS:
            return None
        for stop, token in PICKUPS.items():
            record = self.riders[token]
            if (record['status'] != 'waiting' or not record['driverConfirmed']
                    or record['arrivalNoticeReached'] or stop < self.stage):
                continue
            seconds = self.eta(stop) - ARRIVAL_NOTICE_WINDOW
            if seconds > 0 and max(0, seconds - NOTICE_SKIP_LEAD) <= self.remaining:
                return {'riderToken': token, 'secondsUntilNotice': seconds,
                        'canSkip': seconds > NOTICE_SKIP_LEAD}
        return None

    def _reveal_cancellation(self, token):
        record = self.riders[token]
        self.pending_cancellation.discard(token)
        was_onboard = record['status'] == 'onboard'
        record.update(status='driver_cancelled', driverConfirmed=False)
        self._message('D-001', token,
            'Your driver cannot complete your ride. Arrange a safe stop before continuing.' if was_onboard else
            'Your driver cancelled your scheduled ride. No pickup will take place.', 'commute_cancelled')

    def _awaiting_response(self, participant):
        return (participant in RIDERS and self.riders[participant]['status'] == 'waiting'
                and not self.riders[participant]['riderConfirmed'])

    # Build the participant’s view. Mask departure and cancellation context
    # while participation is pending, even if the driver has already cancelled.
    def snapshot(self, participant):
        self.tick()
        self._check_max_wait()
        now = self.clock()
        self.last_activity = now
        self.seen[participant] = now
        riders = {}
        for token, pickup, dropoff in [('R-001', 1, 4), ('R-002', 2, 3)]:
            record = self.riders[token]
            grace = self.grace_remaining(record)
            riders[token] = {**{k: v for k, v in record.items() if k != 'graceStart'},
                             'pickupEta': self.eta(pickup), 'dropoffEta': self.eta(dropoff),
                             'graceRemaining': grace, 'erAvailable': (record['status'] == 'driver_cancelled' or
                                 (record['status'] in ('waiting', 'missed') and grace == 0)),
                             'reports': sorted(self.reports[token])}
        awaiting = self._awaiting_response(participant)
        return {'relayProtocol': RELAY_PROTOCOL, 'participationPending': awaiting,
                'tripToken': self.token, 'revision': self.revision,
                'stage': 0 if awaiting else self.stage, 'elapsedSeconds': 0 if awaiting else self.elapsed,
                'autoResetPending': self.auto_reset_pending,
                'recoveryPendingRiders': sorted(self.recovery_riders) if participant == 'D-001' else [],
                'driverCancellation': self.driver_cancellation if participant == 'D-001' else None,
                'nextArrivalNotice': self.next_arrival_notice() if participant == 'D-001' else None,
                'completionAcknowledged': participant in self.completion_acks,
                'remainingSeconds': 0 if awaiting else self.remaining,
                'legDuration': 0 if awaiting else self.durations.get(self.stage, 0), 'delayAvailable': self.delay_used < MAX_DELAY,
                'vehicleRemaining': 0 if awaiting else max(0, self.leg_base - self.movement_elapsed),
                'vehicleDuration': 0 if awaiting else self.leg_base, 'legStart': 0 if awaiting else self.visited[-1],
                'routeStops': [0, 1, 2, 3, 4] if awaiting else self.visited + self.planned(),
                'messages': [m for m in self.messages if participant in (m['from'], m['to'])
                             and not (awaiting and m['kind'] in ('departure', 'driver_late', 'commute_cancelled'))],
                'eligibleRider': None if awaiting else self.eligible, 'riders': riders,
                'online': [p for p in PARTICIPANTS if now - self.seen.get(p, -1e9) <= 6]}

    # Android background monitors receive bounded alerts from this view.
    # Suppress departure/cancellation alerts until the rider has responded.
    def notifications(self, participant):
        state = self.snapshot(participant)
        titles = {'rider_confirmed': 'Pickup confirmed', 'rider_cancelled': 'Pickup cancelled',
                  'departure': 'Your driver is on their way', 'missed_pickup': 'Pickup missed',
                  'driver_late': 'Driver running late', 'driver_cancelled': 'Driver unable to pick you up',
                  'commute_cancelled': 'Driver cancelled the ride',
                  'chat': 'New Smart-ER message'}
        names = {'D-001': 'Alex M.', 'R-001': 'Jordan K.', 'R-002': 'Taylor R.'}
        alerts = []
        if self._awaiting_response(participant) and self.riders[participant]['confirmationRequested']:
            alerts.append({'id': f'participation-request-{participant}', 'title': 'Confirm your scheduled pickup',
                           'body': 'Will you be at your scheduled pickup? Open Smart-ER to respond.',
                           'kind': 'confirmation_requested'})
        for message in state['messages']:
            if message['to'] != participant:
                continue
            kind = message.get('kind', 'chat')
            if (participant in RIDERS and state['riders'][participant]['status'] == 'driver_cancelled'
                    and kind in ('departure', 'driver_late')):
                continue  # Do not deliver obsolete approach alerts after a cancellation.
            body = message['text']
            if kind in ('rider_confirmed', 'rider_cancelled', 'chat'):
                body = f"{names[message['from']]}: {body}"
            if kind == 'departure':
                body = 'Open Smart-ER to view your confirmed scheduled pickup.'
            alerts.append({'id': message['id'], 'title': titles.get(kind, titles['chat']),
                           'body': body, 'kind': kind})
        if participant in RIDERS:
            record = state['riders'][participant]
            # A stable per-trip ID lets the Android monitor deliver this at most
            # once per rider, even if the ETA rises and later falls again.
            # Only advertise while approaching an active, uncompleted pickup.
            if (state['stage'] in PICKUPS and record['status'] == 'waiting'
                    and record['driverConfirmed'] and record['riderConfirmed']
                    and 0 < record['pickupEta'] <= ARRIVAL_NOTICE_WINDOW):
                alerts.append({'id': f'arriving-soon-{participant}',
                               'title': 'Carpool arriving soon',
                               'body': 'Your Carpool is almost at the Pick Up',
                               'kind': 'arriving_soon'})
            if record['erAvailable'] and not self._awaiting_response(participant):
                alerts.append({'id': 'erh-available', 'title': 'Emergency Ride Home available',
                               'body': 'Open Smart-ER to review your recovery options.', 'kind': 'erh_available'})
        return {'relayProtocol': RELAY_PROTOCOL, 'tripToken': state['tripToken'], 'alerts': alerts}

    def command(self, participant, data):
        self.tick()
        action = data.get('action')
        revision = data.get('revision')
        # Each rider's confirmation or cancellation is independent and
        # idempotent. Unrelated revisions must not invalidate these actions.
        # Keep the same-trip and current rider-state checks below.
        independent_response = (action in ('confirm_rider', 'cancel_rider') and participant in RIDERS
                                and type(revision) is int and 0 <= revision < self.revision)
        driver_cancel = (action == 'cancel_commute' and participant == 'D-001'
                         and type(revision) is int and 0 <= revision <= self.revision)
        if data.get('tripToken') != self.token or (revision != self.revision and not independent_response and not driver_cancel):
            return 409, {'error': 'Stale command; refresh state'}
        token = data.get('riderToken') if participant == 'D-001' else participant
        record = self.riders.get(token)
        if action == 'confirm_rider' and participant in RIDERS and record['status'] == 'waiting' and (self.stage == 0 or record['confirmationRequested']):
            if not record['riderConfirmed']:
                record['riderConfirmed'] = True
                self._message(token, 'D-001', 'I will be at the pickup spot.', 'rider_confirmed')
                if token in self.pending_cancellation:
                    self._reveal_cancellation(token)
                elif self.stage in PICKUPS and record['driverConfirmed']:
                    self._message('D-001', token, 'Your driver is on their way.', 'departure')
                self.revision += 1
        elif action == 'cancel_rider' and participant in RIDERS:
            if record['status'] == 'cancelled':
                # A retry of a successful cancellation does not send another notice.
                return 200, self.snapshot(participant)
            if record['status'] != 'waiting' or self.reports[token]:
                return 403, {'error': 'Pickup cancellation is no longer available'}
            record['status'] = 'cancelled'
            self.pending_cancellation.discard(token)
            self._message(token, 'D-001', 'I have cancelled my pickup.', 'rider_cancelled')
            self.revision += 1
            if PICKUPS.get(self.stage) == token:
                self._next_leg(reached=False)
        elif action == 'skip_grace' and participant in RIDERS and record['status'] in ('waiting', 'missed') and record['graceStart'] is not None:
            record['graceSkipped'] = True
            self.revision += 1
        elif participant != 'D-001':
            return 403, {'error': 'Action unavailable for this rider'}
        elif action == 'cancel_commute':
            if self.recovery_riders:
                return 409, {'error': 'Waiting for riders to finish previous recovery'}
            if self.driver_cancellation is not None:
                return 200, self.snapshot(participant)  # lost response / repeated tap
            affected = [r for r in RIDERS if self.riders[r]['status'] in ('waiting', 'onboard')]
            if self.stage == 5 or not affected:
                return 409, {'error': 'No active scheduled rides to cancel'}
            reason = data.get('cancellationReason', 'unknown')
            if not isinstance(reason, str) or reason not in erh_policy.DRIVER_REASONS:
                return 400, {'error': 'Invalid cancellation reason'}
            self.driver_cancellation = {
                'affectedRiderTokens': affected,
                'onboardRiderTokens': [r for r in affected if self.riders[r]['status'] == 'onboard'],
                'beforeDeparture': self.stage == 0,
            }
            for rider_token in affected:
                self.erh_driver_reasons.setdefault(rider_token, reason)
                record = self.riders[rider_token]
                if record['status'] == 'waiting' and not record['riderConfirmed']:
                    self.pending_cancellation.add(rider_token)
                    record.update(driverConfirmed=False, confirmationRequested=True, graceStart=None)
                else:
                    self._reveal_cancellation(rider_token)
            self.stage = 5
            self.finished_at = self.clock()
            self.leg_elapsed = self.movement_elapsed = self.delay_remaining = self.leg_base = 0
            self.last_tick = self.clock()
            self.revision += 1
        elif action == 'reset':
            self.reset()
        elif action == 'begin' and self.stage == 0:
            if self.recovery_riders:
                return 409, {'error': 'Waiting for riders to finish previous recovery'}
            # Departure is never gated by passenger connectivity or readiness.
            self._next_leg()
            for rider_token in RIDERS:
                passenger = self.riders[rider_token]
                if passenger['status'] == 'waiting':
                    # Notify unanswered riders only to request participation.
                    # Actual departure is revealed once each rider confirms.
                    passenger['driverConfirmed'] = True
                    passenger['confirmationRequested'] = True
                    if passenger['riderConfirmed']:
                        self._message('D-001', rider_token, 'Your driver is on their way.', 'departure')
        elif action == 'skip_arrival_notice':
            self._check_max_wait()
            notice = self.next_arrival_notice()
            if (notice is None or not notice['canSkip']
                    or data.get('riderToken') != notice['riderToken']):
                return 409, {'error': 'Arrival notification skip unavailable; refresh state'}
            self._advance_time(notice['secondsUntilNotice'] - NOTICE_SKIP_LEAD)
            self.revision += 1
        elif action == 'skip_next_pickup' and self.stage in PICKUPS:
            if self.remaining <= PICKUP_DEMO_LEAD:
                return 409, {'error': 'Already approaching the pickup'}
            self._advance_time(self.remaining - PICKUP_DEMO_LEAD)
            self.revision += 1
        elif action == 'skip' and self.stage in DURATIONS:
            if self.stage in PICKUPS and self.remaining <= 5:
                return 409, {'error': 'Waiting for real BLE pickup'}
            self._advance_time(self.remaining - 5 if self.stage in PICKUPS else self.remaining)
            self.revision += 1
        elif action == 'delay' and self.stage in DURATIONS and self.remaining > 5 and self.delay_used < MAX_DELAY:
            delay = min(120, MAX_DELAY - self.delay_used)
            self.durations[self.stage] += delay
            self.delay_remaining += delay
            self.delay_used += delay
            self.revision += 1
        elif action == 'miss_pickup' and self.stage in PICKUPS and self.remaining <= 5:
            token = PICKUPS[self.stage]
            self._advance_time(self.remaining)
            self._start_grace(token)
            self.riders[token]['status'] = 'missed'
            self._message('D-001', token, 'Your scheduled pickup was missed.', 'missed_pickup')
            self._next_leg()
        elif action == 'running_late' and self.driver_cancellation is None and record and record['status'] == 'waiting':
            pickup = 1 if token == 'R-001' else 2
            if self.stage in PICKUPS and self.stage <= pickup and self.remaining > 5 and self.delay_used < MAX_DELAY:
                delay = min(120, MAX_DELAY - self.delay_used)
                self.durations[self.stage] += delay
                self.delay_remaining += delay
                self.delay_used += delay
                self._message('D-001', token, 'I am running late. Your ETA has been updated.', 'driver_late')
            else:
                self._message('D-001', token, 'I am running late. Your waiting period has not been extended.', 'driver_late')
            self.revision += 1
        elif action == 'unable_pickup' and self.driver_cancellation is None and record and record['status'] in ('waiting', 'missed') and not (record['status'] == 'waiting' and self.reports[token]):
            reason = data.get('cancellationReason', 'unknown')
            if not isinstance(reason, str) or reason not in erh_policy.DRIVER_REASONS:
                return 400, {'error': 'Invalid cancellation reason'}
            # First declaration only; a later action cannot upgrade a missed pickup.
            if record['status'] == 'waiting':
                self.erh_driver_reasons.setdefault(token, reason)
            self._start_grace(token)
            record['status'] = 'missed'  # Keep the same grace period for a missed pickup.
            self._message('D-001', token, 'I am unable to pick you up.', 'driver_cancelled')
            self.revision += 1
            if PICKUPS.get(self.stage) == token:
                self._next_leg(reached=False)
        else:
            return 409, {'error': 'Action not available'}
        return 200, self.snapshot(participant)

    def erh_assess(self, participant, data):
        """Read-only preliminary assessment. No booking, payment or claim."""
        self.tick()
        if participant not in RIDERS:
            return 403, {'error': 'Only riders can assess their eligibility'}
        if data.get('tripToken') != self.token:
            return 409, {'error': 'Wrong trip; reopen the eligibility screen'}
        if participant in self.pending_cancellation:
            return 409, {'error': 'Confirm whether you were attending your scheduled pickup first'}
        if self.riders[participant]['status'] == 'completed':
            return 409, {'error': 'This ride has already completed'}
        reason = data.get('reason')
        connection = data.get('connection')
        other = data.get('other', '')
        if (not isinstance(reason, str) or reason not in erh_policy.REASONS or
                not isinstance(connection, str) or connection not in erh_policy.CONNECTIONS or
                not isinstance(other, str) or len(other) > 300 or
                (reason == 'other' and not other.strip())):
            return 400, {'error': 'Select a valid reason and supply details for Other'}
        # Free text is not logged, stored or sent to Webhook.site. Identity,
        # direction and driver evidence are server-side fictional demo facts.
        rider = self.riders[participant]
        decision = erh_policy.assess(reason=reason, connection=connection,
            profile=erh_policy.DEMO_PROFILE, rider=rider,
            driver_reason=self.erh_driver_reasons.get(participant),
            grace_remaining=self.grace_remaining(rider))

        if decision['level'] in (1, 2):
            decision['destinations'] = erh_destinations.catalogue(participant)
        return 200, decision

    def erh_options(self, participant, data):
        """Validate request context without revealing a preliminary decision."""
        status, decision = self.erh_assess(participant, data)
        if status != 200:
            return status, decision
        return 200, {'destinations': erh_destinations.catalogue(participant)}

    def erh_destination(self, participant, data):
        """Reassess on the server; never trust a client-supplied level or address."""
        status, decision = self.erh_assess(participant, data)
        if status != 200:
            return status, decision
        item = erh_destinations.verify(participant, data)
        if item is None:
            return 400, {'error': 'Select a listed destination or enter an address for review'}
        if item['kind'] == 'station' and data['connection'] == 'none':
            # Choosing a station implies an onward transit connection. Do not
            # let a rider bypass the transit policy by selecting No earlier.
            status, decision = self.erh_assess(participant, {**data, 'connection': 'planned'})
            if status != 200:
                return status, decision
        level = decision['level']
        eligibility_message = decision['message']
        home_reference = (erh_home_tokens.verify(participant, data.get('homeToken'))
                          if item['kind'] == 'home' else None)
        verified = item['kind'] in ('scheduled', 'station') or home_reference is not None
        if level == 1:
            if verified:
                eligibility_message = ('The recorded emergency and selected destination meet the demo rules. '
                                       'Fare and final authorization are still required.')
            else:
                level = 2
                eligibility_message = ('The recorded emergency meets the demo reason rules, but the '
                                       'destination requires manual review. Funding is not authorized.')
        message = ('Destination matches the demo itinerary.' if item['kind'] == 'scheduled'
                   else 'Station matches the offline GO Transit directory. Train times and connection feasibility are not verified.' if item['kind'] == 'station'
                   else 'Registered demo Home Token verified. Fare and final authorization are still required.' if home_reference is not None
                   else 'Home Token missing, invalid or revoked. Contact Smart Commute staff; pay and seek review if needed.' if item['kind'] == 'home'
                   else 'The entered address and its relationship to the commute require manual review.')
        fare = erh_dispatch.quote(participant, item['id']) if verified and level == 1 else None
        if level == 1 and (fare is None or not fare['withinCap']):
            level = 2
            eligibility_message = ('The emergency and destination qualify, but the demo fare is unavailable or exceeds the funding cap. Use the existing ERH reimbursement review.')
        return 200, {'level': level, 'message': message,
                     'eligibilityMessage': eligibility_message, 'destination': item,
                     'destinationVerified': verified, 'stationVerified': item['kind'] == 'station',
                     'homeVerified': home_reference is not None,
                     **({'homeReference': home_reference} if home_reference is not None else {}),
                     'simulationOnly': True, 'dispatchAuthorized': False,
                     'policyVersion': decision['policyVersion'],
                     'fareQuote': fare,
                     'existingBooking': participant in self.erh_bookings}

    # Per-rider idempotent booking: verify the combined decision again rather
    # than trusting the previously displayed result. No actual payment or ride.
    def erh_book(self, participant, data):
        if participant not in RIDERS:
            return 403, {'error': 'Only riders can request emergency transportation'}
        if data.get('tripToken') != self.token:
            return 409, {'error': 'Wrong trip'}
        if participant in self.erh_bookings:
            # Idempotent retry, even when a previous response was lost.
            return 200, erh_dispatch.tracking(self.erh_bookings[participant], self.clock())
        status, decision = self.erh_destination(participant, data)
        if status != 200:
            return status, decision
        fare = decision['fareQuote']
        if decision['level'] != 1 or not fare or not fare['withinCap']:
            return 403, {'error': 'Simulated funded dispatch is unavailable. Use existing ERH review if eligible.'}
        booking = {'bookingId': 'SIM-' + uuid.uuid4().hex[:10],
                   'destination': decision['destination']['name'],
                   'fareCents': fare['fareCents'], 'currency': 'CAD',
                   'started': self.clock()}
        self.erh_bookings[participant] = booking
        return 200, erh_dispatch.tracking(booking, self.clock())

    def erh_tracking(self, participant, data):
        if participant not in RIDERS:
            return 403, {'error': 'Only riders can track their emergency ride'}
        if data.get('tripToken') != self.token or participant not in self.erh_bookings:
            return 409, {'error': 'Emergency ride unavailable'}
        return 200, erh_dispatch.tracking(self.erh_bookings[participant], self.clock())

    def message(self, participant, data):
        if data.get('tripToken') != self.token:
            return 409, {'error': 'Wrong trip'}
        recipient = data.get('to')
        if not ((participant == 'D-001' and recipient in RIDERS) or (participant in RIDERS and recipient == 'D-001')):
            return 403, {'error': 'Wrong recipient'}
        rider = recipient if participant == 'D-001' else participant
        if self.riders[rider]['status'] in ('completed', 'cancelled'):
            return 409, {'error': 'Conversation closed'}
        text = data.get('text')
        key = data.get('messageId')
        if not isinstance(text, str) or not 0 < len(text.strip()) <= 500 or not isinstance(key, str) or len(key) > 100:
            return 400, {'error': 'Invalid message'}
        if (participant, key) not in self.message_ids:
            if len(self.message_ids) >= 1000:
                return 409, {'error': 'Demo message limit reached'}
            self.message_ids.add((participant, key))
            self._message(participant, recipient, text.strip())
        return 200, self.snapshot(participant)

    def cancellation_claim(self, participant, data):
        if participant != 'D-001':
            return 403, {'error': 'Wrong participant'}
        if data.get('tripToken') != self.token:
            return 409, {'error': 'Wrong trip'}
        if self.driver_cancellation is None:
            return 409, {'error': 'Commute not cancelled by driver'}
        claim = data.get('claimId')
        if not isinstance(claim, str) or not 0 < len(claim) <= 100:
            return 400, {'error': 'Invalid claim ID'}
        if self.cancellation_claim_id is None:
            self.cancellation_claim_id = claim
        return 200, {'granted': self.cancellation_claim_id == claim,
                     'cancellation': self.driver_cancellation}

    def completion_claim(self, participant, data):
        """Reserve an at-most-once external completion report for this phone.

        Retrying a lost claim response with the same ID is safe. A new
        app process cannot acquire an existing reservation. No external
        HTTP request is performed by the relay.
        """
        self.tick()
        token = data.get('riderToken')
        if token not in RIDERS or participant not in ('D-001', token):
            return 403, {'error': 'Wrong participant'}
        if data.get('tripToken') != self.token:
            return 409, {'error': 'Wrong trip'}
        record = self.riders[token]
        if record['status'] != 'completed' or record['pickedAt'] is None or record['droppedAt'] is None:
            return 409, {'error': 'Ride not completed'}
        claim = data.get('claimId')
        if not isinstance(claim, str) or not 0 < len(claim) <= 100:
            return 400, {'error': 'Invalid claim ID'}
        key = (participant, token)
        owner = self.completion_claims.setdefault(key, claim)
        return 200, {'granted': owner == claim,
                     'elapsedSeconds': record['droppedAt'] - record['pickedAt']}

    # Record the two independent BLE reports for the current eligible pickup.
    # Only their agreement transitions the passenger to onboard.
    def pickup(self, participant, data):
        self.tick()
        token = data.get('riderToken')
        if token not in RIDERS or participant not in ('D-001', token):
            return 403, {'error': 'Wrong participant'}
        if data.get('tripToken') != self.token:
            return 409, {'error': 'Wrong trip'}
        if self.riders[token]['status'] == 'driver_cancelled':
            return 409, {'error': 'Driver cancelled the ride'}
        if participant in self.reports[token]:
            return 200, self.snapshot(participant)  # retry after lost response
        if token != self.eligible or self.riders[token]['status'] != 'waiting':
            return 409, {'error': 'Pickup not available at this stage'}
        self.reports[token].add(participant)
        self.revision += 1
        if self.reports[token] == {'D-001', token}:
            self.riders[token].update(status='onboard', pickedAt=self.elapsed)
            self._next_leg()
        return 200, self.snapshot(participant)

TRIP = Trip()

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, status, data):
        body = json.dumps(data).encode('utf-8')
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def demo_dashboard(self):
        if self.client_address[0] != '127.0.0.1':
            return self.reply(403, {'error': 'Dashboard is available on the laptop only'})
        records = self.server.submissions.snapshot()
        counts = {}
        for record in records:
            event = record['payload']['event']
            counts[event] = counts.get(event, 0) + 1
        # Escaping is intentional even though the receiver validates every field.
        rows = ''.join(
            '<article><h3>#{} · {} · {}</h3><pre>{}</pre></article>'.format(
                record['id'], html.escape(record['payload']['event']),
                html.escape(record['receivedAt']),
                html.escape(json.dumps(record['payload'], indent=2)))
            for record in reversed(records))
        body = ("""<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="refresh" content="3">
<title>Smart-ER | Local submission monitor</title><style>
*{box-sizing:border-box}body{font:16px system-ui,sans-serif;background:#f3f6f5;color:#17342c;margin:0}
main{max-width:1000px;margin:auto;padding:32px 20px}h1{margin:0 0 8px}p{line-height:1.5}
small{font-weight:600;letter-spacing:.06em;color:#226d58}section{display:flex;gap:12px;flex-wrap:wrap;margin:24px 0}
section div,article{background:white;border:1px solid #d5e3dc;border-radius:12px;padding:16px}
section div{flex:1;min-width:155px}strong{font-size:28px;display:block}article{margin:12px 0}
form{margin:16px 0}button{font:inherit;font-weight:600;color:#842b26;background:white;border:1px solid #b9615b;border-radius:8px;padding:10px 16px;cursor:pointer}button:hover{background:#fff2f0}
h3{font-size:14px;margin:0 0 12px}pre{font:14px/1.5 monospace;white-space:pre-wrap;overflow-wrap:anywhere;margin:0;color:#213c34}
</style></head><body><main><small>SMART-ER / OFFLINE DEMONSTRATION</small>
<h1>Local submission monitor</h1><p>Receiving fictional app POSTs on this laptop. No external service required.
Automatically refreshes every 3 seconds. Reset submissions between demonstrations.</p>
<form action="/demo/reset-submissions" method="post" onsubmit="return confirm('Clear all displayed submissions? This does not reset the commute.');">
<input type="hidden" name="token" value=""" + '\"' + html.escape(self.server.dashboard_reset_token, quote=True) + '\"' + """>
<button type="submit">Reset submissions</button></form>""" +
            '<section><div>Total<strong>{}</strong></div><div>Handshakes<strong>{}</strong></div>'
            '<div>Completions<strong>{}</strong></div><div>Cancellations<strong>{}</strong></div></section>'.format(
                len(records), counts.get('handshake_confirmed', 0),
                counts.get('ride_completed', 0), counts.get('commute_cancelled', 0)) +
            (rows or '<p>No submissions yet. Start a demo commute on the phones.</p>') +
            '</main></body></html>').encode('utf-8')
        self.send_response(200)
        self.send_header('Content-Type', 'text/html; charset=utf-8')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def do_GET(self):
        if self.path == '/demo/dashboard':
            return self.demo_dashboard()
        if self.path == '/demo/receiver-health':
            return self.reply(200, {'status': 'ready', 'receiver': 'local-v1'})
        if self.path == '/demo/events':
            if self.client_address[0] != '127.0.0.1':
                return self.reply(403, {'error': 'Events are available on the laptop only'})
            return self.reply(200, {'records': self.server.submissions.snapshot()})
        if self.path == '/health':
            return self.reply(200, {'status': 'ready', 'relayProtocol': RELAY_PROTOCOL})
        if self.path not in ('/state', '/notifications'):
            return self.reply(404, {'error': 'Not found'})
        participant = self.headers.get('X-Demo-Participant')
        if participant not in PARTICIPANTS:
            return self.reply(403, {'error': 'Unknown participant'})
        with TRIP.lock:
            TRIP.expire()
            state = TRIP.view(participant, notifications=self.path == '/notifications')
        self.reply(200, state)

    # This endpoint is laptop-only and requires the dashboard form token.
    # Reset only the submission store, never the active commute or Home Tokens.
    def reset_demo_submissions(self):
        if self.client_address[0] != '127.0.0.1':
            return self.reply(403, {'error': 'Reset is available on the laptop only'})
        try:
            size = int(self.headers.get('Content-Length', '0'))
            if not 0 < size <= 1024 or self.headers.get_content_type() != 'application/x-www-form-urlencoded':
                raise ValueError()
            self.connection.settimeout(5)
            form = parse_qs(self.rfile.read(size).decode('ascii'), strict_parsing=True)
            tokens = form.get('token', [])
            if set(form) != {'token'} or len(tokens) != 1:
                raise ValueError()
        except (ValueError, OSError):
            return self.reply(400, {'error': 'Invalid reset request'})
        if not secrets.compare_digest(tokens[0].encode('utf-8'), self.server.dashboard_reset_token.encode('ascii')):
            return self.reply(403, {'error': 'Invalid dashboard reset token'})
        self.server.submissions.clear()
        # Redirect to GET so page refresh cannot submit a second reset.
        self.send_response(303)
        self.send_header('Location', '/demo/dashboard')
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', '0')
        self.end_headers()

    def do_POST(self):
        if self.path == '/demo/reset-submissions':
            return self.reset_demo_submissions()
        if self.path == '/demo/submissions':
            try:
                size = int(self.headers.get('Content-Length', '0'))
                if not 0 < size <= 4096:
                    raise ValueError()
                self.connection.settimeout(5)
                data = json.loads(self.rfile.read(size))
            except (ValueError, OSError):
                return self.reply(400, {'error': 'Invalid submission'})
            status, result = self.server.submissions.add(data)
            return self.reply(status, result)
        if self.path not in ('/command', '/pickup', '/message', '/completion_claim', '/completion_ack', '/cancellation_claim', '/erh_assess', '/erh_options', '/erh_destination', '/erh_book', '/erh_tracking'):
            return self.reply(404, {'error': 'Not found'})
        participant = self.headers.get('X-Demo-Participant')
        if participant not in PARTICIPANTS:
            return self.reply(403, {'error': 'Unknown participant'})
        try:
            size = int(self.headers.get('Content-Length', '0'))
            if not 0 < size <= 4096:
                raise ValueError()
            self.connection.settimeout(5)
            data = json.loads(self.rfile.read(size))
            if not isinstance(data, dict):
                raise ValueError()
        except (ValueError, OSError):
            return self.reply(400, {'error': 'Invalid command'})
        with TRIP.lock:
            TRIP.expire()
            status, result = TRIP.dispatch(self.path, participant, data)
        self.reply(status, result)


class DemoServer(ThreadingHTTPServer):
    def service_actions(self):
        # serve_forever invokes this regularly even after all phones return home.
        with TRIP.lock:
            TRIP.maybe_auto_reset()


def create_server(port=8765, lan=False):
    """Keep loopback-only mode as the safe default."""
    host = '0.0.0.0' if lan else '127.0.0.1'
    server = DemoServer((host, port), Handler)
    server.submissions = SubmissionStore()
    server.dashboard_reset_token = secrets.token_urlsafe(32)
    return server

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', type=int, default=8765)
    parser.add_argument('--lan', action='store_true',
                        help='Allow connections from a trusted private LAN as well as USB')
    args = parser.parse_args()
    server = create_server(args.port, args.lan)
    port = server.server_address[1]
    print(f'Smart-ER journey relay ready: http://127.0.0.1:{port} [{RELAY_PROTOCOL}]', flush=True)
    print(f'Local submission dashboard: http://127.0.0.1:{port}/demo/dashboard', flush=True)
    if args.lan:
        print(f'LAN mode: use http://<PC IPv4 address>:{port} on the phones.', flush=True)
        print('DEMO ONLY: no authentication or TLS. Use a trusted private LAN; never expose to the internet.', flush=True)
    else:
        print('USB / adb reverse only.', flush=True)
    print('In-memory fictional trip; Ctrl+C to stop.', flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()

if __name__ == '__main__':
    main()
