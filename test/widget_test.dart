// This is a basic Flutter widget test.
//
// To perform an interaction with a widget in your test, use the WidgetTester
// utility in the flutter_test package. For example, you can send tap and scroll
// gestures. You can also use WidgetTester to find child widgets in the widget
// tree, read text, and verify that the values of widget properties are correct.

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:smart_er_demo/data/demo_journey.dart';
import 'package:smart_er_demo/data/demo_trip.dart';

import 'package:smart_er_demo/main.dart';
import 'package:smart_er_demo/screens/trip_search_screen.dart';
import 'package:smart_er_demo/widgets/route_map.dart';
import 'package:smart_er_demo/widgets/handshake_card.dart';
import 'package:smart_er_demo/services/proximity_service.dart';

void main() {
  setUp(() {
    RouteMap.tilesEnabled = false;
    RouteMap.offlineBasemapEnabled = false;
  });
  tearDown(() {
    RouteMap.tilesEnabled = true;
    RouteMap.offlineBasemapEnabled = false;
  });

  testWidgets('App starts on Trip Search', (tester) async {
    await tester.pumpWidget(const SmartERApp());
    await tester.pump();

    expect(find.text('Trip Search'), findsOneWidget);
    expect(find.text('Find Rides'), findsOneWidget);
    expect(find.byIcon(Icons.search), findsOneWidget);
    expect(find.text('My Scheduled Rides'), findsOneWidget);
    expect(find.text('Post a Ride'), findsOneWidget);
    expect(find.text('Track My Own Trip'), findsOneWidget);
  });

  testWidgets('Trip Search title is inert when held for five seconds', (tester) async {
    await tester.pumpWidget(const SmartERApp());
    await tester.pump();
    final gesture = await tester.startGesture(tester.getCenter(find.text('Trip Search')));
    await tester.pump(const Duration(seconds: 6));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(find.text('Trip Search'), findsOneWidget);
    expect(find.text('My Scheduled Rides'), findsOneWidget);
    expect(find.text('Find Rides'), findsOneWidget);
  });

  for (final role in ['Driver', 'Rider']) {
    testWidgets('Home scheduled shortcut opens $role', (tester) async {
      await tester.pumpWidget(MaterialApp(home: TripSearchScreen(
        deviceRole: role,
        rideScreenBuilder: (selectedRole) => Scaffold(
          appBar: AppBar(title: Text('$selectedRole demo')),
        ),
      )));
      await tester.pump();
      await tester.tap(find.text('My Scheduled Rides'));
      await tester.pumpAndSettle();
      expect(find.text('$role demo'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Trip Search'), findsOneWidget);
    });
  }

  testWidgets('Find Rides opens the public menu without starting a ride',
      (tester) async {
    var rideOpens = 0;
    await tester.pumpWidget(MaterialApp(
      home: TripSearchScreen(rideScreenBuilder: (role) {
        rideOpens++;
        return Scaffold(body: Text(role));
      }),
    ));
    await tester.pump();
    await tester.tap(find.text('Find Rides'));
    await tester.pumpAndSettle();
    for (final option in [
      'My Scheduled Rides',
      'Find Carpool Partners',
      'Book/Post Ride',
      'Bike/Transit/Walking Partners',
      'Transit',
      'Route Planner',
    ]) {
      expect(find.text(option), findsOneWidget);
    }
    expect(rideOpens, 0);
    await tester.tap(find.text('Find Carpool Partners'));
    await tester.pumpAndSettle();
    expect(find.textContaining('outside the Smart-ER demonstration'),
        findsOneWidget);
    expect(rideOpens, 0);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.text('Book/Post Ride'), findsOneWidget);
    await tester.tap(find.text('Book/Post Ride'));
    await tester.pumpAndSettle();
    expect(find.textContaining('outside the Smart-ER demonstration'),
        findsOneWidget);
    expect(rideOpens, 0);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
  });

  for (final role in ['Rider', 'Driver']) {
    testWidgets('Post a ride does not open a scheduled $role commute',
        (tester) async {
      var rideOpens = 0;
      await tester.pumpWidget(MaterialApp(
        home: TripSearchScreen(
          deviceRole: role,
          rideScreenBuilder: (selectedRole) {
            rideOpens++;
            return Scaffold(body: Text('$selectedRole demo'));
          },
        ),
      ));
      await tester.pump();
      await tester.tap(find.text('Post a Ride'));
      await tester.pumpAndSettle();
      expect(find.textContaining('outside the Smart-ER demonstration'),
          findsOneWidget);
      expect(rideOpens, 0);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.text('Trip Search'), findsOneWidget);
    });

    testWidgets('My Scheduled Rides opens $role and returns to Trip Search',
        (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: TripSearchScreen(
          deviceRole: role,
          rideScreenBuilder: (selectedRole) => Scaffold(
            appBar: AppBar(title: Text('$selectedRole demo')),
          ),
        ),
      ));
      await tester.pump();
      await tester.tap(find.text('Find Rides'));
      await tester.pumpAndSettle();
      expect(find.text('My Scheduled Rides'), findsOneWidget);
      await tester.tap(find.text('My Scheduled Rides'));
      await tester.pumpAndSettle();
      expect(find.text('$role demo'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Trip Search'), findsOneWidget);
      expect(find.text('Find Rides'), findsOneWidget);
    });
  }

  test('Each device starts at its own demo location', () {
    expect(DemoTrip.homeStop(role: 'Driver'), 0);
    expect(DemoTrip.homeStop(role: 'Rider', riderToken: 'R-001'), 1);
    expect(DemoTrip.homeStop(role: 'Rider', riderToken: 'R-002'), 2);
  });

  testWidgets('Home map shows only its current location', (tester) async {
    await tester.pumpWidget(const SmartERApp());
    await tester.pump();
    expect(find.text('Current location'), findsOneWidget);
    expect(find.byType(TileLayer), findsNothing);
    expect(find.text('Offline demo map · schematic'), findsOneWidget);
    expect(find.text(DemoTrip.homeLocationName), findsOneWidget);
    final markers = tester.widget<MarkerLayer>(find.byType(MarkerLayer)).markers;
    expect(markers, hasLength(1));
    expect(markers.single.point, DemoTrip.homeLocation);
    expect(find.byType(PolylineLayer), findsNothing);
    expect(find.text('From'), findsNothing);
    expect(find.text('To'), findsNothing);
  });

  test('Approach heading changes strictly below five minutes', () {
    expect(DemoJourney.pickupApproachHeading(720), 'Your driver is on their way');
    expect(DemoJourney.pickupApproachHeading(300), 'Your driver is on their way');
    expect(DemoJourney.pickupApproachHeading(299), 'Your Carpool is almost at the Pick Up');
    expect(DemoJourney.pickupApproachHeading(0), 'Your Carpool is almost at the Pick Up');
  });

  testWidgets('Displays confirmed handshake', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: HandshakeCard(
            status: ProximityStatus.connected,
            partnerName: 'Alex M.',
          ),
        ),
      ),
    );

    expect(find.text('Handshake confirmed'), findsOneWidget);
    expect(
      find.text('Pickup with Alex M. verified. Commute is now active.'),
      findsOneWidget,
    );
  });
}