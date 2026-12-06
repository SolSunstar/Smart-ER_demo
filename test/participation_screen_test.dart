import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_er_demo/screens/ride_screen.dart';
import 'package:smart_er_demo/services/proximity_service.dart';
import 'package:smart_er_demo/widgets/route_map.dart';

Map<String, dynamic> state({required String status, required bool confirmed,
    required bool pending, bool currentProtocol = true}) => {
  if (currentProtocol) 'relayProtocol': 'phase6d-dispatch-v1',
  'participationPending': pending,
  'tripToken': 'DEMO-test', 'revision': 1, 'stage': pending ? 0 : 5,
  'riders': {DemoRideRoster.localRiderToken: {
    'status': status, 'riderConfirmed': confirmed,
    'confirmationRequested': true, 'erAvailable': status == 'driver_cancelled',
    'reports': <String>[],
  }},
};

void main() {
  setUp(() => RouteMap.tilesEnabled = false);
  tearDown(() => RouteMap.tilesEnabled = true);

  testWidgets('unanswered rider sees only prompt until Yes is acknowledged', (tester) async {
    var snapshot = state(status: 'waiting', confirmed: false, pending: true);
    final client = MockClient((request) async {
      if (request.method == 'POST') {
        expect(request.url.path, '/command');
        expect(jsonDecode(request.body)['action'], 'confirm_rider');
        snapshot = state(status: 'driver_cancelled', confirmed: true, pending: false);
      }
      return http.Response(jsonEncode(snapshot), 200);
    });
    await tester.pumpWidget(MaterialApp(home: RideScreen(role: 'Rider', client: client)));
    await tester.pump();
    await tester.pump();
    expect(find.text('Confirm your scheduled pickup'), findsOneWidget);
    expect(find.text('Driver cancelled your ride'), findsNothing);
    expect(find.text('Emergency Ride Home'), findsNothing);
    await tester.ensureVisible(find.text("Yes, I'll be there"));
    await tester.tap(find.text("Yes, I'll be there"));
    await tester.pump();
    await tester.pump();
    expect(find.text('Driver cancelled your ride'), findsOneWidget);
    expect(find.text('Emergency Ride Home'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('unanswered rider No goes to voluntary cancellation', (tester) async {
    var snapshot = state(status: 'waiting', confirmed: false, pending: true);
    final client = MockClient((request) async {
      if (request.method == 'POST') {
        expect(jsonDecode(request.body)['action'], 'cancel_rider');
        snapshot = state(status: 'cancelled', confirmed: false, pending: false);
      }
      return http.Response(jsonEncode(snapshot), 200);
    });
    await tester.pumpWidget(MaterialApp(home: RideScreen(role: 'Rider', client: client)));
    await tester.pump();
    await tester.pump();
    await tester.ensureVisible(find.text('No, cancel pickup'));
    await tester.tap(find.text('No, cancel pickup'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm ride cancellation'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Pickup cancelled'), findsOneWidget);
    expect(find.text('Emergency Ride Home'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final currentProtocol in [false, true]) {
    testWidgets('blocks premature cancellation snapshot (protocol=$currentProtocol)', (tester) async {
      final client = MockClient((_) async => http.Response(jsonEncode(state(
        status: 'driver_cancelled', confirmed: false, pending: false,
        currentProtocol: currentProtocol)), 200));
      await tester.pumpWidget(MaterialApp(home: RideScreen(role: 'Rider', client: client)));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('Relay version mismatch'), findsOneWidget);
      expect(find.text('Driver cancelled your ride'), findsNothing);
      expect(find.text('Emergency Ride Home'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
