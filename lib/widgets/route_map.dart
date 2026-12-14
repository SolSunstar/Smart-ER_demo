import 'package:material_ui/material_ui.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../data/demo_trip.dart';
import '../data/offline_basemap_config.dart';
import '../theme.dart';

/// OpenStreetMap view of the demo route, coloured by travel mode.
/// Optionally shows where the other person (driver/passenger) is.
class RouteMap extends StatelessWidget {
  /// Turned off in widget tests, which can't download map tiles.
  static bool tilesEnabled = const bool.fromEnvironment(
    'DEMO_ONLINE_MAPS', defaultValue: true,
  );

  /// Set false in tests that specifically exercise the schematic fallback.
  static bool offlineBasemapEnabled = OfflineBasemapConfig.available;

  static bool get hasBasemap => tilesEnabled || offlineBasemapEnabled;

  // Prefer bundled raster imagery during offline demos. Its coordinates come
  // from the import tool; do not change the bounds without replacing the image.
  static Widget basemapLayer() {
    if (tilesEnabled) {
      return TileLayer(
        urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
        userAgentPackageName: 'com.example.smart_er_demo',
      );
    }
    // The exported map is north-up in Web Mercator, the same projection
    // used by FlutterMap. Keep route and marker layers above this image.
    return OverlayImageLayer(overlayImages: [
      OverlayImage(
        imageProvider: const AssetImage('assets/offline_map/map.png'),
        bounds: LatLngBounds(
          const LatLng(OfflineBasemapConfig.south, OfflineBasemapConfig.west),
          const LatLng(OfflineBasemapConfig.north, OfflineBasemapConfig.east),
        ),
      ),
    ]);
  }

  // Preserve OpenStreetMap attribution for the saved image. A missing import
  // deliberately falls back to a labelled schematic rather than an online fetch.
  static Widget withOfflineLabel(Widget map) => tilesEnabled ? map : Stack(
    fit: StackFit.expand,
    children: [
      map,
      Positioned(
        left: 8, bottom: 8,
        child: IgnorePointer(child: DecoratedBox(
          decoration: const BoxDecoration(color: Colors.white,
            borderRadius: BorderRadius.all(Radius.circular(5))),
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            child: Text(offlineBasemapEnabled
              ? 'Offline map · © OpenStreetMap contributors'
              : 'Offline demo map · schematic',
              style: const TextStyle(fontSize: 11, color: Colors.black87))),
        )),
      ),
    ],
  );

  final TravelMode mode;
  final double? height;
  final LatLng? partner;
  final LatLng? currentLocation;
  final IconData partnerIcon;

  const RouteMap({
    super.key,
    required this.mode,
    this.height,
    this.partner,
    this.currentLocation,
    this.partnerIcon = Icons.directions_car,
  });

  @override
  Widget build(BuildContext context) {
    final info = modeInfo[mode]!;
    final location = currentLocation;

    final map = FlutterMap(
      options: location != null ? MapOptions(initialCenter: location, initialZoom: 15) : MapOptions(
        initialCameraFit: CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(DemoTrip.route),
          padding: const EdgeInsets.fromLTRB(40, 70, 40, 30),
        ),
      ),
      children: [
        if (hasBasemap) basemapLayer(),
        if (location == null) PolylineLayer(
          polylines: [
            Polyline(points: DemoTrip.route, color: info.color, strokeWidth: 5),
          ],
        ),
        MarkerLayer(
          markers: [
            if (location != null)
              _pin(location, Icons.my_location, AppColors.green)
            else ...[
              _pin(DemoTrip.origin, Icons.place, AppColors.green),
              _pin(DemoTrip.destination, Icons.flag, AppColors.emergency),
              if (partner != null) _partnerMarker(partner!),
            ],
          ],
        ),
        if (tilesEnabled) RichAttributionWidget(
          attributions: [TextSourceAttribution('OpenStreetMap contributors')],
        ),
      ],
    );

    final labelled = withOfflineLabel(map);
    return height == null ? labelled : SizedBox(height: height, child: labelled);
  }

  Marker _pin(LatLng point, IconData icon, Color color) => Marker(
        point: point,
        width: 36,
        height: 36,
        alignment: Alignment.topCenter,
        child: Icon(icon, color: color, size: 36),
      );

  Marker _partnerMarker(LatLng point) => Marker(
        point: point,
        width: 34,
        height: 34,
        child: Container(
          decoration: BoxDecoration(
            color: AppColors.bluetooth,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2),
          ),
          child: Icon(partnerIcon, color: Colors.white, size: 18),
        ),
      );
}
