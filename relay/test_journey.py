"""Deterministic tests for the demo's shared journey state."""
import unittest
from server import Trip, RESET_MIN_WAIT, RESET_FALLBACK, DURATIONS, MAX_DELAY

class JourneyTests(unittest.TestCase):
    def setUp(self):
        self.now = 1000
        self.trip = Trip(clock=lambda: self.now)
        for participant in ('R-001', 'R-002', 'D-001'):
            self.trip.snapshot(participant)

    def command(self, action, participant='D-001', rider=None):
        return self.trip.command(participant, {'action': action,
            'tripToken': self.trip.token, 'revision': self.trip.revision, 'riderToken': rider})

    def pickup(self, rider, who):
        return self.trip.pickup(who, {'riderToken': rider, 'tripToken': self.trip.token})

    def confirm(self, token):
        self.assertEqual(self.command('confirm_rider', token)[0], 200)

    def ack(self, participant, trip=None):
        return self.trip.completion_ack(participant, {'tripToken': trip or self.trip.token})

    def complete_both_pickups(self):
        self.assertEqual(self.command('begin')[0], 200)
        for token in ('R-001', 'R-002'):
            self.command('skip')
            self.confirm(token)
            self.pickup(token, 'D-001')
            self.pickup(token, token)
        self.assertEqual(self.trip.stage, 3)

    def test_auto_reset_waits_for_final_and_all_notices(self):
        t = self.trip
        original = t.token
        self.complete_both_pickups()
        self.command('skip')
        self.assertEqual(t.stage, 4)
        self.assertEqual(self.ack('D-001')[0], 409)
        self.assertEqual(self.ack('R-001')[0], 409)
        self.assertEqual(self.ack('R-002')[0], 200)
        self.assertTrue(t.snapshot('R-002')['completionAcknowledged'])
        self.assertFalse(t.maybe_auto_reset())
        self.command('skip')
        self.assertTrue(t.snapshot('D-001')['autoResetPending'])
        self.assertEqual(t.stage, 5)
        self.assertEqual(self.ack('D-001')[0], 200)
        self.now += RESET_MIN_WAIT
        self.assertFalse(t.maybe_auto_reset())
        self.assertEqual(t.token, original)
        # The final rider can still claim its external submission.
        claim = t.completion_claim('R-001', {'tripToken': original,
            'riderToken': 'R-001', 'claimId': 'final-rider'})
        self.assertTrue(claim[1]['granted'])
        self.assertEqual(self.ack('R-001'), (200, {'acknowledged': True, 'reset': True}))
        self.assertNotEqual(t.token, original)
        self.assertEqual(t.stage, 0)
        self.assertEqual(t.elapsed, 0)
        self.assertEqual(t.messages, [])
        self.assertEqual(t.completion_claims, {})
        self.assertEqual(t.completion_acks, set())
        self.assertTrue(all(r['status'] == 'waiting' and not r['riderConfirmed']
                            and not r['driverConfirmed'] for r in t.riders.values()))
        self.assertEqual(self.ack('R-001', original)[0], 409)
        self.assertEqual(self.command('begin')[0], 200)

    def test_auto_reset_minimum_window_even_on_manual_dismissal(self):
        t = self.trip
        self.complete_both_pickups()
        self.command('skip')
        self.ack('R-002')
        self.command('skip')
        original = t.token
        self.ack('R-001')
        self.ack('D-001')
        self.now += RESET_MIN_WAIT - 1
        self.assertFalse(t.maybe_auto_reset())
        self.assertEqual(t.token, original)
        self.now += 1
        self.assertTrue(t.maybe_auto_reset())
        self.assertEqual(t.stage, 0)

    def test_auto_reset_fallback_when_phone_offline(self):
        t = self.trip
        self.complete_both_pickups()
        self.command('skip')
        self.command('skip')
        original = t.token
        self.now += RESET_FALLBACK - 1
        self.assertFalse(t.maybe_auto_reset())
        self.now += 1
        self.assertTrue(t.maybe_auto_reset())
        self.assertNotEqual(t.token, original)
        self.assertFalse(t.maybe_auto_reset())

    def test_auto_reset_preserves_missed_pickup_recovery(self):
        t = self.trip
        self.command('cancel_rider', 'R-002')
        self.command('begin')
        self.command('skip')
        self.command('miss_pickup')
        self.assertEqual(t.stage, 5)
        original = t.token
        self.ack('D-001')
        self.now += RESET_FALLBACK + 300
        self.assertFalse(t.maybe_auto_reset())
        self.assertEqual(t.token, original)
        self.assertTrue(t.snapshot('R-001')['riders']['R-001']['erAvailable'])
        self.assertEqual(self.command('reset')[0], 200)

    def test_auto_reset_does_not_wait_for_cancelled_rider(self):
        t = self.trip
        self.command('cancel_rider', 'R-002')
        self.command('begin')
        self.command('skip')
        self.confirm('R-001')
        self.pickup('R-001', 'D-001')
        self.pickup('R-001', 'R-001')
        self.command('skip')
        self.assertEqual(t.stage, 5)
        self.assertEqual(self.ack('R-002')[0], 409)
        self.now += RESET_MIN_WAIT
        self.ack('R-001')
        self.assertEqual(self.ack('D-001')[1]['reset'], True)
        self.assertEqual(t.stage, 0)

    def test_normal_journey(self):
        t = self.trip
        self.assertEqual(self.command('begin')[0], 200)
        self.assertEqual(t.eta(1), 720)
        self.assertEqual(t.eta(2), 900)
        self.assertEqual(self.command('skip')[0], 200)
        self.assertEqual(t.remaining, 5)
        self.assertEqual(self.pickup('R-002', 'R-002')[0], 409)
        self.assertEqual(self.pickup('R-001', 'D-001')[0], 409)
        self.confirm('R-001')
        self.assertEqual(self.pickup('R-001', 'D-001')[0], 200)
        self.assertEqual(t.stage, 1)
        self.assertEqual(self.pickup('R-001', 'R-001')[0], 200)
        self.assertEqual(t.stage, 2)
        self.assertEqual(t.riders['R-001']['status'], 'onboard')
        self.assertEqual(self.pickup('R-001', 'D-001')[0], 200)
        self.assertEqual(t.stage, 2)
        before = t.eta(4)
        self.assertEqual(self.command('delay')[0], 200)
        self.assertEqual(t.eta(4), before + 120)
        self.assertEqual(self.command('skip')[0], 200)
        self.confirm('R-002')
        self.assertEqual(self.pickup('R-002', 'R-002')[0], 200)
        self.assertEqual(self.pickup('R-002', 'D-001')[0], 200)
        self.assertEqual(t.stage, 3)
        self.assertEqual(self.command('skip')[0], 200)
        self.assertEqual(t.riders['R-002']['status'], 'completed')
        self.assertEqual(t.riders['R-001']['status'], 'onboard')
        self.assertEqual(t.stage, 4)
        self.assertEqual(self.command('skip')[0], 200)
        self.assertEqual(t.stage, 5)
        self.assertEqual(t.riders['R-001']['status'], 'completed')
        self.assertGreater(t.riders['R-001']['droppedAt'] - t.riders['R-001']['pickedAt'], t.riders['R-002']['droppedAt'] - t.riders['R-002']['pickedAt'])
        previous = t.token
        self.assertEqual(self.command('reset')[0], 200)
        self.assertNotEqual(previous, t.token)
        self.assertEqual(t.stage, 0)

    def test_completion_claims_per_passenger_and_reporter(self):
        t = self.trip
        self.command('begin')
        def claim(who, rider, claim_id, trip=None):
            return t.completion_claim(who, {'tripToken': trip or t.token,
                'riderToken': rider, 'claimId': claim_id})
        self.assertEqual(claim('D-001', 'R-002', 'before')[0], 409)
        self.assertEqual(claim('R-001', 'R-002', 'wrong')[0], 403)
        for token in ('R-001', 'R-002'):
            self.command('skip')
            self.confirm(token)
            self.pickup(token, 'D-001')
            self.pickup(token, token)
        self.assertEqual(claim('R-002', 'R-002', 'onboard')[0], 409)
        self.command('skip')
        self.assertEqual(t.stage, 4)
        expected = t.riders['R-002']['droppedAt'] - t.riders['R-002']['pickedAt']
        self.assertEqual(expected, 900)
        self.assertEqual(claim('D-001', 'R-002', 'driver-b'), (200, {'granted': True, 'elapsedSeconds': expected}))
        # A lost reservation response can be retried with its original ID.
        self.assertTrue(claim('D-001', 'R-002', 'driver-b')[1]['granted'])
        self.assertFalse(claim('D-001', 'R-002', 'new-process')[1]['granted'])
        self.assertTrue(claim('R-002', 'R-002', 'rider-b')[1]['granted'])
        self.assertEqual(claim('D-001', 'R-001', 'early')[0], 409)
        self.command('skip')
        self.assertEqual(t.stage, 5)
        expected_a = t.riders['R-001']['droppedAt'] - t.riders['R-001']['pickedAt']
        self.assertEqual(expected_a, 1795)
        self.assertEqual(claim('D-001', 'R-001', 'driver-a'), (200, {'granted': True, 'elapsedSeconds': expected_a}))
        self.assertTrue(claim('R-001', 'R-001', 'rider-a')[1]['granted'])
        self.assertFalse(claim('R-001', 'R-001', 'duplicate')[1]['granted'])
        self.assertEqual(len(t.completion_claims), 4)
        previous = t.token
        self.command('reset')
        self.assertEqual(t.completion_claims, {})
        self.assertEqual(claim('D-001', 'R-001', 'old', previous)[0], 409)

    def test_completion_claims_reject_missed_and_cancelled(self):
        t = self.trip
        self.command('cancel_rider', 'R-002')
        self.command('begin')
        self.command('skip')
        self.command('miss_pickup')
        self.assertEqual(t.stage, 5)
        for token in ('R-001', 'R-002'):
            for reporter in ('D-001', token):
                self.assertEqual(t.completion_claim(reporter, {'tripToken': t.token,
                    'riderToken': token, 'claimId': 'invalid'})[0], 409)
        self.assertEqual(t.completion_claims, {})

    def test_clock_and_permission(self):
        t = self.trip
        self.assertEqual(self.command('begin', 'R-001')[0], 403)
        self.command('begin')
        self.now += 45
        t.snapshot('D-001')
        self.assertEqual(t.remaining, DURATIONS[1] - 45)
        self.assertEqual(self.pickup('R-001', 'D-001')[0], 409)
        self.now += DURATIONS[1] - 45 + 25
        t.snapshot('D-001')
        self.assertEqual(t.remaining, 0)
        self.assertEqual(t.stage, 1)
        self.assertEqual(self.command('skip')[0], 409)
        self.assertEqual(self.pickup('R-001', 'R-002')[0], 403)

    def test_independent_confirmations_share_old_revision(self):
        t = self.trip
        self.command('begin')
        state = t.snapshot('R-001')
        data = {'action': 'confirm_rider', 'tripToken': state['tripToken'],
                'revision': state['revision']}
        self.assertEqual(t.command('R-001', data)[0], 200)
        self.assertEqual(t.command('R-002', data)[0], 200)
        self.assertTrue(all(r['riderConfirmed'] for r in t.riders.values()))
        revision = t.revision
        messages = len(t.messages)
        self.assertEqual(t.command('R-002', data)[0], 200)
        self.assertEqual(t.revision, revision)
        self.assertEqual(len(t.messages), messages)

    def test_stale_confirmation_cannot_restore_cancelled_or_missed_pickup(self):
        t = self.trip
        state = t.snapshot('R-002')
        data = {'action': 'confirm_rider', 'tripToken': state['tripToken'],
                'revision': state['revision']}
        self.command('cancel_rider', 'R-002')
        self.assertEqual(t.command('R-002', data)[0], 403)
        self.assertFalse(t.riders['R-002']['riderConfirmed'])
        self.command('reset')
        self.command('begin')
        state = t.snapshot('R-002')
        data.update(tripToken=state['tripToken'], revision=state['revision'])
        self.command('unable_pickup', rider='R-002')
        self.assertEqual(t.command('R-002', data)[0], 403)
        self.assertFalse(t.riders['R-002']['riderConfirmed'])

    def test_confirmation_rejects_wrong_trip_and_future_revision(self):
        t = self.trip
        old = t.token
        self.command('reset')
        data = {'action': 'confirm_rider', 'tripToken': old, 'revision': 0}
        self.assertEqual(t.command('R-002', data)[0], 409)
        data.update(tripToken=t.token, revision=t.revision + 1)
        self.assertEqual(t.command('R-002', data)[0], 409)
        self.assertFalse(t.riders['R-002']['riderConfirmed'])

    def test_simultaneous_cancellations_share_old_revision(self):
        for order in (('R-001', 'R-002'), ('R-002', 'R-001')):
            with self.subTest(order=order):
                self.command('reset')
                self.command('begin')
                t = self.trip
                state = t.snapshot(order[0])
                data = {'action': 'cancel_rider', 'tripToken': t.token,
                        'revision': state['revision']}
                for token in order:
                    self.assertEqual(t.command(token, data)[0], 200)
                self.assertEqual(t.stage, 5)
                self.assertEqual(t.planned(), [])
                self.assertTrue(t.auto_reset_pending)
                self.assertTrue(all(r['status'] == 'cancelled' for r in t.riders.values()))
                messages = [m for m in t.messages if m['text'] == 'I have cancelled my pickup.']
                self.assertEqual(len(messages), 2)
                self.assertEqual({m['from'] for m in messages}, set(order))
                revision = t.revision
                self.assertEqual(t.command(order[0], data)[0], 200)
                self.assertEqual(t.revision, revision)
                self.assertEqual(len([m for m in t.messages if m['text'] == 'I have cancelled my pickup.']), 2)

    def test_all_cancelled_resets_without_ride_completion_claims(self):
        t = self.trip
        self.command('begin')
        original = t.token
        for token in ('R-001', 'R-002'):
            self.assertEqual(self.command('cancel_rider', token)[0], 200)
        self.assertEqual(t.stage, 5)
        self.assertTrue(t.auto_reset_pending)
        self.assertEqual(t.planned(), [])
        for token in ('R-001', 'R-002'):
            self.assertEqual(t.riders[token]['status'], 'cancelled')
            self.assertIsNone(t.riders[token]['pickedAt'])
            self.assertIsNone(t.riders[token]['droppedAt'])
            for reporter in (token, 'D-001'):
                self.assertEqual(t.completion_claim(reporter, {
                    'tripToken': original, 'riderToken': token,
                    'claimId': f'{reporter}-{token}'})[0], 409)
        self.assertEqual(t.completion_claims, {})
        self.assertEqual(self.ack('D-001')[0], 200)
        self.assertFalse(t.maybe_auto_reset())
        self.now += RESET_MIN_WAIT
        self.assertTrue(t.maybe_auto_reset())
        self.assertNotEqual(t.token, original)
        self.assertEqual(t.stage, 0)

    def test_mixed_confirm_and_cancel_share_revision(self):
        for first in ('confirm_rider', 'cancel_rider'):
            with self.subTest(first=first):
                self.command('reset')
                self.command('begin')
                t = self.trip
                state = t.snapshot('R-001')
                actions = {'confirm_rider': 'R-001', 'cancel_rider': 'R-002'}
                second = next(action for action in actions if action != first)
                for action in (first, second):
                    data = {'action': action, 'tripToken': t.token, 'revision': state['revision']}
                    self.assertEqual(t.command(actions[action], data)[0], 200)
                self.assertTrue(t.riders['R-001']['riderConfirmed'])
                self.assertEqual(t.riders['R-001']['status'], 'waiting')
                self.assertEqual(t.riders['R-002']['status'], 'cancelled')
                self.assertEqual(t.planned(), [1, 4])

    def test_cancellation_rejects_wrong_trip_and_future_revision(self):
        t = self.trip
        old = t.token
        self.command('reset')
        data = {'action': 'cancel_rider', 'tripToken': old, 'revision': 0}
        self.assertEqual(t.command('R-002', data)[0], 409)
        data.update(tripToken=t.token, revision=t.revision + 1)
        self.assertEqual(t.command('R-002', data)[0], 409)
        self.assertEqual(t.riders['R-002']['status'], 'waiting')

    def test_stale_cancellation_cannot_override_missed_or_onboard(self):
        t = self.trip
        self.command('begin')
        state = t.snapshot('R-001')
        data = {'action': 'cancel_rider', 'tripToken': t.token, 'revision': state['revision']}
        self.command('unable_pickup', rider='R-001')
        self.assertEqual(t.command('R-001', data)[0], 403)
        self.assertEqual(t.riders['R-001']['status'], 'missed')
        self.command('reset')
        self.command('begin')
        state = t.snapshot('R-001')
        data.update(tripToken=t.token, revision=state['revision'])
        self.command('skip')
        self.confirm('R-001')
        self.assertEqual(self.pickup('R-001', 'D-001')[0], 200)
        self.assertEqual(t.command('R-001', data)[0], 403)
        self.assertEqual(self.pickup('R-001', 'R-001')[0], 200)
        self.assertEqual(t.command('R-001', data)[0], 403)
        self.assertEqual(t.riders['R-001']['status'], 'onboard')

    def test_other_stale_rider_actions_remain_rejected(self):
        t = self.trip
        self.command('begin')
        self.command('unable_pickup', rider='R-002')
        old_revision = t.revision
        self.confirm('R-001')
        data = {'action': 'skip_grace', 'tripToken': t.token,
                'revision': old_revision}
        self.assertEqual(t.command('R-002', data)[0], 409)
        self.assertFalse(t.riders['R-002']['graceSkipped'])

    def test_stale_commands(self):
        t = self.trip
        revision = t.revision
        token = t.token
        self.command('begin')
        self.assertEqual(t.command('D-001', {'action':'skip', 'tripToken':token, 'revision':revision})[0], 409)
        self.command('reset')
        self.assertEqual(t.pickup('D-001', {'tripToken':token,'riderToken':'R-001'})[0], 409)

    def test_missed_second_rider(self):
        t = self.trip
        self.command('begin')
        self.command('skip')
        self.confirm('R-001')
        self.pickup('R-001', 'D-001')
        self.pickup('R-001', 'R-001')
        self.command('skip')
        self.assertEqual(self.command('miss_pickup')[0], 200)
        self.assertEqual(t.stage, 4)
        self.assertEqual(t.riders['R-002']['status'], 'missed')
        self.assertEqual(t.planned(), [4])
        self.assertEqual(t.remaining, 1020)
        self.assertFalse(t.snapshot('R-002')['riders']['R-002']['erAvailable'])
        elapsed = t.elapsed
        self.assertEqual(self.command('skip_grace', 'R-002')[0], 200)
        self.assertEqual(t.elapsed, elapsed)
        self.assertTrue(t.snapshot('R-002')['riders']['R-002']['erAvailable'])
        self.assertFalse(t.snapshot('R-001')['riders']['R-001']['erAvailable'])
        self.assertEqual(self.pickup('R-002', 'R-002')[0], 409)
        self.command('skip')
        self.assertEqual(t.riders['R-001']['status'], 'completed')
        self.assertEqual(t.riders['R-002']['status'], 'missed')

    def test_late_recovery(self):
        t = self.trip
        self.command('begin')
        self.command('skip')
        self.now += 6
        t.snapshot('R-001')
        self.assertEqual(self.command('skip_grace', 'R-001')[0], 200)
        self.assertTrue(t.snapshot('R-001')['riders']['R-001']['erAvailable'])
        self.confirm('R-001')
        self.pickup('R-001', 'D-001')
        self.pickup('R-001', 'R-001')
        self.assertFalse(t.snapshot('R-001')['riders']['R-001']['erAvailable'])
        self.assertEqual(t.stage, 2)

    def test_cancel_and_private_messages(self):
        t = self.trip
        self.command('begin')
        self.assertEqual(self.command('cancel_rider', 'R-002')[0], 200)
        self.assertEqual(t.planned(), [1, 4])
        self.assertFalse(t.snapshot('R-002')['riders']['R-002']['erAvailable'])
        msg = {'tripToken': t.token, 'to': 'D-001', 'text': 'Are you still coming?', 'messageId': '1'}
        self.assertEqual(t.message('R-001', msg)[0], 200)
        self.assertEqual(t.message('R-001', msg)[0], 200)
        self.assertEqual(len(t.snapshot('D-001')['messages']), 2) # cancellation + inquiry; participation requests are not chat messages
        self.assertEqual(len(t.snapshot('R-001')['messages']), 1)
        self.assertEqual(len(t.snapshot('R-002')['messages']), 1) # voluntary cancellation only
        self.assertEqual(t.message('R-001', {**msg, 'to': 'R-002'})[0], 403)
        self.command('skip')
        self.confirm('R-001')
        self.pickup('R-001', 'D-001')
        self.pickup('R-001', 'R-001')
        self.assertEqual(t.stage, 4)
        self.assertEqual(t.remaining, 1080)

    def test_pickup_readiness_window(self):
        t = self.trip
        self.assertFalse(t.snapshot('R-001')['riders']['R-001']['confirmationRequested'])
        self.command('begin')
        state = t.snapshot('R-001')
        self.assertTrue(state['riders']['R-001']['confirmationRequested'])
        self.assertTrue(state['riders']['R-002']['confirmationRequested'])
        self.assertIsNone(t.eligible)
        self.assertIsNone(state['riders']['R-001']['graceRemaining'])
        self.command('delay')
        self.assertGreater(t.eta(2), 300)
        self.assertTrue(t.snapshot('R-002')['riders']['R-002']['confirmationRequested'])
        self.confirm('R-002')
        self.assertIsNone(t.eligible)
        self.command('skip')
        self.confirm('R-001')
        self.assertEqual(t.eligible, 'R-001')
        self.assertIsNone(t.snapshot('R-001')['riders']['R-001']['graceRemaining'])
        self.now += 6
        self.assertIsNotNone(t.snapshot('R-001')['riders']['R-001']['graceRemaining'])

    def test_confirmation_available_on_departure_before_arrival_threshold(self):
        t = self.trip
        self.command('begin')
        self.assertGreater(t.eta(2), 300)
        state = t.snapshot('R-002')['riders']['R-002']
        self.assertTrue(state['confirmationRequested'])
        self.assertFalse(state['arrivalNoticeReached'])
        self.confirm('R-002')
        self.assertIsNone(t.eligible)

    def test_delay_cap_and_maximum_wait(self):
        t = self.trip
        self.command('begin')
        for _ in range(3):
            self.assertEqual(self.command('delay')[0], 200)
        self.assertEqual(self.command('delay')[0], 409)
        self.assertEqual(t.remaining, DURATIONS[1] + MAX_DELAY)
        self.command('skip')
        self.now += 181
        t.snapshot('R-002')
        self.assertIsNotNone(t.riders['R-001']['graceStart'])
        self.now += 5
        self.assertIsNotNone(t.snapshot('R-002')['riders']['R-002']['graceRemaining'])
        self.assertEqual(self.command('running_late', rider='R-001')[0], 200)
        self.assertEqual(t.remaining, 0)

    def test_grace_boundaries(self):
        t = self.trip
        self.command('begin')
        self.now += DURATIONS[1] - 59
        state = t.snapshot('R-001')['riders']['R-001']
        self.assertEqual(state['pickupEta'], 59)
        self.assertIsNone(state['graceRemaining'])
        self.assertFalse(state['erAvailable'])
        self.command('skip')
        self.now += 4
        state = t.snapshot('R-001')['riders']['R-001']
        self.assertEqual(state['pickupEta'], 1)
        self.assertIsNone(state['graceRemaining'])
        self.now += 1
        state = t.snapshot('R-001')['riders']['R-001']
        self.assertEqual(state['pickupEta'], 0)
        self.assertEqual(state['graceRemaining'], 300)
        self.assertFalse(state['erAvailable'])
        self.now += 299
        state = t.snapshot('R-001')['riders']['R-001']
        self.assertEqual(state['graceRemaining'], 1)
        self.assertFalse(state['erAvailable'])
        self.now += 1
        state = t.snapshot('R-001')['riders']['R-001']
        self.assertEqual(state['graceRemaining'], 0)
        self.assertTrue(state['erAvailable'])

    def test_driver_unable_pickup_still_requires_grace(self):
        t = self.trip
        self.command('begin')
        self.assertEqual(self.command('unable_pickup', rider='R-001')[0], 200)
        state = t.snapshot('R-001')['riders']['R-001']
        self.assertEqual(state['status'], 'missed')
        self.assertEqual(state['graceRemaining'], 300)
        self.assertFalse(state['erAvailable'])
        self.assertEqual(self.command('skip_grace', 'R-001')[0], 200)
        self.assertTrue(t.snapshot('R-001')['riders']['R-001']['erAvailable'])

    def test_departure_with_offline_unanswered_riders(self):
        t = self.trip
        t.seen.clear()
        t.snapshot('D-001')
        self.assertEqual(self.command('begin')[0], 200)
        self.assertEqual(t.stage, 1)
        self.assertEqual(t.planned(), [1, 2, 3, 4])
        self.assertFalse(t.riders['R-001']['riderConfirmed'])
        self.command('skip')
        self.assertIsNone(t.eligible)
        self.assertEqual(self.pickup('R-001', 'D-001')[0], 409)
        self.assertEqual(self.command('miss_pickup')[0], 200)
        self.assertEqual(t.stage, 2)
        self.assertEqual(t.riders['R-001']['status'], 'missed')
        self.assertFalse(t.snapshot('R-001')['riders']['R-001']['erAvailable'])

    def test_predeparture_confirmation_and_cancellation(self):
        t = self.trip
        self.confirm('R-001')
        self.assertEqual(t.stage, 0)
        self.assertIsNone(t.eligible)
        self.assertEqual(self.pickup('R-001', 'D-001')[0], 409)
        self.assertEqual(self.command('cancel_rider', 'R-002')[0], 200)
        self.assertFalse(t.snapshot('R-002')['riders']['R-002']['erAvailable'])
        self.assertEqual(self.command('begin')[0], 200)
        self.assertEqual(t.planned(), [1, 4])
        self.assertEqual(self.command('skip')[0], 200)
        self.assertEqual(t.eligible, 'R-001')
        self.assertEqual(self.pickup('R-001', 'D-001')[0], 200)
        self.assertEqual(self.pickup('R-001', 'R-001')[0], 200)
        self.assertEqual(t.stage, 4)

    def test_one_unanswered_at_departure_can_confirm_later(self):
        t = self.trip
        self.confirm('R-001')
        self.assertEqual(self.command('begin')[0], 200)
        self.assertFalse(t.riders['R-002']['riderConfirmed'])
        self.assertEqual(self.command('skip')[0], 200)
        self.assertEqual(t.eligible, 'R-001')
        self.pickup('R-001', 'D-001')
        self.pickup('R-001', 'R-001')
        self.confirm('R-002')
        self.command('skip')
        self.assertEqual(t.eligible, 'R-002')
        self.pickup('R-002', 'D-001')
        self.pickup('R-002', 'R-002')
        self.assertEqual(t.stage, 3)

    def test_broadcast_before_both_pickups(self):
        t = self.trip
        self.confirm('R-001')
        self.confirm('R-002')
        self.assertIsNone(t.eligible)
        self.assertEqual(self.command('begin')[0], 200)
        for token in ('R-001', 'R-002'):
            self.assertTrue(t.riders[token]['driverConfirmed'])
            self.assertEqual(t.riders[token]['status'], 'waiting')
            notices = [m for m in t.snapshot(token)['messages'] if m['from'] == 'D-001']
            self.assertEqual(len(notices), 1)
            self.assertEqual(notices[0]['text'], 'Your driver is on their way.')
        self.assertEqual(self.command('begin')[0], 409)
        self.assertIsNone(t.eligible)
        self.command('skip')
        self.assertEqual(t.eligible, 'R-001')
        self.assertEqual(self.pickup('R-002', 'D-001')[0], 409)
        self.assertEqual(self.pickup('R-002', 'R-002')[0], 409)
        self.assertEqual(self.pickup('R-001', 'R-001')[0], 200)
        self.assertEqual(self.pickup('R-001', 'D-001')[0], 200)
        self.assertIsNone(t.eligible)
        self.command('skip')
        self.assertEqual(t.eligible, 'R-002')
        self.assertEqual(self.pickup('R-002', 'D-001')[0], 200)
        self.assertEqual(self.pickup('R-002', 'R-002')[0], 200)
        self.assertEqual(t.stage, 3)

    def test_departure_notifies_unanswered_but_not_cancelled(self):
        t = self.trip
        self.command('cancel_rider', 'R-002')
        self.assertEqual(self.command('begin')[0], 200)
        self.assertTrue(t.riders['R-001']['driverConfirmed'])
        self.assertFalse(t.riders['R-001']['riderConfirmed'])
        self.assertFalse(t.riders['R-002']['driverConfirmed'])
        self.assertFalse(any(m['from'] == 'D-001' for m in t.snapshot('R-002')['messages']))
        self.command('skip')
        self.assertIsNone(t.eligible)
        self.confirm('R-001')
        self.assertEqual(t.eligible, 'R-001')
        self.assertEqual(self.pickup('R-001', 'D-001')[0], 200)
        self.assertEqual(self.pickup('R-001', 'R-001')[0], 200)
        self.assertEqual(t.stage, 4)

if __name__ == '__main__':
    unittest.main()
