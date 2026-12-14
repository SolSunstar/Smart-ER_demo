import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_er_demo/screens/emergency_ride_screen.dart';

Future<void> openAssessment(WidgetTester tester, http.Client client, {
  Size size = const Size(900, 1400),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(client.close);
  await tester.pumpWidget(MaterialApp(home: EmergencyRideEligibilityScreen(
    relayUrl: 'http://127.0.0.1:8765', participant: 'R-001',
    tripToken: 'DEMO-test', client: client)));
  await tester.pumpAndSettle();
}

Future<void> selectReason(WidgetTester tester, String id) async {
  await tester.tap(find.text('Choose a Reason'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text(erhReasons[id]!));
  await tester.tap(find.text(erhReasons[id]!));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.widgetWithText(ChoiceChip, 'No'));
  await tester.tap(find.widgetWithText(ChoiceChip, 'No'));
  await tester.pumpAndSettle();
}

void main() {
  const cases = <int, String>{
    1: 'Level 1 — Preliminary authorization',
    2: 'Level 2 — Manual review required',
    3: 'Level 3 — Ineligible',
  };
  const station = <String, dynamic>{'id': 'downsview_park', 'kind': 'station',
    'name': 'Downsview Park GO', 'detail': '80 Carl Hall Rd, North York, ON'};
  const home = <String, dynamic>{'id': 'home', 'kind': 'home',
    'name': 'Home', 'detail': 'Use your registered Home Token'};

  const scheduled = <String, dynamic>{'id': 'scheduled', 'kind': 'scheduled',
    'name': 'North York Civic Centre', 'detail': 'Original scheduled destination'};
  http.Response options() => http.Response(jsonEncode({'destinations': [scheduled, station, home]}), 200);
  http.Response finalResult(int level, {String message = 'Test result'}) => http.Response(jsonEncode({
    'level': level, 'destinationVerified': true, 'message': 'Destination verified',
    'eligibilityMessage': message}), 200);
  Future<void> chooseDestination(WidgetTester tester, String name) async {
    final button = find.text('Choose Destination');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text(name));
    await tester.tap(find.text(name));
    await tester.pumpAndSettle();
  }
  Future<void> verifyDestination(WidgetTester tester) async {
    final button = find.text('Verify Destination and Check Eligibility');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
  }
  for (final entry in cases.entries) {
    testWidgets('renders relay decision ${entry.key}', (tester) async {
      final client = MockClient((request) async {
        expect(jsonDecode(request.body)['tripToken'], 'DEMO-test');
        expect(jsonDecode(request.body)['reason'], 'carpool_partner_unavailable');
        if (request.url.path == '/erh_options') {
          return options();
        }
        expect(request.url.path, '/erh_destination');
        expect(jsonDecode(request.body)['destinationId'], 'scheduled');
        return finalResult(entry.key);
      });
      await openAssessment(tester, client);
      await selectReason(tester, 'carpool_partner_unavailable');
      await tester.tap(find.text('Continue to Destination'));
      await tester.pumpAndSettle();
      for (final label in cases.values) {
        expect(find.text(label), findsNothing);
      }
      await chooseDestination(tester, 'North York Civic Centre');
      for (final label in cases.values) {
        expect(find.text(label), findsNothing);
      }
      await verifyDestination(tester);
      expect(find.text(entry.value), findsOneWidget);
    });
  }
  testWidgets('Other requires an explanation', (tester) async {
    final client = MockClient((request) async {
      expect(jsonDecode(request.body)['other'], 'Fictional event');
      if (request.url.path == '/erh_options') {
          return options();
        }
      return finalResult(2);
    });
    await openAssessment(tester, client);
    await selectReason(tester, 'other');
    final button = find.widgetWithText(FilledButton, 'Continue to Destination');
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'Fictional event');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await chooseDestination(tester, 'North York Civic Centre');
    await verifyDestination(tester);
    expect(find.text(cases[2]!), findsOneWidget);
  });
  testWidgets('Other explanation has space below the reason button', (tester) async {
    final client = MockClient((_) async => throw StateError('Unexpected request'));
    await openAssessment(tester, client, size: const Size(360, 640));
    await selectReason(tester, 'other');
    final reasonButton = find.widgetWithText(OutlinedButton, 'Other');
    final field = find.byType(TextField);
    final gap = tester.getTopLeft(field).dy - tester.getBottomLeft(reasonButton).dy;
    expect(gap, greaterThanOrEqualTo(18));
    await tester.ensureVisible(field);
    await tester.tap(field);
    await tester.pumpAndSettle();
    final label = find.text('Briefly describe the circumstances');
    expect(tester.getTopLeft(label).dy, greaterThanOrEqualTo(tester.getBottomLeft(reasonButton).dy));
  });

  testWidgets('tapping outside Other dismisses keyboard without clearing input', (tester) async {
    final client = MockClient((_) async => throw StateError('Unexpected request'));
    await openAssessment(tester, client);
    await selectReason(tester, 'other');
    final field = find.byType(TextField);
    await tester.enterText(field, 'Fictional event');
    await tester.pumpAndSettle();
    final editable = find.descendant(of: field, matching: find.byType(EditableText));
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);

    // Tap blank form padding beside the text field, not a button or the field.
    final viewport = tester.getRect(find.byKey(const ValueKey('erhEligibilityScroll')));
    await tester.tapAt(Offset(viewport.left + 8, tester.getCenter(field).dy));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.widget<TextField>(field).controller!.text, 'Fictional event');
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Continue to Destination')).onPressed, isNotNull);

    // The rider can reopen the field and continue editing normally.
    await tester.tap(field);
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editable).focusNode.hasFocus, isTrue);
  });

  testWidgets('requires explicit transit answer before assessment', (tester) async {
    final client = MockClient((_) async => throw StateError('Unexpected request'));
    await openAssessment(tester, client);
    await tester.tap(find.text('Choose a Reason'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(erhReasons['carpool_partner_unavailable']!));
    await tester.pumpAndSettle();
    final button = find.widgetWithText(FilledButton, 'Continue to Destination');
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Planned Connection'));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
  });

  testWidgets('stale trip cannot display a preliminary authorization', (tester) async {
    final client = MockClient((_) async => http.Response(
      jsonEncode({'error': 'Wrong trip; reopen the eligibility screen'}), 409));
    await openAssessment(tester, client);
    await selectReason(tester, 'carpool_partner_unavailable');
    await tester.tap(find.text('Continue to Destination'));
    await tester.pumpAndSettle();
    expect(find.text('Wrong trip; reopen the eligibility screen'), findsOneWidget);
    expect(find.text(cases[1]!), findsNothing);
  });

  testWidgets('compact screen reveals result and permits scrolling past it', (tester) async {
    const resultMessage = 'The recorded circumstances require manual review. '
        'The rider may arrange alternative transportation and submit a claim.';
    const disclaimer = 'Demo only. No ride booked, payment made or claim submitted.';
    final client = MockClient((request) async => request.url.path == '/erh_options'
      ? options() : finalResult(2, message: resultMessage));
    await openAssessment(tester, client, size: const Size(360, 640));
    await selectReason(tester, 'carpool_partner_unavailable');
    final button = find.text('Continue to Destination');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();

    await chooseDestination(tester, 'North York Civic Centre');
    await verifyDestination(tester);
    final scrollView = find.byKey(const ValueKey('erhDestinationScroll'));
    final viewport = tester.getRect(scrollView);
    final heading = find.text(cases[2]!);
    final headingRect = tester.getRect(heading);
    expect(headingRect.top, greaterThanOrEqualTo(viewport.top));
    expect(headingRect.top, lessThanOrEqualTo(viewport.center.dy + 1));
    expect(headingRect.bottom, lessThanOrEqualTo(viewport.bottom));

    // The bottom of the result is not trapped against the screen edge.
    final scrollable = find.descendant(of: scrollView,
      matching: find.byType(Scrollable));
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.maxScrollExtent, greaterThan(position.pixels));
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final lastText = tester.getRect(find.text(disclaimer));
    expect(lastText.top, greaterThanOrEqualTo(viewport.top));
    expect(lastText.bottom, lessThanOrEqualTo(viewport.center.dy + 1));
  });

  testWidgets('station selection returns only the combined relay level', (tester) async {
    final client = MockClient((request) async {
      final input = jsonDecode(request.body);
      expect(input['tripToken'], 'DEMO-test');
      expect(input['connection'], 'none');
      if (request.url.path == '/erh_options') {
        return options();
      }
      expect(request.url.path, '/erh_destination');
      expect(input['destinationId'], 'downsview_park');
      expect(input.containsKey('destinationText'), isFalse);
      return http.Response(jsonEncode({'level': 2, 'stationVerified': true,
        'destinationVerified': true, 'message': 'Station verified offline',
        'eligibilityMessage': 'Pending clarification'}), 200);
    });
    await openAssessment(tester, client);
    await selectReason(tester, 'carpool_partner_unavailable');
    await tester.tap(find.text('Continue to Destination'));
    await tester.pumpAndSettle();
    expect(find.text(cases[1]!), findsNothing);
    await chooseDestination(tester, 'Downsview Park GO');
    await tester.tap(find.text('Verify Destination and Check Eligibility'));
    await tester.pumpAndSettle();
    expect(find.text('Verified GO station'), findsOneWidget);
    expect(find.text('Level 2 — Manual review required'), findsOneWidget);
  });

  const homeChannel = MethodChannel('smart_er/home_token');
  const testToken = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  Future<void> openHome(WidgetTester tester, http.Client client) async {
    await openAssessment(tester, client);
    await selectReason(tester, 'carpool_partner_unavailable');
    await tester.tap(find.text('Continue to Destination'));
    await tester.pumpAndSettle();
    await chooseDestination(tester, 'Home');
  }

  testWidgets('Home is read-only and missing token routes to review', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(homeChannel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(homeChannel, null));
    final client = MockClient((request) async {
      if (request.url.path == '/erh_options') {
        return options();
      }
      final input = jsonDecode(request.body);
      expect(input['destinationId'], 'home');
      expect(input.containsKey('destinationText'), isFalse);
      expect(input.containsKey('homeToken'), isFalse);
      return http.Response(jsonEncode({'level': 2, 'stationVerified': false,
        'destinationVerified': false, 'homeVerified': false, 'message': 'Token needs review',
        'eligibilityMessage': 'Preliminary'}), 200);
    });
    await openHome(tester, client);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('No registered Home Token available.'), findsOneWidget);
    final button = find.widgetWithText(FilledButton, 'Verify Destination and Check Eligibility');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text('Destination needs review'), findsOneWidget);
    expect(find.text('Level 2 — Manual review required'), findsOneWidget);
  });

  for (final level in [1, 2]) {
    testWidgets('registered Home Token preserves server level $level', (tester) async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(homeChannel, (call) async {
        expect(call.method, 'read');
        expect(call.arguments['participant'], 'R-001');
        return {'token': testToken, 'label': '12 Demo Home Lane (fictional)'};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(homeChannel, null));
      final client = MockClient((request) async {
        if (request.url.path == '/erh_options') {
          return options();
        }
        final input = jsonDecode(request.body);
        expect(input['destinationId'], 'home');
        expect(input['homeToken'], testToken);
        expect(input.containsKey('destinationText'), isFalse);
        return http.Response(jsonEncode({'level': level, 'stationVerified': false,
          'destinationVerified': true, 'homeVerified': true, 'message': 'Token verified',
          'eligibilityMessage': 'Assessment'}), 200);
      });
      await openHome(tester, client);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('12 Demo Home Lane (fictional)'), findsOneWidget);
      expect(find.text(testToken), findsNothing);
      final button = find.widgetWithText(FilledButton, 'Verify Destination and Check Eligibility');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('Home Token verified'), findsOneWidget);
      expect(find.text(cases[level]!), findsOneWidget);
    });
  }

  testWidgets('ineligible reason revealed only after destination and cannot become funded', (tester) async {
    final client = MockClient((request) async {
      expect(jsonDecode(request.body)['reason'], 'missed_transit_only');
      if (request.url.path == '/erh_options') {
          return options();
        }
      return finalResult(3);
    });
    await openAssessment(tester, client);
    await selectReason(tester, 'missed_transit_only');
    await tester.tap(find.text('Continue to Destination'));
    await tester.pumpAndSettle();
    expect(find.text(cases[3]!), findsNothing);
    await chooseDestination(tester, 'Downsview Park GO');
    await verifyDestination(tester);
    expect(find.text(cases[3]!), findsOneWidget);
    expect(find.text(cases[1]!), findsNothing);
  });

  testWidgets('changing destination clears the displayed decision', (tester) async {
    final client = MockClient((request) async {
      if (request.url.path == '/erh_options') {
          return options();
        }
      return finalResult(jsonDecode(request.body)['destinationId'] == 'scheduled' ? 1 : 2);
    });
    await openAssessment(tester, client);
    await selectReason(tester, 'carpool_partner_unavailable');
    await tester.tap(find.text('Continue to Destination'));
    await tester.pumpAndSettle();
    await chooseDestination(tester, 'North York Civic Centre');
    await verifyDestination(tester);
    expect(find.text(cases[1]!), findsOneWidget);
    final selected = find.widgetWithText(OutlinedButton, 'North York Civic Centre');
    await tester.ensureVisible(selected);
    await tester.tap(selected);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Downsview Park GO'));
    await tester.pumpAndSettle();
    expect(find.text(cases[1]!), findsNothing);
    expect(find.text(cases[2]!), findsNothing);
    await verifyDestination(tester);
    expect(find.text(cases[2]!), findsOneWidget);
  });

  testWidgets('verified funded demo quote opens tracking and completes', (tester) async {
    final booking = <String, dynamic>{'bookingId': 'SIM-demo', 'destination': 'North York Civic Centre',
      'fareCents': 2850, 'simulationOnly': true, 'state': 'requested'};
    final client = MockClient((request) async {
      switch (request.url.path) {
        case '/erh_options':
          return options();
        case '/erh_destination':
          return http.Response(jsonEncode({'level': 1, 'destinationVerified': true,
            'message': 'Verified', 'eligibilityMessage': 'Eligible',
            'fareQuote': {'fareCents': 2850, 'capCents': 7500, 'withinCap': true}}), 200);
        case '/erh_book':
          expect(jsonDecode(request.body)['destinationId'], 'scheduled');
          return http.Response(jsonEncode(booking), 200);
        case '/erh_tracking':
          expect(jsonDecode(request.body)['tripToken'], 'DEMO-test');
          return http.Response(jsonEncode({...booking, 'state': 'completed'}), 200);
        default:
          throw StateError('Unexpected request');
      }
    });
    await openAssessment(tester, client);
    await selectReason(tester, 'carpool_partner_unavailable');
    await tester.tap(find.text('Continue to Destination'));
    await tester.pumpAndSettle();
    await chooseDestination(tester, 'North York Civic Centre');
    await verifyDestination(tester);
    final request = find.text('Request Emergency Ride Home');
    expect(request, findsOneWidget);
    await tester.ensureVisible(request);
    await tester.tap(request);
    await tester.pumpAndSettle();
    expect(find.text('SIMULATION ONLY'), findsOneWidget);
    expect(find.text('Reference: SIM-demo'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    final finish = find.text('Return to Emergency Ride');
    await tester.ensureVisible(finish);
    await tester.tap(finish);
    await tester.pumpAndSettle();
    expect(find.text('View Simulated Ride'), findsOneWidget);
  });

  testWidgets('Level 2 fare over cap uses existing reimbursement process', (tester) async {
    final client = MockClient((request) async {
      if (request.url.path == '/erh_options') {
        return options();
      }
      expect(request.url.path, '/erh_destination');
      return http.Response(jsonEncode({'level': 2, 'destinationVerified': true,
        'message': 'Verified', 'eligibilityMessage': 'Fare exceeds cap',
        'fareQuote': {'fareCents': 8000, 'capCents': 7500, 'withinCap': false}}), 200);
    });
    await openAssessment(tester, client);
    await selectReason(tester, 'carpool_partner_unavailable');
    await tester.tap(find.text('Continue to Destination'));
    await tester.pumpAndSettle();
    await chooseDestination(tester, 'North York Civic Centre');
    await verifyDestination(tester);
    expect(find.text(cases[2]!), findsOneWidget);
    expect(find.textContaining('existing ERH reimbursement process'), findsOneWidget);
    expect(find.text('Request Emergency Ride Home'), findsNothing);
  });

}
