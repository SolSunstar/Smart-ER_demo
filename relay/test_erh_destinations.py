import unittest
from unittest.mock import patch
import erh_policy
from server import Trip


class DestinationTests(unittest.TestCase):
    def setUp(self):
        self.trip = Trip(clock=lambda: 1000)
        self.original = self.trip.token
        for rider in ('R-001', 'R-002'):
            self.assertEqual(self.trip.command(rider, {'action': 'confirm_rider',
                'tripToken': self.original, 'revision': self.trip.revision})[0], 200)
        status, _ = self.trip.command('D-001', {'action': 'cancel_commute',
            'tripToken': self.original, 'revision': self.trip.revision,
            'cancellationReason': 'family_emergency'})
        self.assertEqual(status, 200)
        self.input = {'tripToken': self.original, 'reason': 'carpool_partner_unavailable',
                      'connection': 'none'}

    def verify(self, participant='R-001', **kwargs):
        return self.trip.dispatch('/erh_destination', participant,
                                  {**self.input, 'destinationId': 'scheduled', **kwargs})

    def test_personal_scheduled_destinations(self):
        for rider, name in [('R-001', 'North York Civic Centre'), ('R-002', 'Yorkdale Shopping Centre')]:
            status, result = self.verify(rider)
            self.assertEqual(status, 200)
            self.assertEqual(result['destination']['name'], name)
            self.assertEqual(result['level'], 1)
            self.assertTrue(result['destinationVerified'])
            self.assertFalse(result['dispatchAuthorized'])

    def test_station_selection_cannot_bypass_policy(self):
        for connection in ('none', 'planned', 'missed'):
            status, result = self.verify(destinationId='downsview_park', connection=connection, level=1)
            self.assertEqual(status, 200)
            self.assertEqual(result['level'], 2)
            self.assertTrue(result['stationVerified'])
            self.assertFalse(result['dispatchAuthorized'])
            self.assertEqual(result['destination']['detail'], '80 Carl Hall Rd, North York, ON')

    def test_policy_switch(self):
        with patch.object(erh_policy, 'POLICY', erh_policy.Policy(allow_qualifying_transit_connection=True)):
            self.assertEqual(self.verify(destinationId='maple')[1]['level'], 1)
            self.assertEqual(self.verify(destinationId='maple', reason='missed_transit_only')[1]['level'], 3)

    def test_address_cannot_replace_verified_station(self):
        for bad in ('fake_station', ['maple'], None):
            self.assertEqual(self.verify(destinationId=bad)[0], 400)
        self.assertEqual(self.verify(destinationId='maple', destinationText='Fake address')[0], 400)

    def test_other_requires_review_and_home_disallows_address_override(self):
        self.assertEqual(self.verify(destinationId='other_destination')[0], 400)
        self.assertEqual(self.verify(destinationId='other_destination', destinationText='x'*201)[0], 400)
        status, result = self.verify(destinationId='other_destination', destinationText='Fictional address')
        self.assertEqual(status, 200)
        self.assertEqual(result['level'], 2)
        self.assertFalse(result['destinationVerified'])
        self.assertNotIn('Fictional address', str(result))
        self.assertNotIn('Fictional address', str(self.trip.__dict__))
        self.assertEqual(self.verify(destinationId='home', destinationText='Fictional address')[0], 400)

    def test_review_never_promoted(self):
        status, result = self.verify(reason='other', other='Fictional event')
        self.assertEqual(status, 200)
        self.assertEqual(result['level'], 2)
        self.assertTrue(result['destinationVerified'])

    def test_ineligible_and_driver_blocked(self):
        status, result = self.verify(reason='known_absence')
        self.assertEqual(status, 200)
        self.assertEqual(result['level'], 3)
        self.assertFalse(result['dispatchAuthorized'])
        self.assertEqual(self.verify('D-001')[0], 403)
        self.assertEqual(self.verify(tripToken='wrong')[0], 409)

    def test_archived_recovery(self):
        self.trip.completion_ack('D-001', {'tripToken': self.original})
        self.assertNotEqual(self.trip.token, self.original)
        self.assertEqual(self.verify()[1]['level'], 1)
        self.assertEqual(self.verify(tripToken=self.trip.token)[0], 409)
        self.trip.dispatch('/command', 'R-001', {'action': 'release_recovery', 'tripToken': self.original})
        self.assertEqual(self.verify()[0], 409)
        self.assertEqual(self.verify('R-002')[0], 200)

    def test_catalogue_only_for_eligible_or_review(self):
        self.assertIn('destinations', self.trip.erh_assess('R-001', self.input)[1])
        self.assertNotIn('destinations', self.trip.erh_assess('R-001', {**self.input, 'reason': 'known_absence'})[1])

    def test_options_do_not_reveal_preliminary_level(self):
        for reason, other in [('carpool_partner_unavailable', ''), ('other', 'Demo'), ('known_absence', '')]:
            status, result = self.trip.dispatch('/erh_options', 'R-001',
                {**self.input, 'reason': reason, 'other': other})
            self.assertEqual(status, 200)
            self.assertEqual(set(result), {'destinations'})
            self.assertEqual(result['destinations'][0]['name'], 'North York Civic Centre')

    def test_options_reject_invalid_context(self):
        for participant, data, expected in [('D-001', self.input, 403),
                ('R-001', {**self.input, 'tripToken': 'wrong'}, 409),
                ('R-001', {**self.input, 'reason': 'other'}, 400)]:
            self.assertEqual(self.trip.dispatch('/erh_options', participant, data)[0], expected)

    def test_combined_message_matches_destination_result(self):
        result = self.verify(destinationId='other_destination', destinationText='Demo')[1]
        self.assertEqual(result['level'], 2)
        self.assertIn('destination requires manual review', result['eligibilityMessage'])
        result = self.verify()[1]
        self.assertEqual(result['level'], 1)
        self.assertIn('Fare and final authorization', result['eligibilityMessage'])
        self.assertNotIn('Destination, fare', result['eligibilityMessage'])

    def test_http_endpoint(self):
        import json
        import threading
        from urllib.request import Request, urlopen
        import server
        with patch.object(server, 'TRIP', self.trip), server.create_server(port=0) as httpd:
            thread = threading.Thread(target=httpd.serve_forever, daemon=True)
            thread.start()
            try:
                base = f'http://127.0.0.1:{httpd.server_address[1]}'
                options = Request(base + '/erh_options', data=json.dumps(self.input).encode(),
                                  headers={'X-Demo-Participant': 'R-002', 'Content-Type': 'application/json'})
                with urlopen(options, timeout=3) as response:
                    result = json.load(response)
                    self.assertEqual(set(result), {'destinations'})
                    self.assertEqual(result['destinations'][0]['name'], 'Yorkdale Shopping Centre')
                url = base + '/erh_destination'
                request = Request(url, data=json.dumps({**self.input, 'destinationId': 'rutherford'}).encode(),
                                  headers={'X-Demo-Participant': 'R-002', 'Content-Type': 'application/json'})
                with urlopen(request, timeout=3) as response:
                    result = json.load(response)
                    self.assertTrue(result['stationVerified'])
                    self.assertEqual(result['level'], 2)
            finally:
                httpd.shutdown()
                thread.join(timeout=3)
