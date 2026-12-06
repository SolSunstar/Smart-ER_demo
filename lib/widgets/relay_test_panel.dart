import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

/// Temporary demo-only panel. The clock is not yet connected to BLE or ERH.
class RelayTestPanel extends StatefulWidget {
  final String participant;
  const RelayTestPanel({super.key, required this.participant});

  @override
  State<RelayTestPanel> createState() => _RelayTestPanelState();
}

class _RelayTestPanelState extends State<RelayTestPanel> {
  static const _url = String.fromEnvironment(
    'DEMO_RELAY_URL',
    defaultValue: 'http://127.0.0.1:8765',
  );
  final _client = http.Client();
  Timer? _timer;
  Map<String, dynamic>? _state;
  bool _online = false;
  bool _busy = false;

  Map<String, String> get _headers => {
    'X-Demo-Participant': widget.participant,
    'Content-Type': 'application/json',
  };

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
  }

  Future<void> _refresh() async {
    if (_busy || !mounted) return;
    _busy = true;
    try {
      final response = await _client
          .get(Uri.parse('$_url/state'), headers: _headers)
          .timeout(const Duration(seconds: 3));
      _apply(response);
    } catch (_) {
      if (mounted) setState(() => _online = false);
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  void _apply(http.Response response) {
    if (response.statusCode != 200) throw StateError('Relay rejected request');
    final state = jsonDecode(response.body) as Map<String, dynamic>;
    if (mounted) {
      setState(() {
        _state = state;
        _online = true;
      });
    }
  }

  Future<void> _command(String action) async {
    if (_busy || !_online || _state == null || !mounted) return;
    _busy = true;
    setState(() {});
    try {
      final response = await _client
          .post(
            Uri.parse('$_url/command'),
            headers: _headers,
            body: jsonEncode({
              'action': action,
              'tripToken': _state!['tripToken'],
              'revision': _state!['revision'],
            }),
          )
          .timeout(const Duration(seconds: 3));
      _apply(response);
    } catch (_) {
      if (mounted) setState(() => _online = false);
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _client.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final running = state?['running'] == true;
    final elapsed = state?['elapsedSeconds'] ?? 0;
    final participants = (state?['online'] as List?)?.join(', ') ?? 'None';
    final ready = _online && !_busy && state != null;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: Border.all(color: Colors.black26),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Demo relay test', style: TextStyle(fontWeight: FontWeight.bold)),
          Text(_online ? 'Connected — ${widget.participant}' : 'Relay offline — reconnecting'),
          if (state != null) ...[
            Text('Trip: ${state['tripToken']}'),
            Text('Online: $participants'),
            Text('Shared clock: $elapsed s${_online ? '' : ' (last known)'}'),
          ],
          if (widget.participant == 'D-001')
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: ready && !running ? () => _command('begin') : null,
                  child: const Text('Begin test'),
                ),
                OutlinedButton(
                  onPressed: ready && running ? () => _command('advance') : null,
                  child: const Text('+60 s'),
                ),
                OutlinedButton(
                  onPressed: ready ? () => _command('reset') : null,
                  child: const Text('Reset test'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
