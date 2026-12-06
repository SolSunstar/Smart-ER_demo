import 'package:material_ui/material_ui.dart';

import 'screens/trip_search_screen.dart';
import 'screens/ride_screen.dart';
import 'theme.dart';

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