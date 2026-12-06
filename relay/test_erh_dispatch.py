import unittest
from unittest.mock import patch
from server import Trip
import erh_dispatch


class DispatchTests(unittest.TestCase):
    def setUp(self):
        self.now = 1000
        self.trip = Trip(clock=lambda: self.now)
        self.token = self.trip.token
        for rider in ('R-001', 'R-002'):
            self.assertEqual(self.trip.command(rider, {'action': 'confirm_rider',
                'tripToken': self.token, 'revision': self.trip.revision})[0], 200)
        self.assertEqual(self.trip.command('D-001', {'action': 'cancel_commute',
            'tripToken': self.token, 'revision': self.trip.revision,
            'cancellationReason': 'family_emergency'})[0], 200)
        self.data = {'tripToken': self.token, 'reason': 'carpool_partner_unavailable',
                     'connection': 'none', 'destinationId': 'scheduled'}

    def call(self, path='/erh_book', rider='R-001', **changes):
        return self.trip.dispatch(path, rider, {**self.data, **changes})

    def test_fare_is_server_owned(self):
        status, result = self.call('/erh_destination', fareCents=1, level=3)
        self.assertEqual(status, 200)
        self.assertEqual(result['fareQuote']['fareCents'], 2850)
        self.assertEqual(self.call(fareCents=1)[1]['fareCents'], 2850)

    def test_cap_downgrades_before_display_and_blocks_booking(self):
        with patch.object(erh_dispatch, 'CAP_CENTS', 1000):
            status, result = self.call('/erh_destination')
            self.assertEqual(status, 200)
            self.assertEqual(result['level'], 2)
            self.assertFalse(result['fareQuote']['withinCap'])
            self.assertEqual(self.call()[0], 403)

    def test_review_and_ineligible_cannot_book(self):
        for reason in ('other', 'known_absence', 'missed_transit_only'):
            self.assertEqual(self.call(reason=reason, other='Demo', level=1)[0], 403)
        self.assertEqual(self.call(destinationId='home')[0], 403)
        self.assertEqual(self.call(destinationId='downsview_park')[0], 403)

    def test_duplicate_returns_original_booking(self):
        first = self.call()[1]
        second = self.call(destinationId='home')[1]
        self.assertEqual(first['bookingId'], second['bookingId'])
        self.assertEqual(first['destination'], second['destination'])
        self.assertEqual(len(self.trip.erh_bookings), 1)

    def test_independent_bookings_and_tracking(self):
        self.assertEqual(self.call('/erh_tracking', rider='R-002')[0], 409)
        first = self.call()[1]
        self.assertEqual(self.call('/erh_tracking', rider='R-002')[0], 409)
        second = self.call(rider='R-002')[1]
        self.assertNotEqual(first['bookingId'], second['bookingId'])
        self.assertNotEqual(first['fareCents'], second['fareCents'])
        self.assertEqual(self.call('/erh_tracking', rider='R-002')[1]['bookingId'], second['bookingId'])

    def test_tracking_progress_after_driver_reset(self):
        booking = self.call()[1]
        self.trip.completion_ack('D-001', {'tripToken': self.token})
        self.assertNotEqual(self.trip.token, self.token)
        for elapsed, state in [(0, 'requested'), (5, 'assigned'), (15, 'arrived'), (25, 'in_transit'), (45, 'completed')]:
            self.now = 1000 + elapsed
            status, result = self.call('/erh_tracking')
            self.assertEqual(status, 200)
            self.assertEqual(result['state'], state)
            self.assertEqual(result['bookingId'], booking['bookingId'])
        self.assertEqual(self.call('/erh_tracking', tripToken=self.trip.token)[0], 409)
        self.trip.dispatch('/command', 'R-001', {'action': 'release_recovery', 'tripToken': self.token})
        self.assertEqual(self.call('/erh_tracking')[0], 409)

    def test_wrong_trip_and_driver_denied(self):
        self.assertEqual(self.call(tripToken='wrong')[0], 409)
        self.assertEqual(self.call(rider='D-001')[0], 403)
        self.assertEqual(self.call('/erh_tracking', rider='D-001')[0], 403)

    def test_home_token_rechecked_at_booking(self):
        with patch('erh_home_tokens.verify', return_value='HOME-001'):
            self.assertEqual(self.call('/erh_destination', destinationId='home', homeToken='demo')[1]['level'], 1)
        with patch('erh_home_tokens.verify', return_value=None):
            self.assertEqual(self.call(destinationId='home', homeToken='demo')[0], 403)

    def test_pending_participation_cannot_book(self):
        self.trip.pending_cancellation.add('R-001')
        self.assertEqual(self.call()[0], 409)
