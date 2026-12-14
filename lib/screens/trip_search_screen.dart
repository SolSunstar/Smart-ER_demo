import 'package:material_ui/material_ui.dart';

import '../data/demo_trip.dart';
import '../theme.dart';
import '../widgets/erh_info.dart';
import '../widgets/route_map.dart';
import 'find_rides_screen.dart';
import 'track_ride_screen.dart';

/// Start screen: current demo location, travel-mode chips and scheduled-ride actions.
class TripSearchScreen extends StatefulWidget {
  final Widget Function(String role) rideScreenBuilder;

  final String deviceRole;

  const TripSearchScreen({
    super.key,
    required this.rideScreenBuilder,
    this.deviceRole = DemoTrip.homeRole,
  });

  @override
  State<TripSearchScreen> createState() => _TripSearchScreenState();
}

class _TripSearchScreenState extends State<TripSearchScreen> {
  TravelMode _mode = TravelMode.carpool;
  // Both driver and rider have the same direct entry point. The installed
  // device role selects the interface; keep the main menu as the return route.
  void _openScheduled() {
    Navigator.pushAndRemoveUntil<void>(context,
      MaterialPageRoute(builder: (_) => widget.rideScreenBuilder(widget.deviceRole)),
      (route) => route.isFirst);
  }

  void _open(Widget screen) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => screen));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Trip Search'),
        actions: [
          // Small Emergency Ride Home info button
          IconButton(
            tooltip: 'About Emergency Ride Home',
            icon: const Icon(Icons.info_outline),
            onPressed: () => showErhInfo(context),
          ),
        ],
      ),
      body: Column(
        children: [
          // Map with travel-mode chips on top
          Expanded(
            child: Stack(
              children: [
                RouteMap(mode: _mode, currentLocation: DemoTrip.homeLocation),
                Positioned(
                  top: 8,
                  left: 8,
                  right: 8,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final m in TravelMode.values)
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: _ModeChip(
                              mode: m,
                              selected: _mode == m,
                              onTap: () => setState(() => _mode = m),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Bottom panel
          Container(
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: SafeArea(
              top: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Row(children: [
                    Icon(Icons.my_location, color: AppColors.green, size: 20),
                    SizedBox(width: 8),
                    Text('Current location', style: TextStyle(fontWeight: FontWeight.bold)),
                  ]),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    child: Text(DemoTrip.homeLocationName, style: const TextStyle(fontSize: 16)),
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: _openScheduled,
                    icon: const Icon(Icons.people),
                    label: const Text('My Scheduled Rides'),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: FilledButton.icon(
                          onPressed: () =>
                              _open(FindRidesScreen(
                                rideScreenBuilder: widget.rideScreenBuilder,
                                deviceRole: widget.deviceRole,
                              )),
                          icon: const Icon(Icons.search),
                          label: const Text('Find Rides', textAlign: TextAlign.center),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 46),
                          ),
                          onPressed: () => FindRidesScreen.showOutsideDemo(
                            context, 'Post a Ride'),
                          icon: const Icon(Icons.add),
                          label: const Text('Post a Ride'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: () => _open(
                      TrackRideScreen(
                        initialMode: _mode == TravelMode.carpool
                            ? TravelMode.bike
                            : _mode,
                      ),
                    ),
                    icon: const Icon(Icons.timeline),
                    label: const Text('Track My Own Trip'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  final TravelMode mode;
  final bool selected;
  final VoidCallback onTap;
  const _ModeChip({
    required this.mode,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final info = modeInfo[mode]!;
    return ChoiceChip(
      showCheckmark: false,
      avatar: Icon(
        info.icon,
        size: 18,
        color: selected ? Colors.white : info.color,
      ),
      label: Text(info.label),
      labelStyle: TextStyle(color: selected ? Colors.white : Colors.black87),
      selected: selected,
      selectedColor: info.color,
      backgroundColor: Colors.white,
      onSelected: (_) => onTap(),
    );
  }
}

