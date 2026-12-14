import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import 'demo_journey.dart';
import 'ride_completion.dart';

/// Configurable, offline demonstration assumptions. Not live traffic or fares.
class CommuteImpactParameters {
  final double litresPer100Km;
  final double co2KgPerLitre;
  final double gasolineCadPerLitre;
  final Map<String, double> soloDriveKm;
  final Map<String, int> transitMinutes;

  const CommuteImpactParameters({
    // NJC CFS Annual Report 2026, provincial small crossover/SUV average.
    this.litresPer100Km = 8.3,
    // Natural Resources Canada, Personal vehicles (tailpipe CO2 only).
    this.co2KgPerLitre = 2.3,
    // Statistics Canada table 18-10-0001-01, Toronto, October 2026.
    this.gasolineCadPerLitre = 1.79,
    // Rome2Rio campus-level comparison routes, not exact-address routing.
    this.soloDriveKm = const {'R-001': 10.1, 'R-002': 9.8},
    this.transitMinutes = const {'R-001': 40, 'R-002': 26},
  });
}

/// Passenger-level allocation: the difference between an assumed solo drive
/// and this passenger's equal share of fuel on each completed route segment.
/// This is not whole-trip avoided emissions, an actual fare, or a GPS log.
class CommuteImpact {
  final double routeKm;
  final double allocatedFuelLitres;
  final double soloFuelLitres;
  final double fuelSavingsCad;
  final double co2SavingsKg;
  final int transitSeconds;
  final int rideSeconds;

  const CommuteImpact._({required this.routeKm,
    required this.allocatedFuelLitres, required this.soloFuelLitres,
    required this.fuelSavingsCad, required this.co2SavingsKg,
    required this.transitSeconds, required this.rideSeconds});

  int get timeSavedSeconds => transitSeconds - rideSeconds;

