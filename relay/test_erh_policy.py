"""ERH gate tests using the same fictional journey as the phones."""
import unittest
from unittest.mock import patch
import erh_policy
from server import Trip


class EligibilityTests(unittest.TestCase):
    def setUp(self):
        self.now = 1000
        self.trip = Trip(clock=lambda: self.now)

    def command(self, action, participant='D-001', **kwargs):
        return self.trip.command(participant, dict(action=action, tripToken=self.trip.token,
            revision=self.trip.revision, **kwargs))

    def cancellation(self, reason='family_emergency', rider='R-001', confirm=True, skip=True):
        if confirm:
            self.assertEqual(self.command('confirm_rider', rider)[0], 200)
        if self.trip.stage == 0:
            self.assertEqual(self.command('begin')[0], 200)
        self.assertEqual(self.command('unable_pickup', riderToken=rider, cancellationReason=reason)[0], 200)
        if skip:
            self.assertEqual(self.command('skip_grace', rider)[0], 200)

    def assess(self, reason='carpool_partner_unavailable', participant='R-001', **kwargs):
        body = {'tripToken': self.trip.token, 'reason': reason, 'connection': 'none', **kwargs}
        return self.trip.erh_assess(participant, body)

    def level(self, expected, reason='carpool_partner_unavailable', **kwargs):
        status, result = self.assess(reason, **kwargs)
        self.assertEqual(status, 200, result)
        self.assertEqual(result['level'], expected, result)
        self.assertTrue(result['simulationOnly'])
        self.assertFalse(result['dispatchAuthorized'])

    def test_verified_demo_cancellation_level_one(self):
        self.cancellation()
        self.level(1)
        self.level(1)  # repeat assessment has no booking side effect
        self.assertEqual(self.trip.riders['R-001']['status'], 'missed')

    def test_transit_connection_pending_clarification(self):
        self.cancellation()
        for connection in ('planned', 'missed'):
            self.level(2, connection=connection)
        with patch.object(erh_policy, 'POLICY', erh_policy.Policy(allow_qualifying_transit_connection=True)):
            self.level(1, connection='planned')
            self.level(1, connection='missed')
            self.level(3, 'missed_transit_only', connection='missed')

    def test_unconfirmed_or_incomplete_grace(self):
        self.cancellation(skip=False)
        self.level(2)
        self.command('skip_grace', 'R-001')
        self.level(1)
        self.cancellation(rider='R-002', confirm=False)
        self.level(2, participant='R-002')

    def test_independent_riders(self):
        self.cancellation()
        self.level(1)
        self.level(2, participant='R-002')
        self.cancellation('vehicle_breakdown', rider='R-002')
        self.level(2, participant='R-002')
        self.level(1)

    def test_other_requires_description_and_review(self):
        for other in ('', '  ', 'x'*301, None):
            self.assertEqual(self.assess('other', other=other)[0], 400)
        self.level(2, 'other', other='Fictional unexpected event')
        self.assertNotIn('Fictional unexpected event', str(self.trip.snapshot('R-001')))

    def test_reasons_requiring_review(self):
        for reason in ('personal_emergency', 'family_emergency', 'unexpected_overtime', 'bicycle_incident', 'missed_pickup'):
            self.level(2, reason)

    def test_excluded_reasons(self):
        for reason in ('missed_transit_only', 'known_absence', 'voluntary_cancellation'):
            self.level(3, reason)
        self.cancellation('known_absence')
        self.level(3)

    def test_bare_missed_pickup_never_automatically_eligible(self):
        self.command('confirm_rider', 'R-001')
        self.command('begin')
        self.command('skip')
        self.command('miss_pickup')
        self.command('skip_grace', 'R-001')
        self.level(2)

    def test_profile_and_direction_rules(self):
        self.cancellation()
        for key in ('registered', 'participating_workplace', 'sustainable_travel_today'):
            with patch.object(erh_policy, 'DEMO_PROFILE', dict(erh_policy.DEMO_PROFILE, **{key: False})):
                self.level(3)
        with patch.object(erh_policy, 'DEMO_PROFILE', dict(erh_policy.DEMO_PROFILE, direction='workbound')):
            self.level(3)
            self.level(2, 'bicycle_incident')
        with patch.object(erh_policy, 'POLICY', erh_policy.Policy(accept_demo_driver_declaration=False)):
            self.level(2)

    def test_rider_cannot_set_driver_evidence(self):
        self.assertEqual(self.command('unable_pickup', 'R-001', cancellationReason='family_emergency')[0], 403)
        self.level(2)
        self.assertEqual(self.command('unable_pickup', riderToken='R-001', cancellationReason=['bad'])[0], 400)
        self.assertNotIn('R-001', self.trip.erh_driver_reasons)
        self.assertEqual(self.assess(participant='D-001')[0], 403)

    def test_driver_reason_is_not_overwritten_or_shared(self):
        self.cancellation('vehicle_breakdown')
        self.command('unable_pickup', riderToken='R-001', cancellationReason='family_emergency')
        self.level(2)
        self.assertNotIn('vehicle_breakdown', str(self.trip.snapshot('R-002')))
        self.command('reset')
        self.assertEqual(self.trip.erh_driver_reasons, {})

    def test_stale_and_invalid_requests(self):
        self.assertEqual(self.trip.erh_assess('R-001', {'tripToken': 'stale', 'reason': 'other', 'connection': 'none'})[0], 409)
        self.assertEqual(self.assess('invalid')[0], 400)
        self.assertEqual(self.assess(connection='invalid')[0], 400)
        self.assertEqual(self.assess(reason=['bad'])[0], 400)


    def test_pre_departure_whole_commute_eligibility(self):
        for rider in ('R-001', 'R-002'):
            self.command('confirm_rider', rider)
        self.assertEqual(self.command('cancel_commute', cancellationReason='family_emergency')[0], 200)
        for rider in ('R-001', 'R-002'):
            self.level(1, participant=rider)
            self.level(2, participant=rider, connection='planned')
        self.assertNotIn('family_emergency', str(self.trip.snapshot('R-001')))
        self.assertNotIn('family_emergency', str(self.trip.notifications('R-002')))
        claim = self.trip.cancellation_claim('D-001', {'tripToken': self.trip.token, 'claimId': 'report'})
        self.assertNotIn('family_emergency', str(claim))

    def test_archived_trip_is_assessed_only_for_retained_riders(self):
        original = self.trip.token
        for rider in ('R-001', 'R-002'):
            self.command('confirm_rider', rider)
        self.command('cancel_commute', cancellationReason='illness')
        self.trip.completion_ack('D-001', {'tripToken': original})
        self.assertNotEqual(self.trip.token, original)
        data = {'tripToken': original, 'reason': 'carpool_partner_unavailable', 'connection': 'none'}
        for rider in ('R-001', 'R-002'):
            self.assertEqual(self.trip.dispatch('/erh_assess', rider, data)[1]['level'], 1)
            self.assertEqual(self.trip.dispatch('/erh_assess', rider, {**data, 'tripToken': self.trip.token})[0], 409)
        self.assertEqual(self.trip.dispatch('/command', 'R-001', {'action': 'release_recovery', 'tripToken': original})[0], 200)
        self.assertEqual(self.trip.dispatch('/erh_assess', 'R-001', data)[0], 409)
        self.assertEqual(self.trip.dispatch('/erh_assess', 'R-002', data)[1]['level'], 1)
        self.assertEqual(self.trip.dispatch('/erh_assess', 'D-001', data)[0], 403)
        self.command('reset')
        self.assertEqual(self.trip.dispatch('/erh_assess', 'R-002', data)[0], 409)

    def test_cancellation_during_commute_requires_participation(self):
        self.command('begin')
        self.command('confirm_rider', 'R-001')
        self.command('cancel_commute', cancellationReason='unexpected_overtime')
        self.level(1, participant='R-001')
        self.assertEqual(self.trip.erh_assess('R-002', {'tripToken': self.trip.token, 'reason': 'carpool_partner_unavailable', 'connection': 'none'})[0], 409)

    def test_onboard_rider_can_qualify_after_safe_stop_cancellation(self):
        self.command('begin')
        self.command('confirm_rider', 'R-001')
        self.command('skip')
        for participant in ('D-001', 'R-001'):
            self.assertEqual(self.trip.pickup(participant, {'tripToken': self.trip.token, 'riderToken': 'R-001'})[0], 200)
        self.level(2)  # no recorded disruption yet
        self.command('cancel_commute', cancellationReason='illness')
        self.level(1)
        self.assertEqual(self.trip.erh_assess('R-002', {'tripToken': self.trip.token, 'reason': 'carpool_partner_unavailable', 'connection': 'none'})[0], 409)

    def test_whole_commute_unknown_or_invalid_reason(self):
        self.command('confirm_rider', 'R-001')
        self.assertEqual(self.command('cancel_commute', cancellationReason=['invalid'])[0], 400)
        self.assertIsNone(self.trip.driver_cancellation)
        self.assertEqual(self.command('cancel_commute')[0], 200)
        self.level(2)
        self.command('cancel_commute', cancellationReason='family_emergency')
        self.level(2)  # repeated cancellation cannot change original evidence

    def test_voluntary_rider_cancellation_cannot_claim_other_rider_evidence(self):
        self.command('confirm_rider', 'R-001')
        self.command('cancel_rider', 'R-002')
        self.command('cancel_commute', cancellationReason='family_emergency')
        self.level(1)
        self.level(3, participant='R-002')
        self.level(3, 'other', participant='R-002', other='Fictional claim')
        self.assertNotIn('R-002', self.trip.erh_driver_reasons)

    def test_missing_transit_answer_rejected(self):
        self.assertEqual(self.trip.erh_assess('R-001', {'tripToken': self.trip.token, 'reason': 'carpool_partner_unavailable'})[0], 400)

    def test_http_archived_assessment(self):
        import json
        import threading
        from urllib.request import Request, urlopen
        import server
        original = self.trip.token
        for rider in ('R-001', 'R-002'):
            self.command('confirm_rider', rider)
        self.command('cancel_commute', cancellationReason='family_emergency')
        self.trip.completion_ack('D-001', {'tripToken': original})
        with patch.object(server, 'TRIP', self.trip), server.create_server(port=0) as httpd:
            thread = threading.Thread(target=httpd.serve_forever, daemon=True)
            thread.start()
            try:
                endpoint = f'http://127.0.0.1:{httpd.server_address[1]}/erh_assess'
                data = json.dumps({'tripToken': original, 'reason': 'carpool_partner_unavailable', 'connection': 'none'}).encode()
                request = Request(endpoint, data=data, headers={'X-Demo-Participant': 'R-002', 'Content-Type': 'application/json'})
                with urlopen(request, timeout=3) as response:
                    result = json.load(response)
                    self.assertEqual(result['level'], 1)
                    self.assertFalse(result['dispatchAuthorized'])
            finally:
                httpd.shutdown()
                thread.join(timeout=3)


if __name__ == '__main__':
    unittest.main()
