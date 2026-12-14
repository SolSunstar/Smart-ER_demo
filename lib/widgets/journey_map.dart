import 'package:flutter_map/flutter_map.dart';
import 'package:material_ui/material_ui.dart';
import '../data/demo_journey.dart';
import '../theme.dart';
import 'route_map.dart';

class JourneyMap extends StatelessWidget {
  final int stage, remaining, duration;
  final String? riderToken;
  final List<int>? routeStops;
  final int? legStart;
  final bool showRiderVehicle;
  const JourneyMap({super.key, required this.stage, required this.remaining,
    required this.duration, this.riderToken, this.routeStops, this.legStart,
    this.showRiderVehicle = false});

  // The driver sees the full planned route. Riders see only their own segment;
  // the vehicle marker is restricted until pickup has been verified.
  @override
  Widget build(BuildContext context) {
    final token = riderToken;
    final start = token == null ? 0 : DemoJourney.pickup(token);
    final end = token == null ? 4 : DemoJourney.dropoff(token);
    final allStops = routeStops ?? [0, 1, 2, 3, 4];
    // Riders see only their own pickup-to-drop-off segment. Intermediate
    // stops may shape the actual carpool route but never receive rider pins.
    final selected = token == null ? allStops : [start,
      ...allStops.where((i) => i > start && i < end && allStops.contains(start) && allStops.contains(end)), end];
    final route = DemoJourney.routeForStops(selected);
    final boundsPoints = route.length < 2
      ? (token == null ? DemoJourney.stops.take(2).toList() : [DemoJourney.stops[start], DemoJourney.stops[end]])
      : route;
    // Never reveal the approach, even during the last five seconds before
    // pickup. The caller enables this marker only after BLE verification.
    final showVehicle = token == null || (showRiderVehicle &&
      stage > start && stage <= end && (legStart ?? stage - 1) >= start);
    final vehicle = showVehicle
      ? DemoJourney.vehicle(stage, remaining, duration, legStart: legStart)
      : null;
    return SizedBox(height: 210, child: RouteMap.withOfflineLabel(FlutterMap(
      options: MapOptions(initialCameraFit: CameraFit.bounds(
        bounds: LatLngBounds.fromPoints(boundsPoints),
        padding: const EdgeInsets.all(35),
      )),
      children: [
        if (RouteMap.hasBasemap) RouteMap.basemapLayer(),
        PolylineLayer(polylines: [Polyline(points: route, color: AppColors.bluetooth, strokeWidth: 5)]),
        MarkerLayer(markers: [
          for (final i in selected)
            if (token == null || i == start || i == end)
              Marker(point: DemoJourney.stops[i], width: 32, height: 32,
                child: Icon(i == end || i >= 3 ? Icons.flag : Icons.place,
                  color: i == end || i >= 3 ? AppColors.emergency : AppColors.green, size: 29)),
          if (vehicle != null) Marker(point: vehicle, width: 30, height: 30,
            child: Container(decoration: BoxDecoration(color: AppColors.bluetooth,
              shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 2)),
              child: const Icon(Icons.directions_car, color: Colors.white, size: 18))),
        ]),
        if (RouteMap.tilesEnabled) RichAttributionWidget(attributions: [TextSourceAttribution('OpenStreetMap contributors')]),
      ],
    )));
  }
}
