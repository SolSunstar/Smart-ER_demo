import 'package:material_ui/material_ui.dart';

import '../services/proximity_service.dart';
import 'demo_journey.dart';

/// Personal demo home position; no GPS lookup or route preview on home.
/// Rider route data is retained for the separate Track my own trip feature.
class DemoTrip {
  static const homeRole = String.fromEnvironment('DEMO_DEVICE_ROLE', defaultValue: 'Rider');
  static int homeStop({String role = homeRole, String riderToken = DemoRideRoster.localRiderToken}) =>
      role == 'Driver' ? 0 : DemoJourney.pickup(riderToken);
  static String get homeLocationName => DemoJourney.names[homeStop()];
  static final homeLocation = DemoJourney.stops[homeStop()];
  static const _riderToken = DemoRideRoster.localRiderToken;
  static const _isRiderB = _riderToken == 'R-002';
  static const originName = _isRiderB
      ? 'Vanier Lot pickup zone'
      : DemoJourney.arboretumPickupName;
  static const destinationName = _isRiderB
      ? 'Yorkdale Shopping Centre'
      : 'North York Civic Centre';

  static final origin = DemoJourney.stops[DemoJourney.pickup(_riderToken)];
  static final destination = DemoJourney.stops[DemoJourney.dropoff(_riderToken)];
  static final route = DemoJourney.route(
    DemoJourney.pickup(_riderToken),
    DemoJourney.dropoff(_riderToken),
  );
  static final driverApproaching = DemoJourney.stops.first;
}

enum TravelMode { carpool, transit, bike, walk }

class ModeInfo {
  final String label;
  final IconData icon;
  final Color color;
  final int minutes; // one-way trip time
  final double cost; // one-way cost in dollars
  final double co2Kg; // one-way CO2 per person

  const ModeInfo(
      this.label, this.icon, this.color, this.minutes, this.cost, this.co2Kg);
}

/// Legacy illustrative impact estimates; not calculated from the new route.
/// Driving alone remains the comparison baseline until impact calibration.
const driveAlone =
    ModeInfo('Drive alone', Icons.directions_car, Colors.grey, 16, 9.50, 1.9);

const modeInfo = <TravelMode, ModeInfo>{
  TravelMode.carpool: ModeInfo(
      'Carpool', Icons.people, Color(0xFF1E88E5), 20, 4.75, 0.95),
  TravelMode.transit: ModeInfo(
      'Transit', Icons.directions_bus, Color(0xFF8E24AA), 32, 3.35, 0.45),
  TravelMode.bike:
      ModeInfo('Bike', Icons.pedal_bike, Color(0xFF2E7D32), 30, 0, 0),
  TravelMode.walk:
      ModeInfo('Walk', Icons.directions_walk, Color(0xFFE65100), 95, 0, 0),
};
