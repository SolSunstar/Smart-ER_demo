import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_er_demo/widgets/handshake_confirmation_overlay.dart';

Map<String, dynamic> snapshot({String trip = 'DEMO-1',
    String jordan = 'waiting', String taylor = 'waiting',
    bool partial = false, int stage = 2}) => {
  'tripToken': trip, 'stage': stage,
  'riders': {
    for (final entry in {'R-001': jordan, 'R-002': taylor}.entries)
      entry.key: {
        'status': entry.value,
        'pickedAt': entry.value == 'onboard' ? 720 : null,
        'reports': entry.value == 'onboard' ? ['D-001', entry.key]
            : partial ? ['D-001'] : <String>[],
      },
  },
};

Future<void> update(WidgetTester tester, Map<String, dynamic> state,
    {String? riderToken}) async {
  await tester.pumpWidget(MaterialApp(home: HandshakeConfirmationOverlay(
    snapshot: state, riderToken: riderToken,
    child: const Scaffold(body: Center(child: Text('Commute active'))),
  )));
  await tester.pump();
}

void main() {
  final label = find.text('Handshake Confirmed');

  testWidgets('only two-sided confirmation dims screen for three seconds', (tester) async {
    await update(tester, snapshot());
    await update(tester, snapshot(partial: true));
    expect(label, findsNothing);
    await update(tester, snapshot(jordan: 'onboard'));
    expect(label, findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect(find.byWidgetPredicate((widget) => widget is ModalBarrier &&
        widget.color == Colors.black54 && !widget.dismissible), findsOneWidget);
    expect(find.text('Commute active'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 2999));
    expect(label, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1));
    expect(label, findsNothing);
    expect(find.text('Commute active'), findsOneWidget);
    await update(tester, snapshot(jordan: 'onboard'));
    expect(label, findsNothing);
  });

  testWidgets('driver sees each passenger confirmation independently', (tester) async {
    await update(tester, snapshot());
    await update(tester, snapshot(jordan: 'onboard'));
    expect(label, findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(label, findsNothing);
    await update(tester, snapshot(jordan: 'onboard', taylor: 'onboard'));
    expect(label, findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(label, findsNothing);
  });

  for (final token in ['R-001', 'R-002']) {
    testWidgets('rider $token sees only their own confirmation', (tester) async {
      await update(tester, snapshot(), riderToken: token);
      await update(tester, snapshot(
        jordan: token == 'R-002' ? 'onboard' : 'waiting',
        taylor: token == 'R-001' ? 'onboard' : 'waiting'), riderToken: token);
      expect(label, findsNothing);
      await update(tester, snapshot(jordan: 'onboard', taylor: 'onboard'),
        riderToken: token);
      expect(label, findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(label, findsNothing);
    });
  }

  testWidgets('new trip clears the notice and allows another confirmation', (tester) async {
    await update(tester, snapshot());
    await update(tester, snapshot(jordan: 'onboard'));
    expect(label, findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await update(tester, snapshot(trip: 'DEMO-2'));
    expect(label, findsNothing);
    await update(tester, snapshot(trip: 'DEMO-2', jordan: 'onboard'));
    await tester.pump(const Duration(seconds: 2));
    expect(label, findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(label, findsNothing);
  });

  testWidgets('cancellation or completion clears the notice immediately', (tester) async {
    await update(tester, snapshot(), riderToken: 'R-001');
    await update(tester, snapshot(jordan: 'onboard'), riderToken: 'R-001');
    expect(label, findsOneWidget);
    await update(tester, snapshot(jordan: 'driver_cancelled'), riderToken: 'R-001');
    expect(label, findsNothing);
    await tester.pump(const Duration(seconds: 3));
    expect(label, findsNothing);
  });

  testWidgets('opening a previously confirmed ride does not replay a popup', (tester) async {
    await update(tester, snapshot(jordan: 'onboard'));
    expect(label, findsNothing);
    await update(tester, snapshot(jordan: 'onboard'));
    expect(label, findsNothing);
  });

  testWidgets('two confirmations in one update each get three seconds', (tester) async {
    await update(tester, snapshot());
    await update(tester, snapshot(jordan: 'onboard', taylor: 'onboard'));
    expect(label, findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(label, findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(label, findsNothing);
  });

  testWidgets('disposing the overlay cancels its timer', (tester) async {
    await update(tester, snapshot());
    await update(tester, snapshot(jordan: 'onboard'));
    expect(label, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
    expect(tester.takeException(), isNull);
  });
}
