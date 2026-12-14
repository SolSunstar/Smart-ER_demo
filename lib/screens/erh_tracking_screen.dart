import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

String demoFare(int cents) => '\$${(cents / 100).toStringAsFixed(2)} CAD';

class ErhTrackingScreen extends StatefulWidget {
  final String relayUrl;
  final String participant;
  final String tripToken;
  final http.Client client;
  final Map<String, dynamic> initial;

  const ErhTrackingScreen({super.key, required this.relayUrl,
    required this.participant, required this.tripToken, required this.client,
    required this.initial});

  @override
  State<ErhTrackingScreen> createState() => _ErhTrackingScreenState();
}

class _ErhTrackingScreenState extends State<ErhTrackingScreen> {
  late Map<String, dynamic> _ride = widget.initial;
  Timer? _timer;
  bool _busy = false;
  String? _error;

  static const stages = <String, String>{
    'requested': 'Finding a simulated driver',
    'assigned': 'Simulated driver on the way',
    'arrived': 'Simulated driver at pickup',
    'in_transit': 'Simulated ride in progress',
    'completed': 'Simulated ride complete',
  };

  @override
  void initState() {
    super.initState();
    if (_ride['state'] != 'completed') {
      _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  // Tracking is driven by the relay’s simulated timeline, not the phone clock.
  // Polling stops at completion; no real ride provider is contacted.
  Future<void> _refresh() async {
    if (_busy || !mounted || _ride['state'] == 'completed') return;
    _busy = true;
    try {
      final response = await widget.client.post(Uri.parse('${widget.relayUrl}/erh_tracking'),
        headers: {'X-Demo-Participant': widget.participant, 'Content-Type': 'application/json'},
        body: jsonEncode({'tripToken': widget.tripToken})).timeout(const Duration(seconds: 5));
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (!mounted) return;
      if (response.statusCode != 200 || data['bookingId'] != _ride['bookingId'] ||
          data['simulationOnly'] != true || !stages.containsKey(data['state'])) {
        setState(() => _error = 'Tracking unavailable. No real ride was booked.');
        return;
      }
      setState(() { _ride = data; _error = null; });
      if (_ride['state'] == 'completed') {
        _timer?.cancel();
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Tracking unavailable. Retrying…');
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = stages.keys.toList().indexOf(_ride['state'] as String);
    return Scaffold(appBar: AppBar(title: const Text('Emergency ride tracking')),
      body: ListView(padding: const EdgeInsets.all(20), children: [
        const Text('SIMULATION ONLY', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        Text(stages[_ride['state']] ?? 'Tracking unavailable',
          style: const TextStyle(fontSize: 23, fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        Text('Destination: ${_ride['destination']}'),
        Text('Demo fare: ${demoFare(_ride['fareCents'] as int)}'),
        Text('Reference: ${_ride['bookingId']}'),
        const SizedBox(height: 20),
        for (final (index, label) in stages.values.indexed)
          ListTile(leading: Icon(index <= current ? Icons.check_circle : Icons.schedule),
            title: Text(label), dense: true),
        if (_error != null) Text(_error!),
        const SizedBox(height: 12),
        const Text('No real Uber driver, vehicle, ride or payment has been requested. Tracking is accelerated for this demonstration.'),
        const SizedBox(height: 12),
        if (_ride['state'] == 'completed')
          FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Return to Emergency Ride')),
      ]));
  }
}
