import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:smart_er_demo/data/demo_journey.dart';
import 'package:smart_er_demo/data/demo_trip.dart';
import 'package:smart_er_demo/widgets/journey_map.dart';
import 'package:smart_er_demo/widgets/route_map.dart';

void main() {
  setUp(() {
    RouteMap.tilesEnabled = false;
    RouteMap.offlineBasemapEnabled = false;
  });
  tearDown(() {
    RouteMap.tilesEnabled = true;
    RouteMap.offlineBasemapEnabled = false;
  });

  Future<void> show(WidgetTester tester, {String? token, int stage = 1,
    int legStart = 0, bool onboard = false,
    List<int> stops = const [0, 1, 2, 3, 4]}) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: JourneyMap(
      stage: stage, remaining: 5, duration: 720, legStart: legStart,
      riderToken: token, showRiderVehicle: onboard, routeStops: stops,
    ))));
    await tester.pump();
  }

  MarkerLayer markers(WidgetTester tester) =>
    tester.widget<MarkerLayer>(find.byType(MarkerLayer));
  PolylineLayer line(WidgetTester tester) =>
    tester.widget<PolylineLayer>(find.byType(PolylineLayer));

  test('Arboretum pickup uses the 75 Arboretum Lane demo point', () {
    final index = DemoJourney.pickup('R-001');
    final pickup = DemoJourney.stops[index];
    expect(DemoJourney.names[index], 'Arboretum pickup');
    expect(pickup.latitude, closeTo(43.77283, 0.000001));
    expect(pickup.longitude, closeTo(-79.50963, 0.000001));
    expect(DemoJourney.legBetween(0, index).last, pickup);
    expect(DemoJourney.route(index, 4).first, pickup);
    expect(DemoJourney.vehicle(index, 0, 720), pickup);
  });

  testWidgets('Jordan sees only pickup and destination during approach', (tester) async {
    await show(tester, token: 'R-001');
    expect(markers(tester).markers.map((m) => m.point).toList(),
      [DemoJourney.stops[1], DemoJourney.stops[4]]);
    expect(line(tester).polylines.single.points, DemoJourney.route(1, 4));
  });

  testWidgets('Taylor sees only own leg even when driver is at their pickup', (tester) async {
    await show(tester, token: 'R-002', stage: 2, legStart: 1);
    expect(markers(tester).markers.map((m) => m.point).toList(),
      [DemoJourney.stops[2], DemoJourney.stops[3]]);
    expect(line(tester).polylines.single.points, DemoJourney.route(2, 3));
  });

  testWidgets('Onboard rider can see vehicle on own route, not approach', (tester) async {
    await show(tester, token: 'R-001', stage: 2, legStart: 1, onboard: true);
    expect(markers(tester).markers, hasLength(3));
    expect(markers(tester).markers.last.point,
      DemoJourney.vehicle(2, 5, 720, legStart: 1));
    expect(line(tester).polylines.single.points, DemoJourney.route(1, 4));
  });

  testWidgets('Offline journey uses schematic label and no network tile layer', (tester) async {
    await show(tester);
    expect(find.byType(TileLayer), findsNothing);
    expect(find.text('Offline demo map · schematic'), findsOneWidget);
    expect(markers(tester).markers, hasLength(6));
    expect(line(tester).polylines.single.points, DemoJourney.route(0, 4));
  });

  testWidgets('Saved basemap is behind the journey and never uses network tiles', (tester) async {
    RouteMap.offlineBasemapEnabled = true;
    await show(tester);
    expect(find.byType(TileLayer), findsNothing);
    expect(find.byType(OverlayImageLayer), findsOneWidget);
    expect(find.text('Offline map · © OpenStreetMap contributors'), findsOneWidget);
    final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
    expect(map.children.first, isA<OverlayImageLayer>());
    expect(line(tester).polylines.single.points, DemoJourney.route(0, 4));
    expect(markers(tester).markers, hasLength(6));
  });

  testWidgets('Saved basemap also appears behind the home location pin', (tester) async {
    RouteMap.offlineBasemapEnabled = true;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: RouteMap(
      mode: TravelMode.carpool, height: 210,
      currentLocation: DemoJourney.stops.first,
    ))));
    await tester.pump();
    expect(find.byType(TileLayer), findsNothing);
    expect(find.byType(OverlayImageLayer), findsOneWidget);
    expect(markers(tester).markers, hasLength(1));
    expect(markers(tester).markers.single.point, DemoJourney.stops.first);
  });

  testWidgets('Driver retains IKEA, full route and moving vehicle', (tester) async {
    await show(tester);
    expect(markers(tester).markers, hasLength(6));
    expect(markers(tester).markers.first.point, DemoJourney.stops[0]);
    expect(line(tester).polylines.single.points, DemoJourney.route(0, 4));
  });
}
