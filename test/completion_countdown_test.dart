import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_er_demo/widgets/completion_countdown.dart';

Future<void> openCompletion(WidgetTester tester, {required bool returnHome}) async {
  await tester.pumpWidget(MaterialApp(home: Builder(builder: (homeContext) {
    return Scaffold(body: TextButton(onPressed: () {
      unawaited(Navigator.of(homeContext).push<void>(MaterialPageRoute<void>(
        builder: (rideContext) => Scaffold(body: TextButton(onPressed: () async {
          final navigator = Navigator.of(rideContext, rootNavigator: true);
          final rideRoute = ModalRoute.of(rideContext);
          late final DialogRoute<void> dialog;
          dialog = DialogRoute<void>(context: rideContext,
            barrierDismissible: false, builder: (_) => PopScope(
              canPop: false, child: AlertDialog(title: const Text('Ride complete'),
                actions: [CompletionCountdown(returnHome: returnHome, onEnd: () {
                  if (dialog.isCurrent) navigator.pop<void>();
                })]),
            ));
          await navigator.push<void>(dialog);
          if (returnHome) {
            navigator.popUntil((route) => route.isFirst);
          } else {
            navigator.popUntil((route) => route == rideRoute);
          }
        }, child: const Text('Navigation'))),
      )));
    }, child: const Text('Main menu')));
  })));
  await tester.tap(find.text('Main menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Navigation'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('rider or final driver returns home after ten seconds', (tester) async {
    await openCompletion(tester, returnHome: true);
    expect(find.text('End Ride (10s)'), findsOneWidget);
    expect(find.text('Automatically returning to the main menu in 10 seconds.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 8));
    expect(find.text('Ride complete'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.text('Ride complete'), findsNothing);
    expect(find.text('Main menu'), findsOneWidget);
  });

  testWidgets('intermediate driver returns to navigation after ten seconds', (tester) async {
    await openCompletion(tester, returnHome: false);
    expect(find.text('Automatically returning to navigation in 10 seconds.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.text('Ride complete'), findsNothing);
    expect(find.text('Navigation'), findsOneWidget);
    expect(find.text('Main menu'), findsNothing);
  });

  testWidgets('manual End Ride closes immediately without a second timer pop', (tester) async {
    await openCompletion(tester, returnHome: false);
    await tester.tap(find.text('End Ride (10s)'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 12));
    expect(find.text('Navigation'), findsOneWidget);
    expect(find.text('Ride complete'), findsNothing);
  });
}
