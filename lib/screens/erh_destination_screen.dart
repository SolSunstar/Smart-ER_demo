import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../services/home_token.dart';
import '../theme.dart';
import 'erh_tracking_screen.dart';

String _destinationLabel(String name) => name == 'Other destination' ? 'Other Destination' : name;

class ErhDestinationScreen extends StatefulWidget {
  final String relayUrl;
  final String participant;
  final Map<String, dynamic> assessment;
  final List<Map<String, dynamic>> destinations;
  final http.Client client;

  const ErhDestinationScreen({super.key, required this.relayUrl,
    required this.participant, required this.assessment,
    required this.destinations, required this.client});

  @override
  State<ErhDestinationScreen> createState() => _ErhDestinationScreenState();
}

class _ErhDestinationScreenState extends State<ErhDestinationScreen> {
  final _address = TextEditingController();
  final _resultKey = GlobalKey();
  Map<String, dynamic>? _selected;
  Map<String, dynamic>? _result;
  String? _error;
  bool _busy = false;

  HomeToken? _homeToken;
  bool _loadingHome = false;

  bool get _needsAddress => _selected?['kind'] == 'other';
  bool get _isHome => _selected?['kind'] == 'home';

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  // A changed destination invalidates the old result. Home uses the protected
  // token read from the device; a free-text destination is not automatically verified.
  Future<void> _choose() async {
    final choice = await showDialog<Map<String, dynamic>>(
      context: context, builder: (context) => SimpleDialog(
        title: const Text('Select destination'), children: [
          for (final item in widget.destinations)
            SimpleDialogOption(onPressed: () => Navigator.pop(context, item),
              child: Padding(padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_destinationLabel(item['name'] as String), style: const TextStyle(fontWeight: FontWeight.bold)),
                  Text(item['detail'] as String, style: const TextStyle(fontSize: 12)),
                ]))),
        ]));
    if (!mounted || choice == null) return;
    setState(() {
      _selected = choice;
      _address.clear();
      _result = null;
      _error = null;
      _homeToken = null;
      _loadingHome = _isHome;
    });
    if (_isHome) {
      final token = await HomeToken.read(widget.participant);
      if (!mounted || !identical(_selected, choice)) return;
      setState(() { _homeToken = token; _loadingHome = false; });
    }
  }

  Map<String, dynamic> _requestInput() => {...widget.assessment,
    'destinationId': _selected!['id'],
    if (_needsAddress) 'destinationText': _address.text.trim(),
    if (_isHome && _homeToken != null) 'homeToken': _homeToken!.token};

  // Booking is a simulation. The relay rechecks the reason, destination, token
  // and fare cap; reopening a booking must not create another one.
  Future<void> _book() async {
    if (_busy || _result == null || _selected == null) return;
    final existing = _result!['existingBooking'] == true;
    final fare = _result!['fareQuote'];
    if (!existing && (_result!['level'] != 1 || fare is! Map || fare['withinCap'] != true)) return;
    setState(() { _busy = true; _error = null; });
    try {
      final response = await widget.client.post(Uri.parse('${widget.relayUrl}/${existing ? 'erh_tracking' : 'erh_book'}'),
        headers: {'X-Demo-Participant': widget.participant, 'Content-Type': 'application/json'},
        body: jsonEncode(existing ? {'tripToken': widget.assessment['tripToken']} : _requestInput()))
        .timeout(const Duration(seconds: 5));
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (!mounted) return;
      if (response.statusCode != 200 || data['simulationOnly'] != true ||
          data['bookingId'] is! String || data['fareCents'] is! int) {
        setState(() => _error = data['error'] as String? ?? 'Simulated dispatch unavailable.');
        return;
      }
      setState(() => _result = {..._result!, 'existingBooking': true});
      await Navigator.push<void>(context, MaterialPageRoute(builder: (_) => ErhTrackingScreen(
        relayUrl: widget.relayUrl, participant: widget.participant,
        tripToken: widget.assessment['tripToken'] as String, client: widget.client, initial: data)));
    } catch (_) {
      if (mounted) setState(() => _error = 'Simulated dispatch unavailable. Retry safely; no real ride is booked.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // Submit the selected destination and original reason together. Do not send
  // a UI-selected eligibility level: the relay computes the combined result.
  Future<void> _verify() async {
    if (_busy || _loadingHome || _selected == null || (_needsAddress && _address.text.trim().isEmpty)) return;
    FocusScope.of(context).unfocus();
    setState(() { _busy = true; _result = null; _error = null; });
    try {
      final response = await widget.client.post(Uri.parse('${widget.relayUrl}/erh_destination'),
        headers: {'X-Demo-Participant': widget.participant, 'Content-Type': 'application/json'},
        body: jsonEncode(_requestInput()))
        .timeout(const Duration(seconds: 5));
      final result = jsonDecode(response.body) as Map<String, dynamic>;
      if (!mounted) return;
      if (response.statusCode != 200 || ![1, 2, 3].contains(result['level'])) {
        setState(() => _error = result['error'] as String? ?? 'Destination could not be verified.');
      } else {
        setState(() => _result = result);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !identical(_result, result)) return;
          final target = _resultKey.currentContext;
          if (target != null) {
            Scrollable.ensureVisible(target, alignment: 0.35,
              duration: const Duration(milliseconds: 300));
          }
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'Destination service unavailable. No funding authorized.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Emergency destination')),
    body: LayoutBuilder(builder: (context, constraints) => SingleChildScrollView(
      key: const ValueKey('erhDestinationScroll'),
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + (_result == null ? 0.0 : constraints.maxHeight * 0.5)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Where do you need to go?', style: TextStyle(fontSize: 23, fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        const Text('Choose a destination connected to your emergency commute. Your eligibility will be assessed together with the destination. A listed station is not a guarantee of funding or train availability.'),
        const SizedBox(height: 16),
        OutlinedButton(onPressed: _busy || _loadingHome ? null : _choose,
          child: Text(_destinationLabel(_selected?['name'] as String? ?? 'Choose Destination'))),
        if (_selected != null) Text(_selected!['detail'] as String),
        if (_isHome) ...[
          const SizedBox(height: 18),
          Text(_loadingHome ? 'Reading registered Home Token…' :
            _homeToken?.label ?? 'No registered Home Token available.',
            style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text('Your registered home destination is read-only. To change it, email Smart Commute staff and provide proof of your new address through their secure process.'),
          const SizedBox(height: 8),
          const Text('Fictional registration for this demo. A missing or invalid token may require manual review.'),
        ],
        if (_needsAddress) ...[
          const SizedBox(height: 18),
          TextField(controller: _address, enabled: !_busy, maxLength: 200, maxLines: 2,
            onTapOutside: (_) => FocusManager.instance.primaryFocus?.unfocus(),
            decoration: const InputDecoration(labelText: 'Destination address',
              hintText: 'Use fictional information for the demo.'),
            onChanged: (_) => setState(() { _result = null; _error = null; })),
        ],
        const SizedBox(height: 16),
        FilledButton(onPressed: _busy || _loadingHome || _selected == null || (_needsAddress && _address.text.trim().isEmpty) ? null : _verify,
          child: Text(_busy ? 'Assessing Request…' : 'Verify Destination and Check Eligibility')),
        if (_error != null && _result == null) Text(_error!),
        if (_result != null) ...[
          const SizedBox(height: 16),
          Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
            crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(_result!['level'] == 1 ? 'Level 1 — Preliminary authorization' :
                _result!['level'] == 2 ? 'Level 2 — Manual review required' : 'Level 3 — Ineligible',
                key: _resultKey, style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold,
                  color: _result!['level'] == 1 ? AppColors.green : AppColors.emergency)),
              const SizedBox(height: 12),
              Text(_result!['homeVerified'] == true ? 'Home Token verified' :
                _result!['stationVerified'] == true ? 'Verified GO station' :
                _result!['destinationVerified'] == true ? 'Scheduled destination verified' : 'Destination needs review',
                style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(_result!['message'] as String),
              const SizedBox(height: 12),
              Text(_result!['eligibilityMessage'] as String),
              const SizedBox(height: 8),
              Text(_result!['level'] == 1 ? 'Funding is not real; review the demo fare before simulated dispatch.' :
                _result!['level'] == 2 ? 'Arrange and pay for your own transportation. Retain receipts and use Smart Commute’s existing ERH reimbursement process if eligible. Approval is not guaranteed.' :
                'Arrange self-funded transportation.'),
              if (_result!['fareQuote'] is Map) ...[
                const SizedBox(height: 12),
                Text('Estimated demo fare: ${demoFare(_result!['fareQuote']['fareCents'] as int)}',
                  style: const TextStyle(fontWeight: FontWeight.bold)),
                Text('Demo funding cap: ${demoFare(_result!['fareQuote']['capCents'] as int)}'),
              ],
              if (_result!['existingBooking'] == true || (_result!['level'] == 1 &&
                  _result!['fareQuote'] is Map && _result!['fareQuote']['withinCap'] == true)) ...[
                const SizedBox(height: 12),
                FilledButton(onPressed: _busy ? null : _book,
                  child: Text(_result!['existingBooking'] == true ? 'View Simulated Ride' : 'Request Emergency Ride Home')),
              ],
              const SizedBox(height: 12),
              if (_error != null) Text(_error!),
              const Text('Demo only. No ride booked, payment made or claim submitted.'),
            ]))),
        ],
      ]),
    )),
  );
}
