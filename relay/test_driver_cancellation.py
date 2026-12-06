"""Driver cancellation is atomic, independent of rider responses, and reportable once."""
import unittest
from server import Trip, RESET_FALLBACK


class DriverCancellationTests(unittest.TestCase):
    def setUp(self):
        self.now = 1000
        self.trip = Trip(clock=lambda: self.now)

    def cmd(self, action, who='D-001', **kwargs):
        data = {'action': action, 'tripToken': self.trip.token, 'revision': self.trip.revision}
        data.update(kwargs)
        return self.trip.command(who, data)

    def pickup(self, rider):
        self.assertEqual(self.cmd('confirm_rider', rider)[0], 200)
        self.assertEqual(self.cmd('skip')[0], 200)
        for who in ('D-001', rider):
            self.assertEqual(self.trip.pickup(who, {'tripToken': self.trip.token, 'riderToken': rider})[0], 200)

    def assert_affected(self, token):
        state = self.trip.snapshot(token)
        record = state['riders'][token]
        self.assertEqual(record['status'], 'driver_cancelled')
        self.assertTrue(record['erAvailable'])
        self.assertIsNone(record['droppedAt'])
        self.assertIsNone(state['eligibleRider'])
        self.assertEqual(state['stage'], 5)
        alerts = self.trip.notifications(token)['alerts']
        self.assertEqual(sum(a['kind'] == 'commute_cancelled' for a in alerts), 1)
        self.assertIn('erh_available', [a['kind'] for a in alerts])
        self.assertNotIn('arriving_soon', [a['kind'] for a in alerts])
        self.assertNotIn('departure', [a['kind'] for a in alerts])
        self.assertEqual(self.trip.completion_claim(token, {'tripToken': self.trip.token, 'riderToken': token, 'claimId': 'fake'})[0], 409)

    def test_cancel_before_departure(self):
        for rider in ('R-001', 'R-002'):
            self.cmd('confirm_rider', rider)
        status, state = self.cmd('cancel_commute')
        self.assertEqual(status, 200)
        self.assertEqual(state['driverCancellation'], {'affectedRiderTokens': ['R-001', 'R-002'], 'onboardRiderTokens': [], 'beforeDeparture': True})
        for token in ('R-001', 'R-002'):
            self.assert_affected(token)
        self.assertEqual(self.cmd('begin')[0], 409)

    def test_cancel_during_approach(self):
        for rider in ('R-001', 'R-002'):
            self.cmd('confirm_rider', rider)
        self.cmd('begin')
        self.cmd('cancel_commute')
        self.assertFalse(self.trip.driver_cancellation['beforeDeparture'])
        self.assert_affected('R-001')
        self.assert_affected('R-002')
        self.assertEqual(self.cmd('skip')[0], 409)
        self.assertEqual(self.cmd('confirm_rider', 'R-001')[0], 403)
        self.assertEqual(self.trip.pickup('D-001', {'tripToken': self.trip.token, 'riderToken': 'R-001'})[0], 409)

    def test_cancel_with_onboard_and_waiting_riders(self):
        self.cmd('begin')
        self.pickup('R-001')
        self.cmd('confirm_rider', 'R-002')
        self.cmd('cancel_commute')
        self.assertEqual(self.trip.driver_cancellation['onboardRiderTokens'], ['R-001'])
        self.assertIsNotNone(self.trip.riders['R-001']['pickedAt'])
        self.assert_affected('R-001')
        self.assert_affected('R-002')
        self.assertIn('safe stop', self.trip.notifications('R-001')['alerts'][0]['body'])
        self.assertEqual(self.trip.pickup('D-001', {'tripToken': self.trip.token, 'riderToken': 'R-001'})[0], 409)

    def test_cancel_after_first_dropoff_preserves_completion(self):
        self.cmd('begin')
        self.pickup('R-001')
        self.pickup('R-002')
        self.cmd('skip')
        saved = self.trip.riders['R-002'].copy()
        self.cmd('cancel_commute')
        self.assertEqual(self.trip.riders['R-002'], saved)
        self.assertEqual(self.trip.driver_cancellation['affectedRiderTokens'], ['R-001'])
        self.assert_affected('R-001')
        self.assertNotIn('commute_cancelled', [a['kind'] for a in self.trip.notifications('R-002')['alerts']])
        self.assertEqual(self.trip.completion_claim('D-001', {'tripToken': self.trip.token, 'riderToken': 'R-002', 'claimId': 'completed'})[0], 200)

    def test_stale_cancel_ignores_unrelated_rider_response_and_is_idempotent(self):
        self.cmd('begin')
        rev = self.trip.revision
        self.cmd('cancel_rider', 'R-002')
        self.assertEqual(self.cmd('cancel_commute', revision=rev)[0], 200)
        self.assertEqual(self.trip.driver_cancellation['affectedRiderTokens'], ['R-001'])
        messages = self.trip.messages.copy()
        self.assertEqual(self.cmd('cancel_commute', revision=rev)[0], 200)
        self.assertEqual(self.trip.messages, messages)
        self.assertFalse(self.trip.riders['R-002']['status'] == 'driver_cancelled')

    def test_wrong_trip_rider_and_future_revision_rejected(self):
        self.assertEqual(self.cmd('cancel_commute', 'R-001')[0], 403)
        self.assertEqual(self.cmd('cancel_commute', tripToken='old')[0], 409)
        self.assertEqual(self.cmd('cancel_commute', revision=100)[0], 409)
        self.assertIsNone(self.trip.driver_cancellation)

    def test_cancellation_resets_driver_but_preserves_recovery(self):
        for rider in ('R-001', 'R-002'):
            self.cmd('confirm_rider', rider)
        original = self.trip.token
        self.cmd('cancel_commute')
        self.assertEqual(self.trip.completion_ack('D-001', {'tripToken': original})[0], 200)
        self.assertNotEqual(self.trip.token, original)
        self.assertEqual(self.trip.stage, 0)
        self.now += RESET_FALLBACK + 1
        self.assertFalse(self.trip.maybe_auto_reset())
        for rider in ('R-001', 'R-002'):
            state = self.trip.view(rider)
            self.assertEqual(state['tripToken'], original)
            self.assertTrue(state['riders'][rider]['erAvailable'])
            self.assertTrue(state['recoveryArchived'])
            self.assertIn('commute_cancelled', [a['kind'] for a in self.trip.view(rider, True)['alerts']])
        self.assertEqual(self.cmd('begin')[0], 409)
        self.assertEqual(self.cmd('cancel_commute')[0], 409)
        self.assertEqual(self.trip.dispatch('/message', 'R-001', {'tripToken': original, 'to': 'D-001', 'text': 'test', 'messageId': 'old'})[0], 409)
        for rider in ('R-001', 'R-002'):
            status, state = self.trip.dispatch('/command', rider, {'action': 'release_recovery', 'tripToken': original})
            self.assertEqual(status, 200)
            self.assertEqual(state['tripToken'], self.trip.token)
        self.assertEqual(self.cmd('begin')[0], 200)

    def test_cancelled_trip_claim_survives_driver_reset(self):
        original = self.trip.token
        self.cmd('cancel_commute')
        self.trip.completion_ack('D-001', {'tripToken': original})
        body = {'tripToken': original, 'claimId': 'late-cancel-report'}
        self.assertTrue(self.trip.dispatch('/cancellation_claim', 'D-001', body)[1]['granted'])
        self.assertFalse(self.trip.dispatch('/cancellation_claim', 'D-001', {**body, 'claimId': 'duplicate'})[1]['granted'])
        self.assertEqual(self.trip.dispatch('/command', 'D-001', {'tripToken': original, 'action': 'begin', 'revision': 0})[0], 409)
        self.assertEqual(self.trip.dispatch('/completion_ack', 'D-001', {'tripToken': original})[0], 200)

    def test_cancel_fallback_keeps_recovery_until_explicit_global_reset(self):
        original = self.trip.token
        self.cmd('cancel_commute')
        self.now += RESET_FALLBACK
        self.assertTrue(self.trip.maybe_auto_reset())
        self.assertNotEqual(self.trip.token, original)
        self.assertEqual(self.trip.view('R-001')['tripToken'], original)
        self.assertEqual(self.cmd('reset')[0], 200)
        self.assertEqual(self.trip.view('R-001')['tripToken'], self.trip.token)
        self.assertEqual(self.trip.view('R-001', True)['alerts'], [])

    def test_completed_passenger_can_ack_old_trip_after_driver_reset(self):
        self.cmd('begin')
        self.pickup('R-001')
        self.pickup('R-002')
        self.cmd('skip')
        original = self.trip.token
        self.cmd('cancel_commute')
        self.trip.completion_ack('D-001', {'tripToken': original})
        self.assertEqual(self.trip.view('R-002')['riders']['R-002']['status'], 'completed')
        self.assertTrue(self.trip.dispatch('/completion_claim', 'R-002', {'tripToken': original, 'riderToken': 'R-002', 'claimId': 'late-completion'})[1]['granted'])
        self.assertEqual(self.trip.dispatch('/completion_ack', 'R-002', {'tripToken': original})[0], 200)
        self.assertEqual(self.trip.view('R-002')['tripToken'], self.trip.token)
        self.assertTrue(self.trip.view('R-001')['riders']['R-001']['erAvailable'])

    def test_previously_missed_passenger_retains_recovery_after_driver_reset(self):
        self.cmd('confirm_rider', 'R-002')
        self.cmd('begin')
        self.cmd('skip')
        self.cmd('miss_pickup')
        original = self.trip.token
        self.cmd('cancel_commute')
        self.trip.completion_ack('D-001', {'tripToken': original})
        self.assertEqual(self.trip.view('R-001')['riders']['R-001']['status'], 'missed')
        status, _ = self.trip.dispatch('/command', 'R-001', {'action': 'skip_grace',
            'tripToken': original, 'revision': self.trip.view('R-001')['revision']})
        self.assertEqual(status, 200)
        self.assertTrue(self.trip.view('R-001')['riders']['R-001']['erAvailable'])
        self.assertTrue(self.trip.view('R-002')['riders']['R-002']['erAvailable'])

    def test_single_server_report_reservation(self):
        body = {'tripToken': self.trip.token, 'claimId': 'one'}
        self.assertEqual(self.trip.cancellation_claim('D-001', body)[0], 409)
        self.cmd('cancel_commute')
        self.assertEqual(self.trip.cancellation_claim('R-001', body)[0], 403)
        first = self.trip.cancellation_claim('D-001', body)
        self.assertTrue(first[1]['granted'])
        self.assertEqual(first, self.trip.cancellation_claim('D-001', body))
        self.assertFalse(self.trip.cancellation_claim('D-001', {**body, 'claimId': 'two'})[1]['granted'])
        self.assertEqual(first[1]['cancellation'], self.trip.driver_cancellation)
        self.cmd('reset')
        self.assertEqual(self.trip.cancellation_claim('D-001', body)[0], 409)

    def test_http_cancellation_report_and_rider_notifications(self):
        import json
        import threading
        from unittest.mock import patch
        from urllib.request import Request, urlopen
        import server
        with patch.object(server, 'TRIP', self.trip), server.create_server(port=0) as httpd:
            thread = threading.Thread(target=httpd.serve_forever, daemon=True)
            thread.start()
            base = f'http://127.0.0.1:{httpd.server_address[1]}'
            def request(path, participant, data=None):
                headers = {'X-Demo-Participant': participant, 'Content-Type': 'application/json'}
                body = None if data is None else json.dumps(data).encode()
                with urlopen(Request(base + path, data=body, headers=headers), timeout=3) as response:
                    return json.load(response)
            try:
                for rider in ('R-001', 'R-002'):
                    state = request('/state', rider)
                    request('/command', rider, {'action': 'confirm_rider', 'tripToken': state['tripToken'], 'revision': state['revision']})
                state = request('/state', 'D-001')
                state = request('/command', 'D-001', {'action': 'cancel_commute', 'tripToken': state['tripToken'], 'revision': state['revision']})
                claim = request('/cancellation_claim', 'D-001', {'tripToken': state['tripToken'], 'claimId': 'http-test'})
                self.assertTrue(claim['granted'])
                for rider in ('R-001', 'R-002'):
                    alerts = request('/notifications', rider)['alerts']
                    self.assertIn('commute_cancelled', [a['kind'] for a in alerts])
                request('/completion_ack', 'D-001', {'tripToken': state['tripToken']})
                next_state = request('/state', 'D-001')
                self.assertNotEqual(next_state['tripToken'], state['tripToken'])
                for rider in ('R-001', 'R-002'):
                    recovery = request('/state', rider)
                    self.assertEqual(recovery['tripToken'], state['tripToken'])
                    self.assertTrue(recovery['riders'][rider]['erAvailable'])
                    released = request('/command', rider, {'action': 'release_recovery', 'tripToken': state['tripToken']})
                    self.assertEqual(released['tripToken'], next_state['tripToken'])
            finally:
                httpd.shutdown()
                thread.join(timeout=3)
