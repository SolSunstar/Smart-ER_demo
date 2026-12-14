"""Demo presentation timing: separate departure and per-rider arrival alerts."""
import unittest
from server import Trip, DURATIONS, ARRIVAL_NOTICE_WINDOW, NOTICE_SKIP_LEAD


class ArrivalSkipTests(unittest.TestCase):
    def setUp(self):
        self.now = 1000
        self.trip = Trip(clock=lambda: self.now)

    def cmd(self, action, who='D-001', rider=None):
        return self.trip.command(who, {'action': action, 'tripToken': self.trip.token,
                                       'revision': self.trip.revision, 'riderToken': rider})

    def next_notice(self):
        return self.trip.snapshot('D-001')['nextArrivalNotice']

    def arrival(self, who):
        return [a for a in self.trip.notifications(who)['alerts'] if a['kind'] == 'arriving_soon']

    def test_departure_and_confirmation_are_independent_from_arrival_alerts(self):
        self.assertIsNone(self.next_notice())
        self.assertEqual(self.cmd('begin')[0], 200)
        self.assertEqual(self.trip.eta(1), 720)
        self.assertEqual(self.trip.eta(2), 900)
        for rider in ('R-001', 'R-002'):
            self.assertEqual([a['kind'] for a in self.trip.notifications(rider)['alerts']], ['confirmation_requested'])
            self.assertTrue(self.trip.snapshot(rider)['riders'][rider]['confirmationRequested'])
            self.assertEqual(self.cmd('confirm_rider', rider)[0], 200)
            self.assertIsNone(self.trip.eligible)
            self.assertIsNone(self.trip.snapshot(rider)['nextArrivalNotice'])
        self.assertEqual(self.next_notice()['riderToken'], 'R-001')

    def test_two_five_second_skips_then_original_pickup_and_dropoff_flow(self):
        t = self.trip
        self.cmd('begin')
        for rider in ('R-001', 'R-002'):
            self.cmd('confirm_rider', rider)
        for stop, rider, other in ((1, 'R-001', 'R-002'), (2, 'R-002', 'R-001')):
            self.assertEqual(self.next_notice()['riderToken'], rider)
            self.assertTrue(self.next_notice()['canSkip'])
            self.assertEqual(self.cmd('skip_arrival_notice', rider=rider)[0], 200)
            self.assertEqual(t.eta(stop), ARRIVAL_NOTICE_WINDOW + NOTICE_SKIP_LEAD)
            self.assertEqual(self.next_notice()['secondsUntilNotice'], NOTICE_SKIP_LEAD)
            self.assertFalse(self.next_notice()['canSkip'])
            self.assertEqual(self.arrival(rider), [])
            self.assertEqual(self.cmd('skip_arrival_notice', rider=other)[0], 409)
            self.assertEqual(self.cmd('skip_arrival_notice', rider=rider)[0], 409)
            self.now += 4
            self.assertEqual(self.arrival(rider), [])
            self.now += 1
            self.assertEqual(t.snapshot(rider)['riders'][rider]['pickupEta'], ARRIVAL_NOTICE_WINDOW)
            self.assertEqual(len(self.arrival(rider)), 1)
            self.assertEqual(self.arrival(rider)[0]['body'], 'Your Carpool is almost at the Pick Up')
            self.assertIsNone(t.eligible)
            self.assertEqual(t.stage, 1)  # Both alerts before Jordan's pickup.
        self.assertIsNone(self.next_notice())
        self.assertEqual(t.remaining, 120)
        for rider in ('R-001', 'R-002'):
            self.assertEqual(self.cmd('skip')[0], 200)
            self.assertEqual(t.remaining, 5)
            self.assertEqual(t.eligible, rider)
            for who in ('D-001', rider):
                self.assertEqual(t.pickup(who, {'tripToken': t.token, 'riderToken': rider})[0], 200)
        self.assertEqual(t.stage, 3)
        self.assertEqual(self.cmd('skip')[0], 200)
        self.assertEqual(t.riders['R-002']['status'], 'completed')
        self.assertEqual(self.cmd('skip')[0], 200)
        self.assertEqual(t.riders['R-001']['status'], 'completed')
        self.assertTrue(t.auto_reset_pending)

    def test_direct_pickup_skip_keeps_arrival_alert_and_requires_both_ble_reports(self):
        self.cmd('begin')
        for rider in ('R-001', 'R-002'):
            self.cmd('confirm_rider', rider)
        for rider in ('R-001', 'R-002'):
            self.assertEqual(self.cmd('skip_next_pickup')[0], 200)
            self.assertEqual(self.trip.remaining, 10)
            self.assertIsNone(self.trip.eligible)
            alerts = self.arrival(rider)
            self.assertEqual(len(alerts), 1)
            self.assertEqual(alerts[0]['body'], 'Your Carpool is almost at the Pick Up')
            self.assertEqual(self.cmd('skip_next_pickup')[0], 409)
            self.now += 5
            self.trip.tick()
            self.assertEqual(self.trip.eligible, rider)
            report = {'tripToken': self.trip.token, 'riderToken': rider}
            self.assertEqual(self.trip.pickup('D-001', report)[0], 200)
            self.assertEqual(self.trip.riders[rider]['status'], 'waiting')
            self.assertEqual(self.trip.pickup(rider, report)[0], 200)
            self.assertEqual(self.trip.riders[rider]['status'], 'onboard')
        self.assertEqual(self.trip.stage, 3)
        self.assertEqual(self.cmd('skip')[0], 200)
        self.assertEqual(self.cmd('skip')[0], 200)
        self.assertTrue(self.trip.auto_reset_pending)

    def test_cancel_first_rider_targets_remaining_rider_only(self):
        self.cmd('confirm_rider', 'R-002')
        self.cmd('begin')
        self.assertEqual(self.cmd('cancel_rider', 'R-001')[0], 200)
        self.assertEqual(self.trip.stage, 2)
        self.assertEqual(self.next_notice()['riderToken'], 'R-002')
        self.assertEqual(self.cmd('skip_arrival_notice', rider='R-001')[0], 409)
        self.assertEqual(self.cmd('skip_arrival_notice', rider='R-002')[0], 200)
        self.now += NOTICE_SKIP_LEAD
        self.assertEqual(self.arrival('R-001'), [])
        self.assertEqual(len(self.arrival('R-002')), 1)
        self.assertIsNone(self.next_notice())

    def test_cancel_second_rider_and_driver_cancellation(self):
        self.cmd('begin')
        self.cmd('cancel_rider', 'R-002')
        self.assertEqual(self.next_notice()['riderToken'], 'R-001')
        self.cmd('skip_arrival_notice', rider='R-001')
        self.now += NOTICE_SKIP_LEAD
        self.assertIsNone(self.next_notice())
        self.assertEqual(self.arrival('R-002'), [])
        self.cmd('cancel_commute')
        self.assertIsNone(self.next_notice())
        self.assertEqual(self.arrival('R-001'), [])

    def test_natural_threshold_and_delay_do_not_rearm_skip_for_same_rider(self):
        self.cmd('confirm_rider', 'R-001')
        self.cmd('confirm_rider', 'R-002')
        self.cmd('begin')
        self.now += DURATIONS[1] - ARRIVAL_NOTICE_WINDOW
        self.assertEqual(len(self.arrival('R-001')), 1)
        self.cmd('delay')
        self.assertEqual(self.arrival('R-001'), [])  # ETA now > 5 minutes.
        self.assertEqual(self.next_notice()['riderToken'], 'R-002')
        self.assertEqual(self.cmd('skip_arrival_notice', rider='R-001')[0], 409)
        self.assertEqual(self.cmd('skip_arrival_notice', rider='R-002')[0], 200)
        self.now += NOTICE_SKIP_LEAD
        self.assertIsNone(self.next_notice())
        old = self.trip.token
        self.cmd('reset')
        self.assertNotEqual(self.trip.token, old)
        self.cmd('begin')
        self.assertEqual(self.next_notice()['riderToken'], 'R-001')

    def test_skip_rejects_rider_wrong_trip_and_before_departure(self):
        self.assertEqual(self.cmd('skip_arrival_notice', rider='R-001')[0], 409)
        self.cmd('begin')
        self.assertEqual(self.cmd('skip_arrival_notice', 'R-001', 'R-001')[0], 403)
        self.assertEqual(self.trip.command('D-001', {'action': 'skip_arrival_notice',
            'tripToken': 'old', 'revision': self.trip.revision, 'riderToken': 'R-001'})[0], 409)
        self.assertEqual(self.trip.remaining, DURATIONS[1])


if __name__ == '__main__':
    unittest.main()
