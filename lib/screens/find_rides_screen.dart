import 'package:material_ui/material_ui.dart';

import '../data/demo_trip.dart';

/// Public Find Rides menu with the proposed Smart-ER scheduled-rides entry.
class FindRidesScreen extends StatelessWidget {
  final Widget Function(String role) rideScreenBuilder;
  final String deviceRole;

  const FindRidesScreen({
    super.key,
    required this.rideScreenBuilder,
    this.deviceRole = DemoTrip.homeRole,
  });

  static void showOutsideDemo(BuildContext context, String title) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: const Text(
          'This option is outside the Smart-ER demonstration. '
          'Use My Scheduled Rides to access the scheduled carpool demo.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  void _openRide(BuildContext context) {
    // Preserve the original completion/reset route back to Trip Search.
    Navigator.pushAndRemoveUntil<void>(
      context,
      MaterialPageRoute(builder: (_) => rideScreenBuilder(deviceRole)),
      (route) => route.isFirst,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Find Rides')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 12),
          children: [
            ListTile(
              leading: const Icon(Icons.people),
              title: const Text('My Scheduled Rides'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _openRide(context),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.people),
              title: const Text('Find Carpool Partners'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showOutsideDemo(context, 'Find Carpool Partners'),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.directions_car),
              title: const Text('Book/Post Ride'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showOutsideDemo(context, 'Book/Post Ride'),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.pedal_bike),
              title: const Text('Bike/Transit/Walking Partners'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showOutsideDemo(context, 'Bike/Transit/Walking Partners'),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.directions_bus),
              title: const Text('Transit'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showOutsideDemo(context, 'Transit'),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.map),
              title: const Text('Route Planner'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showOutsideDemo(context, 'Route Planner'),
            ),
          ],
        ),
      ),
    );
  }
}
