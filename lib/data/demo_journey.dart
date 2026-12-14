import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

/// Approximate demo waypoints; not GPS or a routing/navigation service.
/// Fixed demonstration itinerary and geometry. Indices are shared with the
/// Python relay; changing stop order also requires updating the relay and tests.
class DemoJourney {
  static const arboretumPickupName = 'Arboretum pickup';
  static const names = [
    'IKEA Vaughan',
    arboretumPickupName,
    'Vanier Lot pickup zone',
    'Yorkdale Shopping Centre',
    'North York Civic Centre',
  ];
  static const stops = <LatLng>[
    LatLng(43.788132, -79.529264),
    // 75 Arboretum Lane (Calumet College map pin; approximate).
    LatLng(43.77283, -79.50963),
    LatLng(43.77595, -79.50135),
    LatLng(43.72560, -79.45270),
    LatLng(43.76732, -79.41464),
  ];
  // Illustrative road-like geometry. Replace with a routing API in production.
  static final legs = <List<LatLng>>[
    // IKEA Vaughan (200 Interchange Way) to York University; illustrative path.
    [stops[0], const LatLng(43.78872, -79.52750),
      const LatLng(43.78920, -79.52400), const LatLng(43.77780, -79.51890),
      const LatLng(43.77470, -79.51710), const LatLng(43.77610, -79.51000),
      stops[1]],
    [stops[1], const LatLng(43.77410, -79.50760), const LatLng(43.77530, -79.50660), const LatLng(43.77610, -79.50490), const LatLng(43.77595, -79.50265), stops[2]],
    [stops[2], const LatLng(43.77585, -79.49780), const LatLng(43.77665, -79.49200), const LatLng(43.76700, -79.48970), const LatLng(43.74800, -79.48370), const LatLng(43.72620, -79.47740), const LatLng(43.72550, -79.46700), const LatLng(43.72510, -79.45630), stops[3]],
    [stops[3], const LatLng(43.72600, -79.44740), const LatLng(43.72950, -79.44350), const LatLng(43.73820, -79.44360), const LatLng(43.74810, -79.43600), const LatLng(43.75310, -79.41910), const LatLng(43.75880, -79.41640), stops[4]],
  ];
  static int pickup(String token) => token == 'R-002' ? 2 : 1;
  static int dropoff(String token) => token == 'R-002' ? 3 : 4;
  static List<LatLng> route(int start, int end) => [
    for (var i = start; i < end; i++) ...legs[i],
  ];
  // Join the pre-defined leg geometry when intermediate stops are skipped.
  static List<LatLng> legBetween(int start, int end) {
    if (end == start + 1) return legs[start];
    if (start == 0 && end == 2) {
      return [stops[0], const LatLng(43.78872, -79.52750),
        const LatLng(43.78920, -79.52400), const LatLng(43.77780, -79.51890),
        const LatLng(43.77470, -79.51710), const LatLng(43.77610, -79.51000),
        const LatLng(43.77610, -79.50490), const LatLng(43.77595, -79.50265), stops[2]];
    }
    // Approximate direct detours; never a live navigation route.
    if (end == 4 && start <= 2) {
      return [stops[start], const LatLng(43.77665, -79.49200),
        const LatLng(43.77320, -79.46950), const LatLng(43.76940, -79.44010),
        const LatLng(43.76732, -79.42400), stops[end]];
    }
    if (end == 3 && start <= 1) {
      return [stops[start], const LatLng(43.76700, -79.48970), ...legs[2].skip(3)];
    }
    return [stops[start], stops[end]];
  }
  static List<LatLng> routeForStops(List<int> sequence) => [
    for (var i = 1; i < sequence.length; i++) ...legBetween(sequence[i - 1], sequence[i]),
    if (sequence.length == 1) sequence.first == 0 ? stops[0] : stops[sequence.first],
  ];
  static LatLng vehicle(int stage, int remaining, int duration, {int? legStart}) {
    if (stage == 0) return stops.first;
    if (stage >= 5) return stops[legStart ?? 4];
    final points = legBetween(legStart ?? stage - 1, stage);
    final progress = duration <= 0 ? 1.0 : (1 - remaining / duration).clamp(0.0, 1.0).toDouble();
    final lengths = <double>[
      for (var i = 1; i < points.length; i++) _segmentLength(points[i - 1], points[i]),
    ];
    var distance = lengths.fold<double>(0, (a, b) => a + b) * progress;
    for (var i = 0; i < lengths.length; i++) {
      if (distance <= lengths[i] && lengths[i] > 0) {
        final fraction = distance / lengths[i];
        return LatLng(points[i].latitude + (points[i + 1].latitude - points[i].latitude) * fraction,
            points[i].longitude + (points[i + 1].longitude - points[i].longitude) * fraction);
      }
      distance -= lengths[i];
    }
    return points.last;
  }
  static double _segmentLength(LatLng a, LatLng b) {
    final dy = b.latitude - a.latitude;
    final dx = (b.longitude - a.longitude) * math.cos(a.latitude * math.pi / 180);
    return math.sqrt(dx * dx + dy * dy);
  }
  /// Departure and five-minute approach headings are deliberately distinct.
  static String pickupApproachHeading(int seconds) => seconds < 300
      ? 'Your Carpool is almost at the Pick Up' : 'Your driver is on their way';

  static String eta(int seconds) {
    if (seconds <= 0) return 'Now';
    if (seconds < 60) return '$seconds sec';
    return '${(seconds / 60).ceil()} min';
  }
}
