"""Participation is recorded before showing a departure or cancellation."""
import unittest
from server import Trip, RESET_FALLBACK, ARRIVAL_NOTICE_WINDOW, DURATIONS


class ParticipationGateTests(unittest.TestCase):
    def setUp(self):
        self.now = 1000
        self.trip = Trip(clock=lambda: self.now)
        self.original = self.trip.token

    def command(self, action, who='D-001', **extra):
        state = self.trip.view(who)
        return self.trip.dispatch('/command', who, {'action': action,
            'tripToken': state['tripToken'], 'revision': state['revision'], **extra})

    def cancel(self, reason='family_emergency'):
        status, _ = self.command('cancel_commute', cancellationReason=reason)
        self.assertEqual(status, 200)

    def kinds(self, who):
        return [x['kind'] for x in self.trip.view(who, notifications=True)['alerts']]

    def assess(self, who):
        return self.trip.dispatch('/erh_assess', who, {'tripToken': self.original,
            'reason': 'carpool_partner_unavailable', 'connection': 'none'})

    def assert_pending(self, who):
        state = self.trip.view(who)
        self.assertEqual(state['stage'], 0)
        self.assertEqual(state['riders'][who]['status'], 'waiting')
        self.assertFalse(state['riders'][who]['riderConfirmed'])
        self.assertFalse(state['riders'][who]['erAvailable'])
        self.assertIsNone(state['eligibleRider'])
        self.assertEqual(self.kinds(who), ['confirmation_requested'])

    def test_departure_is_revealed_independently(self):
        self.assertEqual(self.command('begin')[0], 200)
        self.assertEqual(self.trip.stage, 1)
        self.assert_pending('R-001')
        self.assert_pending('R-002')
        self.now += DURATIONS[1] - ARRIVAL_NOTICE_WINDOW
        self.assert_pending('R-001')
        self.assertEqual(self.command('confirm_rider', 'R-001')[0], 200)
        self.assertEqual(self.trip.view('R-001')['stage'], 1)
        self.assertEqual(self.kinds('R-001'), ['departure', 'arriving_soon'])
        self.assert_pending('R-002')
        self.assertEqual(self.command('cancel_rider', 'R-002')[0], 200)
        self.assertEqual(self.kinds('R-002'), [])

    def test_cancel_before_departure_requires_response(self):
        self.cancel()
        for rider in ('R-001', 'R-002'):
            self.assert_pending(rider)
            self.assertEqual(self.assess(rider)[0], 409)
        self.assertEqual(self.command('confirm_rider', 'R-001')[0], 200)
        self.assertEqual(self.kinds('R-001'), ['commute_cancelled', 'erh_available'])
        self.assertEqual(self.assess('R-001')[1]['level'], 1)
        self.assert_pending('R-002')
        self.assertEqual(self.command('cancel_rider', 'R-002')[0], 200)
        self.assertEqual(self.kinds('R-002'), [])
        self.assertEqual(self.assess('R-002')[1]['level'], 3)

    def test_cancel_after_departure_confirmed_rider_immediate(self):
        self.command('begin')
        self.command('confirm_rider', 'R-001')
        self.cancel()
        self.assertEqual(self.kinds('R-001'), ['commute_cancelled', 'erh_available'])
        self.assertEqual(self.assess('R-001')[1]['level'], 1)
        self.assert_pending('R-002')
        self.assertEqual(self.command('confirm_rider', 'R-002')[0], 200)
        self.assertEqual(self.kinds('R-002'), ['commute_cancelled', 'erh_available'])
        self.assertEqual(self.assess('R-002')[1]['level'], 1)

    def test_pending_response_survives_driver_reset(self):
        self.cancel()
        self.now += RESET_FALLBACK
        self.assertTrue(self.trip.maybe_auto_reset())
        self.assertNotEqual(self.trip.token, self.original)
        self.assert_pending('R-001')
        self.assert_pending('R-002')
        self.assertTrue(self.trip.view('R-001')['recoveryArchived'])
        self.assertEqual(self.command('begin')[0], 409)
        status, state = self.command('confirm_rider', 'R-001')
        self.assertEqual(status, 200)
        self.assertTrue(state['recoveryArchived'])
        self.assertEqual(self.assess('R-001')[1]['level'], 1)
        status, state = self.command('cancel_rider', 'R-002')
        self.assertEqual(status, 200)
        self.assertTrue(state['recoveryArchived'])
        self.assertEqual(state['riders']['R-002']['status'], 'cancelled')
        self.assertEqual(self.assess('R-002')[1]['level'], 3)
        for rider in ('R-001', 'R-002'):
            self.assertEqual(self.command('release_recovery', rider)[0], 200)
        self.assertEqual(self.command('begin')[0], 200)

    def test_pending_response_does_not_upgrade_known_absence(self):
        self.cancel('known_absence')
        self.assertEqual(self.command('confirm_rider', 'R-001')[0], 200)
        self.assertEqual(self.assess('R-001')[1]['level'], 3)

    def test_simultaneous_responses_after_cancel_use_same_revision(self):
        self.cancel()
        revision = self.trip.revision
        self.assertEqual(self.command('confirm_rider', 'R-001', revision=revision)[0], 200)
        self.assertEqual(self.command('cancel_rider', 'R-002', revision=revision)[0], 200)
        self.assertEqual(self.assess('R-001')[1]['level'], 1)
        self.assertEqual(self.assess('R-002')[1]['level'], 3)
        self.assertEqual(self.kinds('R-001').count('commute_cancelled'), 1)
        self.assertEqual(self.kinds('R-002'), [])

    def test_pending_at_long_elapsed_time_cannot_acquire_grace_or_bypass(self):
        self.command('begin')
        self.now += 1500
        self.cancel()
        self.now += 600
        self.assert_pending('R-001')
        self.assertEqual(self.command('skip_grace', 'R-001')[0], 403)
        self.assertEqual(self.command('unable_pickup', riderToken='R-001')[0], 409)
        self.assertEqual(self.assess('R-001')[0], 409)
