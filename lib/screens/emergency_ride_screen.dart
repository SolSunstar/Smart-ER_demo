import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../theme.dart';
import 'erh_destination_screen.dart';

// Stable IDs are the contract with relay/erh_policy.py. Display labels may change.
const erhReasons = <String, String>{
  'personal_emergency': 'Unexpected personal illness, injury or emergency',
  'family_emergency': 'Unexpected family illness or emergency',
  'unexpected_overtime': 'Supervisor-approved unscheduled overtime',
  'carpool_partner_unavailable': 'Unexpected carpool partner unavailability',
  'bicycle_incident': 'Bicycle accident or breakdown',
  'missed_pickup': 'Unexplained missed carpool pickup',
  'missed_transit_only': 'Missed train or transit disruption only',
  'known_absence': 'Previously known carpool partner absence',
  'voluntary_cancellation': 'Voluntary cancellation or personal schedule change',
  'other': 'Other',
};

const driverCancellationReasons = <String, String>{
  'illness': 'Unexpected illness or injury (must leave early or stay late)',
  'family_emergency': 'Unexpected family emergency (must leave early or stay late)',
  'unexpected_overtime': 'Unexpected overtime',
  'vehicle_breakdown': 'Vehicle breakdown',
  'known_absence': 'Previously known absence or schedule change',
  'voluntary_cancellation': 'Voluntary cancellation / personal choice',
  'other': 'Other / cannot verify',
};

Future<void> requestEmergencyRide(BuildContext context, {
  required String relayUrl,
  required String participant,
  required String tripToken,
}) async {
  await Navigator.push<void>(context, MaterialPageRoute(builder: (_) =>
    EmergencyRideEligibilityScreen(relayUrl: relayUrl,
      participant: participant, tripToken: tripToken)));
}

class EmergencyRideEligibilityScreen extends StatefulWidget {
  final String relayUrl;
  final String participant;
  final String tripToken;
  final http.Client? client; // Optional injection for widget tests.
  const EmergencyRideEligibilityScreen({super.key, required this.relayUrl,
    required this.participant, required this.tripToken, this.client});

  @override
  State<EmergencyRideEligibilityScreen> createState() => _EmergencyRideEligibilityScreenState();
}

class _EmergencyRideEligibilityScreenState extends State<EmergencyRideEligibilityScreen> {
  final _other = TextEditingController();
  late final _client = widget.client ?? http.Client();
  String? _reason;
  String? _connection;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _other.dispose();
    if (widget.client == null) _client.close();
    super.dispose();
  }

  Map<String, dynamic> _assessmentInput() => {
    'tripToken': widget.tripToken, 'reason': _reason, 'connection': _connection,
    if (_reason == 'other') 'other': _other.text.trim(),
  };

  Future<void> _chooseReason() async {
    final selected = await showDialog<String>(context: context, builder: (context) =>
      SimpleDialog(title: const Text('Select the applicable reason'), children: [
        for (final entry in erhReasons.entries)
          SimpleDialogOption(onPressed: () => Navigator.pop(context, entry.key),
            child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(entry.value))),
      ]));
    if (!mounted || selected == null) return;
    setState(() { _reason = selected; _other.clear(); _error = null; });
  }

  Future<void> _continueToDestination() async {
    if (_busy || _reason == null || _connection == null || (_reason == 'other' && _other.text.trim().isEmpty)) return;
    FocusScope.of(context).unfocus();
    setState(() { _busy = true; _error = null; });
    try {
      final response = await _client.post(Uri.parse('${widget.relayUrl}/erh_options'),
        headers: {'X-Demo-Participant': widget.participant, 'Content-Type': 'application/json'},
        body: jsonEncode(_assessmentInput()))
        .timeout(const Duration(seconds: 5));
      final result = jsonDecode(response.body) as Map<String, dynamic>;
      if (!mounted) return;
      if (response.statusCode != 200 || result['destinations'] is! List || (result['destinations'] as List).isEmpty) {
        setState(() => _error = result['error'] as String? ?? 'Destination options unavailable. No funding authorized.');
      } else {
        final entries = result['destinations'] as List;
        await Navigator.push<void>(context, MaterialPageRoute(builder: (_) => ErhDestinationScreen(
          relayUrl: widget.relayUrl, participant: widget.participant,
          assessment: _assessmentInput(), client: _client,
          destinations: entries.map((entry) => Map<String, dynamic>.from(entry as Map)).toList(),
        )));
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Destination options unavailable. No funding authorized. You may arrange your own transportation and seek reimbursement if eligible.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _connectionChip(String value, String label) => ChoiceChip(
    label: Text(label), selected: _connection == value,
    onSelected: _busy ? null : (_) => setState(() { _connection = value; _error = null; }));

  @override
  Widget build(BuildContext context) {
    return Scaffold(appBar: AppBar(title: const Text('Emergency Ride Home')),
      body: SingleChildScrollView(
          key: const ValueKey('erhEligibilityScroll'),
          padding: const EdgeInsets.all(20),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Emergency transportation request', style: TextStyle(fontSize: 23, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text('Select the reason for the disruption, not just its consequence. For police or medical emergencies, call 911.'),
            const SizedBox(height: 16),
            const Text('Select the applicable reason', style: TextStyle(fontWeight: FontWeight.bold)),
            OutlinedButton(onPressed: _busy ? null : _chooseReason,
              child: Text(_reason == null ? 'Choose a reason' : erhReasons[_reason]!, textAlign: TextAlign.center)),
            if (_reason == 'other') ...[
              // Leave room for the floating input label below the reason button.
              const SizedBox(height: 18),
              TextField(controller: _other, enabled: !_busy,
                maxLength: 300, maxLines: 3,
                onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
                decoration: const InputDecoration(labelText: 'Briefly describe the circumstances',
                  hintText: 'Do not include sensitive personal information.'),
                onChanged: (_) => setState(() { _error = null; })),
            ],
            const SizedBox(height: 16),
            const Text('Does the emergency affect a transit connection?', style: TextStyle(fontWeight: FontWeight.bold)),
            Wrap(spacing: 8, runSpacing: 4, children: [
              _connectionChip('none', 'No'), _connectionChip('planned', 'Planned connection'),
              _connectionChip('missed', 'Already missed'),
            ]),
            const SizedBox(height: 8),
            const Text('Select a connection option before choosing your destination. Eligibility is assessed after destination verification.', style: TextStyle(fontSize: 12)),
            const SizedBox(height: 16),
            FilledButton(onPressed: _busy || _reason == null || _connection == null || (_reason == 'other' && _other.text.trim().isEmpty) ? null : _continueToDestination,
              child: Text(_busy ? 'Loading destinations…' : 'Continue to destination')),
            if (_error != null) Padding(padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: const TextStyle(color: AppColors.emergency))),
          ]),
        ));
  }
}
