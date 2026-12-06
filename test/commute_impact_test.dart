import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_er_demo/data/commute_impact.dart';
import 'package:smart_er_demo/data/ride_completion.dart';
import 'package:smart_er_demo/widgets/commute_impact_summary.dart';

Map<String, dynamic> snapshot({
  List<int> stops = const [0, 1, 2, 3, 4],
  String firstStatus = 'completed',
  int? firstPicked = 720,
  int? firstDropped = 2520,
  String secondStatus = 'completed',
  int? secondPicked = 900,
  int? secondDropped = 1800,
}) => {
  'tripToken': 'DEMO-impact',
  'routeStops': stops,
  'riders': {
    'R-001': {'status': firstStatus, 'pickedAt': firstPicked, 'droppedAt': firstDropped},
    'R-002': {'status': secondStatus, 'pickedAt': secondPicked, 'droppedAt': secondDropped},
  },
};

CommuteImpact? impactFor(Map<String, dynamic> state, String token, {
  CommuteImpactParameters parameters = const CommuteImpactParameters(),
}) {
  final records = RideCompletion.fromState(state, riderTokens: [token]);
  if (records.isEmpty) return null;
  return CommuteImpact.fromCompletion(records.single, state, parameters: parameters);
}

void main() {
  test('Jordan shares three segments with changing occupancy', () {
    final impact = impactFor(snapshot(), 'R-001')!;
    expect(impact.routeKm, closeTo(15.5551, 0.001));
    expect(impact.allocatedFuelLitres, closeTo(6.363177 * .083, 0.0001));
    expect(impact.co2SavingsKg, closeTo(.71336, .0001));
    expect(impact.fuelSavingsCad, closeTo(.55518, .0001));
    expect(impact.timeSavedSeconds, 600);
  });

  test('Taylor shares the middle leg while Jordan is still onboard', () {
    final impact = impactFor(snapshot(firstStatus: 'onboard', firstDropped: null), 'R-002')!;
    expect(impact.routeKm, closeTo(8.48628, .001));
    expect(impact.co2SavingsKg, closeTo(1.33081, .0001));
    expect(impact.fuelSavingsCad, closeTo(1.03572, .0001));
    expect(impact.timeSavedSeconds, 660);
    final later = impactFor(snapshot(), 'R-002')!;
    expect(later.allocatedFuelLitres, impact.allocatedFuelLitres);
  });

  test('Jordan takes the direct route when Taylor cancels', () {
    final impact = impactFor(snapshot(stops: [0, 1, 4], firstDropped: 1800,
      secondStatus: 'cancelled', secondPicked: null, secondDropped: null), 'R-001')!;
    expect(impact.routeKm, closeTo(7.78779, .001));
    expect(impact.allocatedFuelLitres, closeTo(impact.routeKm * .083 / 2, .0001));
    expect(impact.timeSavedSeconds, 1320);
  });

  test('A missed pickup does not count as an occupant', () {
    final impact = impactFor(snapshot(firstStatus: 'missed', firstPicked: null,
      firstDropped: null), 'R-002')!;
    expect(impact.co2SavingsKg, closeTo(1.06080, .0001));
    expect(impact.fuelSavingsCad, closeTo(.82558, .0001));
    expect(impactFor(snapshot(firstStatus: 'missed', firstPicked: null,
      firstDropped: null), 'R-001'), isNull);
  });

  test('Cancellation after Taylor dropoff preserves historical occupancy', () {
    final impact = impactFor(snapshot(stops: [0, 1, 2, 3], firstStatus: 'driver_cancelled',
      firstDropped: null), 'R-002')!;
    expect(impact.co2SavingsKg, closeTo(1.33081, .0001));
  });

  test('Parameters configurable and negative differences retained', () {
    final impact = impactFor(snapshot(firstDropped: 3420), 'R-001',
      parameters: const CommuteImpactParameters(soloDriveKm: {'R-001': 1},
        gasolineCadPerLitre: 2))!;
    expect(impact.timeSavedSeconds, -300);
    expect(impact.co2SavingsKg, lessThan(0));
    expect(impact.fuelSavingsCad, lessThan(0));
    expect(impact.fuelSavingsCad,
      closeTo((impact.soloFuelLitres - impact.allocatedFuelLitres) * 2, .0001));
  });

  test('Incomplete, stale and invalid route data never invent savings', () {
    final state = snapshot();
    final completion = RideCompletion.fromState(state, riderTokens: ['R-001']).single;
    expect(CommuteImpact.fromCompletion(completion, {...state, 'tripToken': 'DEMO-new'}), isNull);
    expect(CommuteImpact.fromCompletion(completion, {...state, 'routeStops': [0, 1, 3]}), isNull);
    expect(CommuteImpact.fromCompletion(completion, {...state, 'routeStops': [0, 1, 2, 2, 4]}), isNull);
    expect(impactFor(snapshot(firstStatus: 'cancelled', firstPicked: null,
      firstDropped: null), 'R-001'), isNull);
  });

  testWidgets('Impact summary labels both baselines and slower trips honestly', (tester) async {
    final impact = impactFor(snapshot(firstDropped: 3420), 'R-001',
      parameters: const CommuteImpactParameters(soloDriveKm: {'R-001': 1}))!;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: CommuteImpactSummary(impact: impact))));
    expect(find.text('CO₂ vs. solo drive'), findsOneWidget);
    expect(find.text('Fuel cost vs. solo drive'), findsOneWidget);
    expect(find.text('Time vs. transit'), findsOneWidget);
    expect(find.text('5 min longer'), findsOneWidget);
    expect(find.textContaining('extra'), findsNWidgets(2));
    expect(find.textContaining('year'), findsNothing);
  });

  test('Driver total adds both completed passenger estimates before rounding', () {
    final state = snapshot();
    final total = CommuteImpactTotal.fromState(state)!;
    final first = impactFor(state, 'R-001')!;
    final second = impactFor(state, 'R-002')!;
    expect(total.completedRiders, 2);
    expect(total.co2SavingsKg, closeTo(first.co2SavingsKg + second.co2SavingsKg, .000001));
    expect(total.fuelSavingsCad, closeTo(first.fuelSavingsCad + second.fuelSavingsCad, .000001));
    expect(total.co2SavingsKg.toStringAsFixed(2), '2.04');
    expect(total.fuelSavingsCad.toStringAsFixed(2), '1.59');
    expect(total.timeSavedSeconds, 1260);
  });

  test('Driver total includes only completed riders when another cancels or misses pickup', () {
    for (final status in ['cancelled', 'missed']) {
      final state = snapshot(stops: [0, 1, 4], firstDropped: 1800,
        secondStatus: status, secondPicked: null, secondDropped: null);
      final total = CommuteImpactTotal.fromState(state)!;
      final first = impactFor(state, 'R-001')!;
      expect(total.completedRiders, 1);
      expect(total.co2SavingsKg, first.co2SavingsKg);
      expect(total.fuelSavingsCad, first.fuelSavingsCad);
      expect(total.timeSavedSeconds, 1320);
    }
  });

  test('Driver cancellation after Taylor dropoff preserves completed impact', () {
    final state = snapshot(stops: [0, 1, 2, 3],
      firstStatus: 'driver_cancelled', firstDropped: null);
    final total = CommuteImpactTotal.fromState(state)!;
    expect(total.completedRiders, 1);
    expect(total.co2SavingsKg, closeTo(1.33081, .0001));
    expect(total.timeSavedSeconds, 660);
  });

  test('No completed rides or invalid completed records produce no total', () {
    expect(CommuteImpactTotal.fromState(snapshot(firstStatus: 'cancelled',
      firstPicked: null, firstDropped: null, secondStatus: 'cancelled',
      secondPicked: null, secondDropped: null)), isNull);
    expect(CommuteImpactTotal.fromState(snapshot(firstDropped: null)), isNull);
    expect(CommuteImpactTotal.fromState(snapshot(stops: [0, 1, 2, 3])), isNull);
  });

  testWidgets('Driver total shows passenger count and combined signed estimates', (tester) async {
    final total = CommuteImpactTotal.fromState(snapshot())!;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: CommuteImpactTotalSummary(total: total))));
    expect(find.text('Total commute impact'), findsOneWidget);
    expect(find.text('2 passengers transported'), findsOneWidget);
    expect(find.text('2.04 kg saved'), findsOneWidget);
    expect(find.text('\$1.59 saved'), findsOneWidget);
    expect(find.text('21 min saved'), findsOneWidget);
    expect(find.text('Passenger time vs. transit'), findsOneWidget);
    final slower = CommuteImpactTotal.fromState(snapshot(firstDropped: 4200))!;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: CommuteImpactTotalSummary(total: slower))));
    expect(find.text('7 min longer'), findsOneWidget);
  });

}
