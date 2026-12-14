import 'package:material_ui/material_ui.dart';

import 'screens/trip_search_screen.dart';
import 'screens/ride_screen.dart';
import 'theme.dart';

// App entry point: the installed demo role is resolved by TripSearchScreen.
// Keep navigation and theme here; trip state is owned by the relay.
void main() {
  runApp(const SmartERApp());
}

class SmartERApp extends StatelessWidget {
  const SmartERApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Smart-ER',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      home: TripSearchScreen(
        rideScreenBuilder: (role) => RideScreen(role: role),
      ),
    );
  }
}