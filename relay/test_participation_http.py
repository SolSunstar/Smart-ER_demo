"""Exercise the same live HTTP request path used by the three phones."""
import json
import threading
import unittest
from unittest.mock import patch
from urllib.request import Request, urlopen
from urllib.error import HTTPError
import server


class ParticipationHttpTests(unittest.TestCase):
    def setUp(self):
        self.now = 1000
        self.trip = server.Trip(clock=lambda: self.now)
        self.patch = patch.object(server, 'TRIP', self.trip)
        self.patch.start()
        self.addCleanup(self.patch.stop)
        self.http = server.create_server(port=0)
        self.thread = threading.Thread(target=self.http.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.http.server_close)
        self.addCleanup(self.thread.join, 3)
        self.addCleanup(self.http.shutdown)
        self.url = 'http://127.0.0.1:%s' % self.http.server_address[1]

    def request(self, path, who='D-001', data=None):
        body = None if data is None else json.dumps(data).encode()
        req = Request(self.url + path, data=body,
                      headers={'X-Demo-Participant': who, 'Content-Type': 'application/json'})
        try:
            with urlopen(req, timeout=3) as response:
                return response.status, json.load(response)
        except HTTPError as response:
            return response.code, json.load(response)

    def command(self, who, action, **kwargs):
        _, state = self.request('/state', who)
        return self.request('/command', who, {'action': action,
            'tripToken': state['tripToken'], 'revision': state['revision'], **kwargs})

    def assert_pending(self, who):
        _, state = self.request('/state', who)
        self.assertEqual(state['relayProtocol'], server.RELAY_PROTOCOL)
        self.assertTrue(state['participationPending'])
        self.assertEqual(state['stage'], 0)
        self.assertEqual(state['riders'][who]['status'], 'waiting')
        self.assertFalse(state['riders'][who]['erAvailable'])
        _, notices = self.request('/notifications', who)
        self.assertEqual(notices['relayProtocol'], server.RELAY_PROTOCOL)
        self.assertEqual([a['kind'] for a in notices['alerts']], ['confirmation_requested'])
        status, _ = self.request('/erh_assess', who, {'tripToken': state['tripToken'],
            'reason': 'carpool_partner_unavailable', 'connection': 'none'})
        self.assertEqual(status, 409)

    def test_cancel_and_independent_responses_over_http(self):
        self.assertEqual(self.request('/health')[1]['relayProtocol'], server.RELAY_PROTOCOL)
        self.assertEqual(self.command('D-001', 'begin')[0], 200)
        self.assertEqual(self.command('D-001', 'cancel_commute', cancellationReason='family_emergency')[0], 200)
        self.assert_pending('R-001')
        self.assert_pending('R-002')
        _, jordan = self.command('R-001', 'confirm_rider')
        self.assertFalse(jordan['participationPending'])
        self.assertEqual(jordan['riders']['R-001']['status'], 'driver_cancelled')
        self.assertTrue(jordan['riders']['R-001']['erAvailable'])
        self.assert_pending('R-002')
        _, taylor = self.command('R-002', 'cancel_rider')
        self.assertFalse(taylor['participationPending'])
        self.assertEqual(taylor['riders']['R-002']['status'], 'cancelled')
        self.assertFalse(taylor['riders']['R-002']['erAvailable'])

    def test_unanswered_request_survives_reset_over_http(self):
        self.assertEqual(self.command('D-001', 'cancel_commute', cancellationReason='family_emergency')[0], 200)
        old = self.trip.token
        self.now += server.RESET_FALLBACK
        with self.trip.lock:
            self.trip.maybe_auto_reset()
        self.assertNotEqual(self.trip.token, old)
        self.assert_pending('R-001')
        _, state = self.command('R-001', 'confirm_rider')
        self.assertTrue(state['recoveryArchived'])
        self.assertEqual(state['tripToken'], old)
        self.assertFalse(state['participationPending'])
        self.assertTrue(state['riders']['R-001']['erAvailable'])
