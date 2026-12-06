"""Exercise the real local HTTP receiver, without contacting the internet."""
import json
import re
import threading
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from urllib.parse import urlencode
from unittest.mock import Mock, patch

import server
from demo_submissions import SubmissionStore


class LocalReceiverTests(unittest.TestCase):
    def setUp(self):
        self.trip = server.Trip()
        self.patch = patch.object(server, 'TRIP', self.trip)
        self.patch.start()
        self.addCleanup(self.patch.stop)
        self.http = server.create_server(port=0)
        self.thread = threading.Thread(target=self.http.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.http.server_close)
        self.addCleanup(self.thread.join, 3)  # cleanup is LIFO
        self.addCleanup(self.http.shutdown)
        self.url = f'http://127.0.0.1:{self.http.server_port}'
        self.base = {'tripToken': self.trip.token, 'driverToken': 'D-001'}

    def request(self, path, data=None):
        request = Request(self.url + path, data=None if data is None else json.dumps(data).encode(),
                          headers={'Content-Type': 'application/json'})
        try:
            response = urlopen(request, timeout=3)
        except HTTPError as error:
            response = error
        with response:
            body = response.read().decode()
            return response.status, json.loads(body) if response.headers.get_content_type() == 'application/json' else body

    def post(self, data):
        return self.request('/demo/submissions', data)

    def handshake(self, rider='R-001', role='driver'):
        return {**self.base, 'event': 'handshake_confirmed', 'riderToken': rider,
                'reportedBy': role, 'status': 'confirmed'}

    def completion(self, rider='R-001', role='driver'):
        return {**self.base, 'event': 'ride_completed', 'riderToken': rider,
                'reportedBy': role, 'status': 'completed', 'elapsedSeconds': 900, 'simulated': True}

    def cancellation(self):
        return {**self.base, 'event': 'commute_cancelled', 'reportedBy': 'driver',
                'status': 'cancelled', 'affectedRiderTokens': ['R-001', 'R-002'],
                'onboardRiderTokens': [], 'beforeDeparture': False, 'simulated': True}

    def records(self):
        return self.request('/demo/events')[1]['records']

    def test_receiver_health_and_empty_dashboard(self):
        self.assertEqual(self.request('/demo/receiver-health'), (200, {'status': 'ready', 'receiver': 'local-v1'}))
        status, page = self.request('/demo/dashboard')
        self.assertEqual(status, 200)
        self.assertIn('No submissions yet', page)
        self.assertIn('content="3"', page)
        self.assertEqual(self.records(), [])

    def test_normal_commute_receives_eight_distinct_posts(self):
        for rider in ('R-001', 'R-002'):
            for role in ('driver', 'rider'):
                for payload in (self.handshake(rider, role), self.completion(rider, role)):
                    self.assertEqual(self.post(payload)[0], 201)
        self.assertEqual(len(self.records()), 8)
        page = self.request('/demo/dashboard')[1]
        self.assertIn('Total<strong>8</strong>', page)
        self.assertIn('Handshakes<strong>4</strong>', page)
        self.assertIn('Completions<strong>4</strong>', page)
        self.assertIn(self.trip.token, page)
        # A new commute does not erase the records that were just demonstrated.
        self.trip.reset()
        self.assertEqual(len(self.records()), 8)

    def test_cancellation_and_duplicate(self):
        payload = self.cancellation()
        self.assertEqual(self.post(payload), (201, {'status': 'received', 'id': 1}))
        self.assertEqual(self.post(payload), (200, {'status': 'duplicate', 'id': 1}))
        self.assertEqual(self.records()[0]['payload'], payload)
        self.assertIn('Cancellations<strong>1</strong>', self.request('/demo/dashboard')[1])

    def test_conflicting_duplicate_is_rejected(self):
        self.assertEqual(self.post(self.completion())[0], 201)
        self.assertEqual(self.post({**self.completion(), 'elapsedSeconds': 901})[0], 409)
        self.assertEqual(self.records()[0]['payload']['elapsedSeconds'], 900)

    def test_private_and_unexpected_fields_rejected(self):
        for field in ('homeToken', 'address', 'latitude', 'reason', 'name'):
            self.assertEqual(self.post({**self.handshake(), field: 'private'})[0], 400)
        self.assertEqual(self.records(), [])

    def test_invalid_payloads(self):
        for payload in ([], {**self.handshake(), 'tripToken': '<script>'},
                        {**self.handshake(), 'riderToken': 'R-999'},
                        {**self.handshake(), 'event': 'unknown'},
                        {**self.completion(), 'elapsedSeconds': True},
                        {**self.cancellation(), 'onboardRiderTokens': ['R-999']},
                        {**self.cancellation(), 'affectedRiderTokens': ['R-001', 'R-001']}):
            self.assertEqual(self.post(payload)[0], 400)
        self.assertEqual(self.records(), [])

    def test_receiver_capacity_is_bounded(self):
        store = SubmissionStore(limit=1)
        self.assertEqual(store.add(self.handshake())[0], 201)
        self.assertEqual(store.add(self.handshake())[0], 200)
        self.assertEqual(store.add(self.handshake(role='rider'))[0], 503)

    def test_new_receiver_has_no_old_records(self):
        self.assertEqual(self.post(self.handshake())[0], 201)
        with server.create_server(port=0) as other:
            self.assertEqual(other.submissions.snapshot(), [])

    def test_concurrent_identical_reports_are_deduplicated(self):
        from concurrent.futures import ThreadPoolExecutor
        with ThreadPoolExecutor(max_workers=4) as pool:
            results = list(pool.map(lambda _: self.post(self.handshake())[0], range(4)))
        self.assertEqual(sorted(results), [200, 200, 200, 201])
        self.assertEqual(len(self.records()), 1)


    def reset_log(self, token=None):
        if token is None:
            page = self.request('/demo/dashboard')[1]
            token = re.search(r'name="token" value="([^"]+)"', page).group(1)
        request = Request(self.url + '/demo/reset-submissions',
                          data=urlencode({'token': token}).encode('ascii'),
                          headers={'Content-Type': 'application/x-www-form-urlencoded'})
        try:
            response = urlopen(request, timeout=3)
        except HTTPError as error:
            response = error
        with response:
            return response.status, response.read().decode()

    def test_dashboard_reset_clears_all_counts_and_keeps_trip(self):
        for payload in (self.handshake(), self.completion(), self.cancellation()):
            self.assertEqual(self.post(payload)[0], 201)
        self.trip.riders['R-001']['riderConfirmed'] = True
        self.trip.erh_bookings['R-001'] = {'test': 'existing booking'}
        token = self.trip.token
        page = self.request('/demo/dashboard')[1]
        self.assertIn('Reset submissions', page)
        self.assertIn('return confirm(', page)
        status, page = self.reset_log()
        self.assertEqual(status, 200)  # follows redirect to dashboard GET
        self.assertIn('No submissions yet', page)
        for label in ('Total', 'Handshakes', 'Completions', 'Cancellations'):
            self.assertIn(f'{label}<strong>0</strong>', page)
        self.assertEqual(self.records(), [])
        self.assertEqual(self.trip.token, token)
        self.assertTrue(self.trip.riders['R-001']['riderConfirmed'])
        self.assertEqual(self.trip.erh_bookings['R-001'], {'test': 'existing booking'})
        self.assertEqual(self.request('/health')[0], 200)

    def test_reset_suppresses_old_retries_and_accepts_next_commute(self):
        payload = self.handshake()
        self.assertEqual(self.post(payload)[0], 201)
        self.assertEqual(self.reset_log()[0], 200)
        self.assertEqual(self.post(payload)[1]['status'], 'duplicate')
        self.assertEqual(self.records(), [])
        self.trip.reset()
        self.base['tripToken'] = self.trip.token
        self.assertEqual(self.post(self.handshake()), (201, {'status': 'received', 'id': 1}))
        self.assertEqual(len(self.records()), 1)
        self.assertEqual(self.request('/demo/dashboard')[0], 200)
        self.assertEqual(len(self.records()), 1)  # refreshing never clears

    def test_reset_rejects_get_bad_token_and_bad_content_type(self):
        self.post(self.handshake())
        self.assertEqual(self.request('/demo/reset-submissions')[0], 404)
        self.assertEqual(self.reset_log('wrong')[0], 403)
        self.assertEqual(self.request('/demo/reset-submissions', {})[0], 400)
        self.assertEqual(len(self.records()), 1)

    def test_reset_rejects_non_loopback_client(self):
        handler = object.__new__(server.Handler)
        handler.client_address = ('192.168.137.2', 12345)
        handler.reply = Mock()
        handler.reset_demo_submissions()
        handler.reply.assert_called_once_with(403, {'error': 'Reset is available on the laptop only'})

    def test_reset_releases_capacity_and_bounds_retired_history(self):
        store = SubmissionStore(limit=1)
        self.assertEqual(store.add(self.handshake())[0], 201)
        self.assertEqual(store.clear(), 1)
        self.assertEqual(store.add(self.handshake(role='rider'))[0], 201)
        self.assertEqual(store.clear(), 1)
        self.assertEqual(len(store.retired), 1)
        self.assertEqual(store.snapshot(), [])
