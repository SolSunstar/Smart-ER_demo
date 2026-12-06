import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import erh_home_tokens as homes
from server import Trip


class HomeTokenTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        registry = patch.object(homes, 'REGISTRY', Path(folder.name) / 'home_tokens.json')
        registry.start()
        self.addCleanup(registry.stop)
        self.tokens = {}
        self.records = {}
        for participant in homes.HOME_REFERENCES:
            token, ref = homes.new_credential(participant)
            self.tokens[participant] = token
            self.records[participant] = homes.record(token, ref)
        homes.save_registry(self.records)
        self.trip = Trip(clock=lambda: 1000)
        self.original = self.trip.token
        for rider in ('R-001', 'R-002'):
            self.assertEqual(self.trip.command(rider, {'action': 'confirm_rider',
                'tripToken': self.original, 'revision': self.trip.revision})[0], 200)
        self.assertEqual(self.trip.command('D-001', {'action': 'cancel_commute',
            'tripToken': self.original, 'revision': self.trip.revision,
            'cancellationReason': 'family_emergency'})[0], 200)

    def verify(self, rider='R-001', **data):
        return self.trip.dispatch('/erh_destination', rider, {'tripToken': self.original,
            'reason': 'carpool_partner_unavailable', 'connection': 'none',
            'destinationId': 'home', **data})

    def test_two_distinct_registered_homes(self):
        for rider, token in self.tokens.items():
            status, result = self.verify(rider, homeToken=token)
            self.assertEqual(status, 200)
            self.assertEqual(result['level'], 1)
            self.assertTrue(result['homeVerified'])
            self.assertTrue(result['destinationVerified'])
            self.assertEqual(result['homeReference'], homes.HOME_REFERENCES[rider])
            self.assertFalse(result['dispatchAuthorized'])

    def test_missing_invalid_and_cross_rider_token(self):
        for token in (None, '', 'wrong', ['wrong'], self.tokens['R-002']):
            status, result = self.verify(homeToken=token, level=1)
            self.assertEqual(status, 200)
            self.assertEqual(result['level'], 2)
            self.assertFalse(result['homeVerified'])
            self.assertNotIn('homeReference', result)
        self.assertEqual(self.verify()[1]['level'], 2)

    def test_revoked_and_rotated_tokens(self):
        self.records['R-001']['active'] = False
        homes.save_registry(self.records)
        self.assertEqual(self.verify(homeToken=self.tokens['R-001'])[1]['level'], 2)
        replacement, ref = homes.new_credential('R-001')
        self.records['R-001'] = homes.record(replacement, ref)
        homes.save_registry(self.records)
        self.assertEqual(self.verify(homeToken=self.tokens['R-001'])[1]['level'], 2)
        self.assertEqual(self.verify(homeToken=replacement)[1]['level'], 1)
        self.assertEqual(self.verify('R-002', homeToken=self.tokens['R-002'])[1]['level'], 1)

    def test_home_token_never_overrides_policy(self):
        token = self.tokens['R-001']
        self.assertEqual(self.verify(homeToken=token, reason='other', other='Fictional')[1]['level'], 2)
        self.assertEqual(self.verify(homeToken=token, connection='missed')[1]['level'], 2)
        status, result = self.verify(homeToken=token, reason='missed_transit_only')
        self.assertEqual(status, 200)
        self.assertEqual(result['level'], 3)
        self.assertFalse(result['dispatchAuthorized'])
        self.assertEqual(self.verify('D-001', homeToken=token)[0], 403)

    def test_no_editable_address_or_reference_override(self):
        token = self.tokens['R-001']
        self.assertEqual(self.verify(homeToken=token, destinationText='Unregistered address')[0], 400)
        self.assertEqual(self.verify(homeToken=token, destinationId='scheduled')[0], 400)
        result = self.verify(homeToken=token, homeReference='DEMO-HOME-TAYLOR')[1]
        self.assertEqual(result['homeReference'], 'DEMO-HOME-JORDAN')

    def test_recovery_survives_driver_reset(self):
        self.trip.completion_ack('D-001', {'tripToken': self.original})
        self.assertNotEqual(self.trip.token, self.original)
        self.assertEqual(self.verify(homeToken=self.tokens['R-001'])[1]['level'], 1)
        self.trip.dispatch('/command', 'R-001', {'action': 'release_recovery', 'tripToken': self.original})
        self.assertEqual(self.verify(homeToken=self.tokens['R-001'])[0], 409)

    def test_registry_unreadable_fails_closed(self):
        for bad in ('{', '[]', '{"R-001":{"active":true,"sha256":"bad"}}'):
            homes.REGISTRY.write_text(bad)
            self.assertEqual(self.verify(homeToken=self.tokens['R-001'])[1]['level'], 2)
        homes.REGISTRY.unlink()
        self.assertEqual(self.verify(homeToken=self.tokens['R-001'])[1]['level'], 2)

    def test_credential_not_echoed_or_retained_in_trip(self):
        token = self.tokens['R-001']
        _, result = self.verify(homeToken=token)
        self.assertNotIn(token, json.dumps(result))
        self.assertNotIn(token, str(self.trip.__dict__))
        self.assertNotIn(token, homes.REGISTRY.read_text())
        self.assertNotIn(token, json.dumps(self.trip.view('R-001')))
        self.assertNotIn(token, json.dumps(self.trip.view('R-001', notifications=True)))
        _, claim = self.trip.dispatch('/cancellation_claim', 'D-001', {'tripToken': self.original})
        self.assertNotIn(token, json.dumps(claim))
        self.assertNotIn('homeReference', json.dumps(claim))