  static double _distanceKm(List<LatLng> points) {
    const earthKm = 6371.0;
    const radians = math.pi / 180;
    var distance = 0.0;
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1];
      final b = points[i];
      final dLat = (b.latitude - a.latitude) * radians;
      final dLon = (b.longitude - a.longitude) * radians;
      final sinLat = math.sin(dLat / 2);
      final sinLon = math.sin(dLon / 2);
      final h = sinLat * sinLat + math.cos(a.latitude * radians) *
          math.cos(b.latitude * radians) * sinLon * sinLon;
      distance += 2 * earthKm * math.asin(math.sqrt(h.clamp(0.0, 1.0)));
    }
    return distance;
  }

  /// Calculate only from a completed ride in the same relay snapshot.
  /// routeStops contains visited stops plus upcoming stops; slice only the
  /// passenger's completed pickup-to-drop-off portion. Skipped stops are
  /// absent. This uses the displayed route geometry, not physical mileage
  /// (e.g. a mid-leg cancellation may omit partially travelled distance).
  static CommuteImpact? fromCompletion(RideCompletion completion,
      Map<String, dynamic> state, {
      CommuteImpactParameters parameters = const CommuteImpactParameters(),
  }) {
    final token = completion.riderToken;
    final soloKm = parameters.soloDriveKm[token];
    final transitMin = parameters.transitMinutes[token];
    if (!const ['R-001', 'R-002'].contains(token) || soloKm == null ||
        transitMin == null || soloKm <= 0 || !soloKm.isFinite || transitMin <= 0 ||
        !parameters.litresPer100Km.isFinite || parameters.litresPer100Km <= 0 ||
        !parameters.co2KgPerLitre.isFinite || parameters.co2KgPerLitre < 0 ||
        !parameters.gasolineCadPerLitre.isFinite || parameters.gasolineCadPerLitre < 0 ||
        state['tripToken'] != completion.tripToken || completion.elapsedSeconds < 0) {
      return null;
    }
    final riders = state['riders'];
    final rawStops = state['routeStops'];
    if (riders is! Map || rawStops is! List) return null;
    final record = riders[token];
    if (record is! Map || record['status'] != 'completed' ||
        record['pickedAt'] is! int || record['droppedAt'] != completion.droppedAt ||
        completion.droppedAt - (record['pickedAt'] as int) != completion.elapsedSeconds) {
      return null;
    }
    final stops = <int>[];
    for (final stop in rawStops) {
      if (stop is! int || stop < 0 || stop >= DemoJourney.stops.length ||
          (stops.isNotEmpty && stop <= stops.last)) {
        return null;
      }
      stops.add(stop);
    }
    final pickupIndex = stops.indexOf(DemoJourney.pickup(token));
    final dropoffIndex = stops.indexOf(DemoJourney.dropoff(token));
    if (pickupIndex < 0 || dropoffIndex <= pickupIndex) return null;

    var totalKm = 0.0;
    var allocatedKm = 0.0;
    for (var i = pickupIndex; i < dropoffIndex; i++) {
      final start = stops[i];
      final end = stops[i + 1];
      final km = _distanceKm(DemoJourney.legBetween(start, end));
      // Always include the driver and the passenger whose ride is completed.
      var occupants = 2;
      for (final other in const ['R-001', 'R-002']) {
        if (other == token) continue;
        final otherRecord = riders[other];
        // A real BLE pickup is evidenced by pickedAt. A later completion or
        // driver cancellation does not erase historical occupancy.
        if (otherRecord is Map && otherRecord['pickedAt'] is int &&
            (otherRecord['pickedAt'] as int) <= completion.droppedAt &&
            start >= DemoJourney.pickup(other) && end <= DemoJourney.dropoff(other)) {
          occupants++;
        }
      }
      totalKm += km;
      allocatedKm += km / occupants;
    }
    // Convert the allocated route distance into litres, then compare with
    // the assumed solo journey. Convert savings to CAD and tailpipe CO2.
    final litresPerKm = parameters.litresPer100Km / 100;
    final allocatedFuel = allocatedKm * litresPerKm;
    final soloFuel = soloKm * litresPerKm;
    final savedFuel = soloFuel - allocatedFuel;
    return CommuteImpact._(routeKm: totalKm,
      allocatedFuelLitres: allocatedFuel, soloFuelLitres: soloFuel,
      fuelSavingsCad: savedFuel * parameters.gasolineCadPerLitre,
      co2SavingsKg: savedFuel * parameters.co2KgPerLitre,
      transitSeconds: transitMin * 60, rideSeconds: completion.elapsedSeconds);
  }
}

/// Combined passenger allocations for completed rides in one relay snapshot.
/// Not the net change in vehicle emissions or the driver's own fuel savings.
class CommuteImpactTotal {
  final int completedRiders;
  final double co2SavingsKg;
  final double fuelSavingsCad;
  final int timeSavedSeconds;

  const CommuteImpactTotal._({required this.completedRiders,
    required this.co2SavingsKg, required this.fuelSavingsCad,
    required this.timeSavedSeconds});

  static CommuteImpactTotal? fromState(Map<String, dynamic> state, {
    CommuteImpactParameters parameters = const CommuteImpactParameters(),
  }) {
    final records = RideCompletion.fromState(state,
      riderTokens: const ['R-001', 'R-002']);
    if (records.isEmpty) return null;
    // Refuse an incomplete total if a completed passenger has invalid data.
    final riders = state['riders'] as Map;
    final completedCount = const ['R-001', 'R-002'].where((token) {
      final rider = riders[token];
      return rider is Map && rider['status'] == 'completed';
    }).length;
    if (completedCount != records.length) return null;
    // Sum unrounded passenger estimates, not the vehicle’s net savings.
    // Negative time savings are retained when the carpool takes longer.
    var co2 = 0.0;
    var fuel = 0.0;
    var seconds = 0;
    for (final record in records) {
      final impact = CommuteImpact.fromCompletion(record, state,
        parameters: parameters);
      if (impact == null) return null;
      co2 += impact.co2SavingsKg;
      fuel += impact.fuelSavingsCad;
      seconds += impact.timeSavedSeconds;
    }
    return CommuteImpactTotal._(completedRiders: records.length,
      co2SavingsKg: co2, fuelSavingsCad: fuel, timeSavedSeconds: seconds);
  }
}
