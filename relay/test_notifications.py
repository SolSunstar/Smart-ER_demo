"""Read-only recipient-specific notification feed regression tests."""
import json
import threading
import unittest
from urllib.request import Request, urlopen
from urllib.error import HTTPError
from server import Trip, create_server, GRACE, DURATIONS, ARRIVAL_NOTICE_WINDOW


class NotificationTests(unittest.TestCase):
    def setUp(self):
        self.now = 1000
        self.trip = Trip(clock=lambda: self.now)

    def cmd(self, action, who='D-001', rider=None):
        return self.trip.command(who, {'action': action, 'tripToken': self.trip.token,
                                      'revision': self.trip.revision, 'riderToken': rider})

    def alerts(self, who):
        return self.trip.notifications(who)['alerts']

    def kinds(self, who):
        return [a['kind'] for a in self.alerts(who)]

    def test_departure_private_and_stable(self):
        self.cmd('begin')
        self.assertEqual(self.kinds('R-001'), ['confirmation_requested'])
        self.assertEqual(self.kinds('R-002'), ['confirmation_requested'])
        self.assertEqual(self.kinds('D-001'), [])
        self.assertEqual(self.alerts('R-001'), self.alerts('R-001'))
        self.assertNotEqual(self.alerts('R-001')[0]['id'], self.alerts('R-002')[0]['id'])

    def test_independent_responses(self):
        self.cmd('begin')
        self.cmd('confirm_rider', 'R-001')
        self.cmd('cancel_rider', 'R-002')
        self.cmd('cancel_rider', 'R-002')
        self.assertEqual(self.kinds('D-001'), ['rider_confirmed', 'rider_cancelled'])
        self.assertIn('Jordan', self.alerts('D-001')[0]['body'])
        self.assertIn('Taylor', self.alerts('D-001')[1]['body'])
        self.assertEqual(self.kinds('R-001'), ['departure'])

    def test_private_chat_and_duplicate_id(self):
        self.cmd('begin')
        self.cmd('confirm_rider', 'R-001')
        self.cmd('confirm_rider', 'R-002')
        data = {'tripToken': self.trip.token, 'to': 'R-002', 'text': 'Hello', 'messageId': 'abc'}
        for _ in range(2):
            self.assertEqual(self.trip.message('D-001', data)[0], 200)
        self.assertEqual(self.kinds('R-001'), ['departure'])
        self.assertEqual(self.kinds('R-002'), ['departure', 'chat'])
        self.assertEqual(self.kinds('D-001'), ['rider_confirmed', 'rider_confirmed'])

    def test_delay_and_unable_pickup_with_grace(self):
        self.cmd('begin')
        self.cmd('confirm_rider', 'R-001')
        self.cmd('confirm_rider', 'R-002')
        self.cmd('running_late', rider='R-001')
        self.cmd('unable_pickup', rider='R-001')
        self.assertEqual(self.kinds('R-001'), ['departure', 'driver_late', 'driver_cancelled'])
        self.assertEqual(self.kinds('R-002'), ['departure'])
        self.now += GRACE
        self.assertIn('erh_available', self.kinds('R-001'))
        self.assertEqual(self.alerts('R-001')[-1]['id'], 'erh-available')
        self.assertEqual(self.alerts('R-001'), self.alerts('R-001'))

    def test_missed_pickup_and_new_trip(self):
        self.cmd('begin')
        self.cmd('skip')
        self.cmd('miss_pickup')
        self.assertIn('missed_pickup', self.kinds('R-001'))
        self.assertNotIn('erh_available', self.kinds('R-001'))
        self.cmd('skip_grace', 'R-001')
        self.assertIn('erh_available', self.kinds('R-001'))
        old = self.trip.token
        self.cmd('reset')
        self.assertNotEqual(self.trip.token, old)
        self.assertEqual(self.alerts('R-001'), [])

    def arrival_alerts(self, who):
        return [a for a in self.alerts(who) if a['kind'] == 'arriving_soon']

    def test_arrival_not_before_departure_and_inclusive_threshold(self):
        self.assertEqual(self.arrival_alerts('R-001'), [])
        self.assertEqual(self.arrival_alerts('R-002'), [])
        self.cmd('begin')
        self.cmd('confirm_rider', 'R-001')
        self.cmd('confirm_rider', 'R-002')
        self.assertEqual(self.trip.snapshot('R-002')['riders']['R-002']['pickupEta'], 900)
        self.assertEqual(self.arrival_alerts('R-001'), [])
        self.assertEqual(self.arrival_alerts('R-002'), [])
        self.now += DURATIONS[1] - ARRIVAL_NOTICE_WINDOW - 1
        self.assertEqual(self.arrival_alerts('R-001'), [])
        self.now += 1
        self.assertEqual(len(self.arrival_alerts('R-001')), 1)
        self.assertEqual(self.arrival_alerts('R-002'), [])
        self.now += DURATIONS[2]
        self.assertEqual(len(self.arrival_alerts('R-002')), 1)
        self.assertEqual(self.arrival_alerts('D-001'), [])
        self.assertNotEqual(self.arrival_alerts('R-001')[0]['id'], self.arrival_alerts('R-002')[0]['id'])

    def test_arrival_respects_individual_eta_and_delays(self):
        self.cmd('begin')
        self.cmd('confirm_rider', 'R-001')
        self.cmd('confirm_rider', 'R-002')
        self.cmd('delay')
        # The delay moves both independent approach thresholds later.
        self.now += DURATIONS[1] + 120 - ARRIVAL_NOTICE_WINDOW
        self.assertEqual(len(self.arrival_alerts('R-001')), 1)
        self.assertEqual(self.arrival_alerts('R-002'), [])
        self.now += DURATIONS[2] - 1
        self.assertEqual(self.trip.snapshot('R-002')['riders']['R-002']['pickupEta'], 301)
        self.assertEqual(self.arrival_alerts('R-002'), [])
        self.now += 1
        self.assertEqual(self.trip.snapshot('R-002')['riders']['R-002']['pickupEta'], 300)
        first = self.arrival_alerts('R-002')
        self.assertEqual(len(first), 1)
        self.assertEqual(first, self.arrival_alerts('R-002'))
        self.cmd('delay')
        self.assertEqual(self.arrival_alerts('R-002'), [])
        self.now += 120
        self.assertEqual(first, self.arrival_alerts('R-002'))

    def test_arrival_excludes_cancelled_and_missed_riders(self):
        self.cmd('begin')
        self.cmd('cancel_rider', 'R-002')
        self.assertEqual(self.arrival_alerts('R-002'), [])
        self.cmd('skip')
        self.cmd('miss_pickup')
        self.assertEqual(self.arrival_alerts('R-001'), [])

    def test_arrival_excludes_onboard_and_completed_riders(self):
        self.cmd('begin')
        self.cmd('confirm_rider', 'R-001')
        self.cmd('confirm_rider', 'R-002')
        self.cmd('skip')
        for participant in ('D-001', 'R-001'):
            self.assertEqual(self.trip.pickup(participant, {'riderToken': 'R-001', 'tripToken': self.trip.token})[0], 200)
        self.assertEqual(self.arrival_alerts('R-001'), [])
        self.assertEqual(len(self.arrival_alerts('R-002')), 1)
        self.cmd('skip')
        for participant in ('D-001', 'R-002'):
            self.assertEqual(self.trip.pickup(participant, {'riderToken': 'R-002', 'tripToken': self.trip.token})[0], 200)
        self.assertEqual(self.arrival_alerts('R-002'), [])
        self.cmd('skip')
        self.assertEqual(self.arrival_alerts('R-002'), [])

    def test_arrival_ends_when_driver_reaches_pickup_and_rearms_for_new_trip(self):
        self.cmd('begin')
        self.cmd('confirm_rider', 'R-001')
        self.cmd('confirm_rider', 'R-002')
        original = self.trip.token
        self.now += DURATIONS[1] - ARRIVAL_NOTICE_WINDOW
        first = self.arrival_alerts('R-001')
        self.assertEqual(len(first), 1)
        self.now += ARRIVAL_NOTICE_WINDOW
        self.assertEqual(self.arrival_alerts('R-001'), [])
        self.cmd('reset')
        self.assertNotEqual(original, self.trip.token)
        self.assertEqual(self.arrival_alerts('R-001'), [])
        self.cmd('begin')
        self.cmd('confirm_rider', 'R-001')
        self.cmd('confirm_rider', 'R-002')
        self.assertEqual(self.arrival_alerts('R-001'), [])
        self.now += DURATIONS[1] - ARRIVAL_NOTICE_WINDOW
        self.assertEqual(first, self.arrival_alerts('R-001'))  # Android dedup also keys on trip token.

    def test_http_requires_participant(self):
        with create_server(0) as server:
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                url = f'http://127.0.0.1:{server.server_address[1]}/notifications'
                with self.assertRaises(HTTPError) as err:
                    urlopen(url, timeout=3)
                self.assertEqual(err.exception.code, 403)
                with urlopen(Request(url, headers={'X-Demo-Participant': 'R-001'}), timeout=3) as response:
                    data = json.load(response)
                self.assertEqual(set(data), {'tripToken', 'alerts', 'relayProtocol'})
            finally:
                server.shutdown()
                thread.join(timeout=3)


if __name__ == '__main__':
    unittest.main()
