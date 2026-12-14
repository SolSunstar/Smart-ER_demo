import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../data/demo_journey.dart';
import '../data/commute_impact.dart';
import '../data/ride_completion.dart';
import '../handshake_server.dart';
import '../services/ble_handshake_service.dart';
import '../services/chat.dart';
import '../services/commute_notifications.dart';
import '../services/proximity_service.dart';
import '../theme.dart';
import '../widgets/commute_impact_summary.dart';
import '../widgets/completion_countdown.dart';
import '../widgets/journey_map.dart';
import '../widgets/handshake_confirmation_overlay.dart';
import 'chat_screen.dart';
import 'emergency_ride_screen.dart';

/// Shared carpool simulation. The relay owns journey progress; each phone
/// performs its own real BLE confirmation and reports it independently.
class RideScreen extends StatefulWidget {
  final String role;
  final http.Client? client;
  const RideScreen({super.key, required this.role, this.client});

  @override
  State<RideScreen> createState() => _RideScreenState();
}

class _RideScreenState extends State<RideScreen> {
  static const _url = String.fromEnvironment('DEMO_RELAY_URL',
    defaultValue: 'http://127.0.0.1:8765');
  late final _client = widget.client ?? http.Client();
  // The APK, native notification service and relay must agree on the state schema.
  // Reject an older relay rather than applying incompatible cancellation data.
  static const _relayProtocol = 'phase7-demo-v1';
  bool _relayMismatch = false;
  final Map<String, ChatThread> _chats = {};
  final Map<String, String> _chatSignatures = {};
  int _messageCounter = 0;
  final _handshakeSubmission = DemoHandshakeSubmission();
  Timer? _pollTimer;
  Map<String, dynamic>? _state;
  bool _online = false;
  bool _busy = false;
  String? _error;
  final Set<String> _pending = {};
  BLEHandshakeService? _ble;
  StreamSubscription<ProximityEvent>? _bleSub;
  String? _bleTrip;
  Future<void> _bleWork = Future<void>.value();
  bool _closed = false;
  bool _returningHome = false;
  // Deduplicate server submissions and intermediate driver notices across screens.
  static final Set<String> _reportedCompletions = {};
  static final Set<String> _reportedCancellations = {};
  static final Set<String> _shownDriverCompletions = {};
  static final Set<String> _finishedDriverTrips = {};
  final Set<String> _shownRiderCompletions = {};
  bool _driverFinalQueued = false;
  final List<RideCompletion?> _completionQueue = [];
  bool _completionShowing = false;
  Timer? _completionWatchdog;
  DialogRoute<void>? _completionRoute;

  bool get isRider => widget.role == 'Rider';
  String get participant => isRider ? DemoRideRoster.localRiderToken : DemoRideRoster.driverToken;
  String? get trip => _state?['tripToken'] as String?;
  int get stage => _state?['stage'] as int? ?? 0;
  int get remaining => _state?['remainingSeconds'] as int? ?? 0;
  int get vehicleRemaining => _state?['vehicleRemaining'] as int? ?? 0;
  int get vehicleDuration => _state?['vehicleDuration'] as int? ?? 0;
  String? get eligible => _online ? (_state?['eligibleRider'] as String?) : null;
  Map<String, dynamic> rider(String token) =>
      ((_state?['riders'] as Map?)?[token] as Map?)?.cast<String, dynamic>() ?? {};
  String status(String token) => rider(token)['status'] as String? ?? 'waiting';
  List<int> get routeStops => (_state?['routeStops'] as List?)?.cast<int>() ?? [0, 1, 2, 3, 4];
  bool get ready => _online && !_busy && _state != null;
  bool get onboard => isRider && status(participant) == 'onboard';
  bool get completed => isRider ? status(participant) == 'completed' : stage == 5;
  bool get driverCancelled => !isRider && _state?['driverCancellation'] != null;
  bool get recoveryArchived => _state?['recoveryArchived'] == true;
  // Do not reveal a driver cancellation before the rider records their own
  // participation decision. The relay enforces this independently of the UI.
  bool get participationPending => isRider && _state != null &&
    (_state!['participationPending'] == true ||
      (status(participant) == 'waiting' && rider(participant)['riderConfirmed'] != true));
  bool get riderDriverCancelled => isRider && !participationPending &&
    rider(participant)['riderConfirmed'] == true && status(participant) == 'driver_cancelled';
  List<String> get recoveryPending => (_state?['recoveryPendingRiders'] as List?)?.cast<String>() ?? [];
  bool get canCancelCommute => !isRider && stage < 5 && recoveryPending.isEmpty &&
    DemoRideRoster.riderNames.keys.any((token) => ['waiting', 'onboard'].contains(status(token)));
  bool get allPickupsCancelled => !isRider && RideCompletion.allPickupsCancelled(
    _state ?? {}, riderTokens: DemoRideRoster.riderNames.keys);
  Map<String, String> get _headers => {
    'X-Demo-Participant': participant, 'Content-Type': 'application/json',
  };

  @override
  void initState() {
    super.initState();
    _refresh();
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) => _refresh());
  }

  // Apply an authoritative relay snapshot, not a prediction from this phone.
  // Reset trip-scoped UI state when a new token arrives; then synchronize BLE,
  // messages, completion notices and submission reporting.
  void _apply(Map<String, dynamic> state) {
    if (!mounted || _closed || _returningHome) return;
    // Never display cancellation/ERH from an older or contradictory relay.
    final local = (state['riders'] as Map?)?[participant] as Map?;
    if (state['relayProtocol'] != _relayProtocol ||
        (isRider && (state['participationPending'] is! bool || local == null ||
          (local['status'] == 'driver_cancelled' && local['riderConfirmed'] != true)))) {
      setState(() { _relayMismatch = true; _online = false; _state = null; });
      _pending.clear();
      _bleTrip = null;
      _bleWork = _bleWork.then((_) => _stopBle());
      return;
    }
    final changed = trip != state['tripToken'];
    if (changed) {
      _pending.clear();
      _chatSignatures.clear();
      _completionQueue.clear();
      _shownRiderCompletions.clear();
      _driverFinalQueued = false;
      _dismissCompletion();
    }
    setState(() { _state = state; _online = true; _relayMismatch = false; });
    _syncChats();
    _ensureBle();
    final currentTrip = trip;
    if (driverCancelled && currentTrip != null && _reportedCancellations.add(currentTrip)) {
      unawaited(DemoCancellationSubmission.submitOnce(tripToken: currentTrip, relayUrl: _url)
        .then((result) => debugPrint('SERVER: Driver cancellation: $result')));
    }
    _syncCompletions(state);
  }

  // Completed rides are independent. Deduplicate both display and reporting
  // so repeated polling cannot reopen a popup or submit the same event again.
  void _syncCompletions(Map<String, dynamic> state) {
    final records = RideCompletion.fromState(state, riderTokens: isRider
      ? [participant] : DemoRideRoster.riderNames.keys);
    final alreadyAcknowledged = state['completionAcknowledged'] == true;
    for (final record in records) {
      final key = '${record.key}:$participant';
      final shown = isRider ? _shownRiderCompletions : _shownDriverCompletions;
      if (shown.add(key) && !alreadyAcknowledged) _completionQueue.add(record);
      // Reporting is independent of whether the UI has already shown a notice.
      if (_reportedCompletions.add(key)) {
        unawaited(DemoCompletionSubmission.submitOnce(completion: record,
          participant: participant, relayUrl: _url).then((result) {
            debugPrint('SERVER: Ride completion ${record.riderToken} ($participant): $result');
          }));
      }
    }
    // Provide a final driver exit even when all passenger notices were shown
    // earlier. The relay resets after the final completion acknowledgements.
    if (!isRider && stage == 5 && !_driverFinalQueued &&
        !_finishedDriverTrips.contains(trip) && !alreadyAcknowledged) {
      _driverFinalQueued = true;
      if (_completionQueue.isEmpty || driverCancelled) _completionQueue.add(null);
    }
    if (_completionQueue.isNotEmpty && !_completionShowing) {
      unawaited(_showNextCompletion());
    }
  }

  String _durationLabel(int seconds) => '${seconds ~/ 60} min ${seconds % 60} sec';

  void _dismissCompletion() {
    _completionWatchdog?.cancel();
    _completionWatchdog = null;
    final route = _completionRoute;
    final navigator = route?.navigator;
    if (route == null || navigator == null || !route.isActive) return;
    if (route.isCurrent) {
      navigator.pop<void>();
    } else {
      navigator.removeRoute(route);
    }
  }

  // Display one completion at a time. A final notice returns to the menu; an
  // intermediate driver notice resumes navigation. The relay owns auto-reset.
  Future<void> _showNextCompletion() async {
    if (!mounted || _closed || _completionShowing || _completionQueue.isEmpty) return;
    _completionShowing = true;
    final expectedTrip = trip;
    final record = _completionQueue.removeAt(0);
    final impact = record == null ? null : CommuteImpact.fromCompletion(record, _state ?? {});
    final rideRoute = ModalRoute.of(context);
    final navigator = Navigator.of(context, rootNavigator: true);
    final finalStop = !isRider && stage == 5 && _completionQueue.isEmpty;
    final returnHome = isRider || finalStop;
    final noPickups = finalStop && allPickupsCancelled;
    final cancelled = finalStop && driverCancelled;
    final totalImpact = finalStop ? CommuteImpactTotal.fromState(_state ?? {}) : null;
    late final DialogRoute<void> route;
    route = DialogRoute<void>(context: context, barrierDismissible: false,
      builder: (dialogContext) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(cancelled ? 'Commute cancelled' : noPickups ? 'All riders cancelled' : isRider ? 'Ride complete' : finalStop || record == null
            ? 'Commute complete' : 'Passenger ride complete'),
          content: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (record != null) ...[
                if (!isRider) Text('${DemoRideRoster.riderNames[record.riderToken]} has reached their destination.'),
                if (isRider) const Text('You have reached your destination.'),
                const SizedBox(height: 8),
                Text('Simulated ride duration: ${_durationLabel(record.elapsedSeconds)}'),
              ],
              if (noPickups) const Text('No pickups needed. All scheduled riders have cancelled their pickups.'),
              if (cancelled) const Text('Cancellation sent to the relay. Remaining pickups and drop-offs are cancelled. Recovery options remain available to affected riders.'),
              if (finalStop && !noPickups && !cancelled) const Text('Your commute is complete.'),
              if (!isRider && !finalStop) const Text('Navigation will resume automatically.'),
              if (finalStop && totalImpact != null) ...[
                const SizedBox(height: 12),
                CommuteImpactTotalSummary(total: totalImpact),
              ] else if (record != null && !finalStop) ...[
                const SizedBox(height: 12),
                if (impact != null) CommuteImpactSummary(impact: impact)
                else const Text('Trip impact estimate unavailable.'),
              ] else if (finalStop && record != null)
                const Text('Total commute impact estimate unavailable.'),
            ],
          )),
          actions: [CompletionCountdown(returnHome: returnHome, onEnd: () {
            if (identical(_completionRoute, route)) _dismissCompletion();
          })],
        ),
      ),
    );
    _completionRoute = route;
    debugPrint('Completion popup opened: $participant, returnHome=$returnHome');
    final finished = navigator.push<void>(route);
    // Fallback if the footer cannot mount or its countdown is interrupted.
    _completionWatchdog = Timer(const Duration(seconds: 11), () {
      if (identical(_completionRoute, route)) _dismissCompletion();
    });
    await finished;
    _completionWatchdog?.cancel();
    _completionWatchdog = null;
    _completionRoute = null;
    _completionShowing = false;
    if (!mounted || _closed) return;
    if (returnHome) {
      // Do not reset from a phone. Each phone acknowledges its own notice;
      // the relay alone decides when the next demo is safe to start.
      _returningHome = true;
      _pollTimer?.cancel();
      if (expectedTrip != null && trip == expectedTrip) {
        if (!isRider) _finishedDriverTrips.add(expectedTrip);
        try {
          final result = await _post('completion_ack', {'tripToken': expectedTrip});
          debugPrint('Demo completion acknowledgement: $participant (${result.statusCode})');
        } catch (_) {
          debugPrint('Demo completion acknowledgement unavailable: $participant');
        }
      }
      if (!mounted || _closed) return;
      debugPrint('Completion popup closed: returning to main menu');
      navigator.popUntil((route) => route.isFirst);
      return;
    }
    if (trip == expectedTrip) {
      if (rideRoute != null && rideRoute.isActive) {
        debugPrint('Completion popup closed: returning to navigation');
        navigator.popUntil((route) => route == rideRoute);
      }
    }
    if (_completionQueue.isNotEmpty) unawaited(_showNextCompletion());
  }

  // Serialize lifecycle changes so reset never leaves two radio services active.
  // Serialize BLE startup and shutdown so a previous trip cannot keep scanning
  // or advertising while the next trip begins. Only the eligible rider may connect.
  void _ensureBle() {
    final currentTrip = trip;
    if (currentTrip == null) return;
    final shouldRun = stage != 5 && (!isRider ||
      (eligible == participant && status(participant) == 'waiting'));
    if (_bleTrip == currentTrip || !shouldRun) {
      if (_bleTrip != null && (_bleTrip != currentTrip || !shouldRun)) {
        _bleTrip = null;
        _bleWork = _bleWork.then((_) => _stopBle());
      }
      return;
    }
    _bleTrip = currentTrip;
    _bleWork = _bleWork.then((_) async {
      await _stopBle();
      if (_closed || trip != currentTrip || _bleTrip != currentTrip) return;
      final service = BLEHandshakeService(role: widget.role, tripToken: currentTrip,
        eligibleRider: () => !_closed && trip == currentTrip ? eligible : null);
      _ble = service;
      _bleSub = service.events.listen((event) {
        if (_closed || trip != currentTrip || event.status != ProximityStatus.connected) return;
        final token = event.riderToken;
        if (token == null || (isRider && token != participant)) return;
        _pending.add(token);
        _refresh();
      });
      await service.start();
    }).catchError((Object error) { debugPrint('BLE lifecycle error: $error'); });
  }

  Future<void> _stopBle() async {
    final sub = _bleSub;
    final service = _ble;
    _bleSub = null;
    _ble = null;
    await sub?.cancel();
    await service?.stop();
  }

  Future<http.Response> _post(String path, Map<String, dynamic> body) =>
    _client.post(Uri.parse('$_url/$path'), headers: _headers, body: jsonEncode(body))
      .timeout(const Duration(seconds: 3));

  // Polling also flushes locally completed BLE reports. Keep an unacknowledged
  // report pending on transient network failure; the relay deduplicates retries.
  Future<void> _refresh() async {
    if (_busy || _closed || _returningHome) return;
    _busy = true;
    try {
      final response = await _client.get(Uri.parse('$_url/state'), headers: _headers)
        .timeout(const Duration(seconds: 3));
      if (response.statusCode != 200) throw StateError('Relay unavailable');
      _apply(jsonDecode(response.body) as Map<String, dynamic>);
      final currentTrip = trip;
      for (final token in _pending.toList()) {
        if (_closed || currentTrip == null || currentTrip != trip) break;
        final result = await _post('pickup', {'tripToken': currentTrip, 'riderToken': token});
        if (result.statusCode == 200) {
          _pending.remove(token);
          _apply(jsonDecode(result.body) as Map<String, dynamic>);
          _handshakeSubmission.submitOnce(reportedBy: isRider ? 'rider' : 'driver',
            riderToken: token, tripToken: currentTrip).then((code) {
              debugPrint(code == null ? 'SERVER: Handshake submission failed for $token'
                : 'SERVER: Handshake received for $token ($code)');
            });
        } else if (result.statusCode == 409 || result.statusCode == 403) {
          _pending.remove(token);
          debugPrint('Relay rejected pickup for $token: ${result.statusCode}');
        } else {
          throw StateError('Relay pickup report unavailable');
        }
      }
    } catch (_) {
      if (mounted && !_closed) setState(() => _online = false);
    } finally {
      _busy = false;
      if (mounted && !_closed) setState(() {});
    }
  }

  // Guard against race conditions between an action and the next poll. The
  // relay checks the trip token/revision again; participation is per rider.
  Future<void> _command(String action, {String? riderToken, String? cancellationReason}) async {
    if (!_online || _state == null || _closed) return;
    final expectedTrip = trip;
    final expectedRevision = _state!['revision'];
    for (var i = 0; _busy && i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (_closed || !mounted) return;
    }
    // A rider's response is independent of unrelated journey revisions, but
    // must still belong to the current trip and an available pickup.
    final independentConfirmation = action == 'confirm_rider' && isRider;
    final independentCancellation = action == 'cancel_rider' && isRider;
    final independentResponse = independentConfirmation || independentCancellation ||
      (action == 'cancel_commute' && !isRider);
    if (_busy || !_online || trip != expectedTrip ||
        (!independentResponse && _state?['revision'] != expectedRevision)) {
      if (mounted && !_closed) setState(() => _error = 'Trip updated. Please try again.');
      return;
    }
    if (independentConfirmation) {
      final record = rider(participant);
      if (record['status'] != 'waiting' ||
          (stage != 0 && record['confirmationRequested'] != true)) {
        setState(() => _error = 'Pickup confirmation is no longer available.');
        return;
      }
      if (record['riderConfirmed'] == true) {
        setState(() => _error = null);
        return;
      }
    }
    if (independentCancellation) {
      final record = rider(participant);
      if (record['status'] == 'cancelled') {
        setState(() => _error = null);
        return;
      }
      if (record['status'] != 'waiting' ||
          (record['reports'] as List?)?.isNotEmpty == true) {
        setState(() => _error = 'Pickup cancellation is no longer available.');
        return;
      }
    }
    _busy = true;
    setState(() => _error = null);
    try {
      final response = await _post('command', {'action': action,
        'tripToken': trip, 'revision': _state!['revision'],
        'riderToken': ?riderToken, 'cancellationReason': ?cancellationReason});
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      if (response.statusCode == 200) {
        _apply(data);
      } else if (mounted && !_closed) {
        setState(() => _error = data['error'] as String? ?? 'Action unavailable');
      }
    } catch (_) {
      if (mounted && !_closed) setState(() => _online = false);
    } finally {
      _busy = false;
      if (mounted && !_closed) setState(() {});
    }
  }

  @override
  void dispose() {
    _closed = true;
    _pollTimer?.cancel();
    _completionWatchdog?.cancel();
    _completionQueue.clear();
    _client.close();
    _bleTrip = null;
    _bleWork = _bleWork.then((_) => _stopBle());
    for (final thread in _chats.values) { thread.dispose(); }
    super.dispose();
  }

  List<Map<String, dynamic>> get _messages =>
      ((_state?['messages'] as List?) ?? []).map((m) => (m as Map).cast<String, dynamic>()).toList();

  ChatThread _thread(String token) => _chats.putIfAbsent(token, ChatThread.new);

  void _syncChats() {
    final partners = isRider ? [DemoRideRoster.driverToken] : DemoRideRoster.riderNames.keys;
    for (final token in partners) {
      final messages = _messages.where((m) => m['from'] == token || m['to'] == token).toList();
      final signature = messages.map((m) => m['id']).join(',');
      if (_chatSignatures[token] == signature) continue;
      _chatSignatures[token] = signature;
      _thread(token).replaceMessages(messages.map((m) => ChatMessage(
        m['from'] as String, m['text'] as String, mine: m['from'] == participant)).toList());
    }
  }

  Future<bool> _sendMessage(String token, String text, String? expectedTrip) async {
    if (_closed || !_online || trip == null || trip != expectedTrip) return false;
    final id = '${DateTime.now().microsecondsSinceEpoch}-${_messageCounter++}';
    final body = {'tripToken': expectedTrip, 'to': token, 'text': text, 'messageId': id};
    // Retry an uncertain network failure with the same ID, not a duplicate message.
    for (var attempt = 0; attempt < 2; attempt++) {
      if (_closed || trip != expectedTrip) return false;
      try {
        final response = await _post('message', body);
        if (response.statusCode == 200) {
          _refresh();
          return true;
        }
        return false;
      } catch (_) {
        if (attempt == 1) return false;
      }
    }
    return false;
  }

  Future<void> _quickMessage(String token, String text) async {
    final sent = await _sendMessage(token, text, trip);
    if (!mounted || _closed) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(sent ? 'Message sent' : 'Message not confirmed. Try again.')));
  }

  void _openConversation(String token) {
    final expectedTrip = trip;
    if (expectedTrip == null) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => ChatScreen(
      thread: _thread(token),
      partnerName: token == DemoRideRoster.driverToken ? 'Alex M.' : DemoRideRoster.riderNames[token]!,
      quickReplies: isRider ? const ['I am at the pickup spot']
          : const ['On my way.', 'I am running late.'],
      sendRemote: (text) => _sendMessage(token, text, expectedTrip),
    )));
  }

  Future<void> _openChat() async {
    if (isRider) {
      _openConversation(DemoRideRoster.driverToken);
      return;
    }
    final token = await showDialog<String>(context: context, builder: (context) => SimpleDialog(
      title: const Text('Choose passenger'), children: [
        for (final entry in DemoRideRoster.riderNames.entries)
          SimpleDialogOption(onPressed: () => Navigator.pop(context, entry.key), child: Text(entry.value)),
      ],
    ));
    if (mounted && token != null) _openConversation(token);
  }

  Future<void> _cancelPickup() async {
    final expectedTrip = trip;
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Cancel pickup?'),
      content: const Text('You are about to cancel your scheduled pickup. A voluntary cancellation does not automatically qualify for Emergency Ride Home.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Go Back')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Confirm Ride Cancellation')),
      ],
    ));
    if (!mounted || confirmed != true) return;
    if (expectedTrip == null || trip != expectedTrip) {
      setState(() => _error = 'Trip updated. Please try again.');
      return;
    }
    await _command('cancel_rider');
  }

  // Driver emergencies can end the commute immediately. Completed passengers
  // remain completed, and unanswered riders retain their confirmation prompt.
  Future<void> _cancelCommute() async {
    final expectedTrip = trip;
    final hasOnboard = DemoRideRoster.riderNames.keys.any((token) => status(token) == 'onboard');
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Cancel scheduled commute?'),
      content: Text(hasOnboard
        ? 'Park safely before ending an active ride. All affected passengers will be notified, and recovery options will be available. Completed rides will not be changed.'
        : 'Confirmed passengers will be notified of the cancellation. Unanswered passengers must confirm whether they intended to attend before seeing recovery options.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Go Back')),
        FilledButton(style: FilledButton.styleFrom(backgroundColor: AppColors.emergency),
          onPressed: () => Navigator.pop(context, true), child: const Text('Cancel Commute')),
      ],
    ));
    if (!mounted || confirmed != true) return;
    if (expectedTrip == null || trip != expectedTrip || !canCancelCommute) {
      setState(() => _error = 'Trip updated. Please try again.');
      return;
    }
    final reason = await _chooseDriverReason('Select commute cancellation reason');
    if (!mounted || reason == null) return;
    if (trip != expectedTrip || !canCancelCommute) {
      setState(() => _error = 'Trip updated. Please try again.');
      return;
    }
    await _command('cancel_commute', cancellationReason: reason);
  }

  Future<String?> _chooseDriverReason(String title) => showDialog<String>(
    context: context, builder: (context) => SimpleDialog(title: Text(title), children: [
      const Padding(padding: EdgeInsets.all(16), child: Text('Select the applicable reason. The declaration is used for eligibility review, not included in rider alerts or external reports.')),
      for (final entry in driverCancellationReasons.entries)
        SimpleDialogOption(onPressed: () => Navigator.pop(context, entry.key),
          child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(entry.value))),
      SimpleDialogOption(onPressed: () => Navigator.pop(context), child: const Text('Go Back')),
    ]));

  Future<void> _unablePickup(String token) async {
    final expectedTrip = trip;
    final reason = await _chooseDriverReason('Unable to pick up ${DemoRideRoster.riderNames[token]}');
    if (!mounted || reason == null || expectedTrip == null || trip != expectedTrip) return;
    await _command('unable_pickup', riderToken: token, cancellationReason: reason);
  }

  // The rider opens ERH only for the current affected trip. Eligibility and
  // destination/fare authorization are evaluated by the relay, not this screen.
  Future<void> _openErh() async {
    final expectedTrip = trip;
    if (!isRider || expectedTrip == null || !_online || participationPending ||
        _relayMismatch || (!onboard && rider(participant)['erAvailable'] != true)) {
      return;
    }
    await requestEmergencyRide(context, relayUrl: _url, participant: participant, tripToken: expectedTrip);
  }

  Future<void> _resetDemo() async {
    if (recoveryPending.isNotEmpty || driverCancelled) {
      final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
        title: const Text('Reset all phones?'),
        content: const Text('This will clear the riders’ previous recovery options. Only continue when the demonstration is ready to restart.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Go Back')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Reset All Phones')),
        ],
      ));
      if (!mounted || confirmed != true) return;
    }
    await _command('reset');
  }

  Future<void> _finishRecovery() async {
    final expectedTrip = trip;
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Finish recovery?'),
      content: const Text('Close the previous ride’s recovery screen and join the next demonstration?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Go Back')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Ready For Next Demo')),
      ],
    ));
    if (!mounted || confirmed != true || expectedTrip != trip) return;
    await _command('release_recovery');
  }

  Widget _latestMessage() {
    final incoming = _messages.where((m) => m['to'] == participant).toList();
    if (incoming.isEmpty) return const SizedBox.shrink();
    final m = incoming.last;
    final sender = m['from'] as String;
    final name = sender == DemoRideRoster.driverToken ? 'Alex M.' : DemoRideRoster.riderNames[sender] ?? 'Passenger';
    return _panel([
      Text('Message from $name', style: const TextStyle(fontWeight: FontWeight.bold)),
      Text(m['text'] as String),
      if (!recoveryArchived) TextButton(onPressed: () => _openConversation(sender), child: const Text('Open Messages')),
      if (!isRider && !driverCancelled && status(sender) == 'waiting') ...[
        OutlinedButton(onPressed: ready ? () => _quickMessage(sender, 'Yes, I am on my way.') : null,
          child: const Text('Yes, on my way')),
        OutlinedButton(onPressed: ready ? () => _command('running_late', riderToken: sender) : null,
          child: const Text('I am running late')),
      ],
      if (!isRider && !driverCancelled && (status(sender) == 'waiting' || status(sender) == 'missed'))
        OutlinedButton(onPressed: ready ? () => _unablePickup(sender) : null,
          child: const Text('Unable to pick you up')),
    ]);
  }

  Widget _panel(List<Widget> children) => Card(child: Padding(
    padding: const EdgeInsets.all(16), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: children,
    ),
  ));

  Widget _driverPanel() {
    final canSkip = stage >= 1 && stage <= 4 && (stage >= 3 || remaining > 10);
    final target = stage >= 1 && stage <= 4 ? DemoJourney.names[stage] : '';
    return _panel([
      Text(driverCancelled ? 'Commute cancelled' : stage == 0 ? 'Upcoming carpool' : allPickupsCancelled ? 'All riders cancelled' : stage == 5 ? 'Commute complete' : 'Next stop',
        style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold)),
      if (allPickupsCancelled) const Text('No pickups needed.'),
      if (driverCancelled) const Text('Cancellation sent. Your demo will reset after this notice; affected riders keep their recovery options.'),
      if (target.isNotEmpty) ...[
        Text(target, style: const TextStyle(fontSize: 17)),
        Text(stage <= 2 && remaining <= 5 ? (eligible == null ? 'Awaiting rider confirmation' : 'Awaiting Bluetooth pickup') : 'ETA: ${DemoJourney.eta(remaining)}'),
      ],
      const SizedBox(height: 10),
      for (final entry in DemoRideRoster.riderNames.entries)
        Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Row(children: [
          Icon(status(entry.key) == 'waiting' ? Icons.person : Icons.check_circle,
            color: status(entry.key) == 'waiting' ? AppColors.bluetooth :
              (['missed', 'cancelled', 'driver_cancelled'].contains(status(entry.key))) ? AppColors.emergency : AppColors.green),
          const SizedBox(width: 8),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(entry.value, style: const TextStyle(fontWeight: FontWeight.bold)),
            Text('${DemoJourney.names[DemoJourney.pickup(entry.key)]} → ${DemoJourney.names[DemoJourney.dropoff(entry.key)]}',
              style: const TextStyle(fontSize: 12)),
          ])),
          const SizedBox(width: 6),
          Text(status(entry.key) == 'onboard' ? 'Onboard' : status(entry.key) == 'completed' ? 'Completed'
            : status(entry.key) == 'driver_cancelled' ? 'Driver cancelled' : status(entry.key) == 'missed' ? 'Missed' : status(entry.key) == 'cancelled' ? 'Cancelled'
            : rider(entry.key)['riderConfirmed'] == true ? 'Rider confirmed' : 'Awaiting response', style: const TextStyle(fontSize: 12)),
        ])),
      if (stage == 0) ...[
        const Text('Starting from IKEA Vaughan. Beginning your commute asks unanswered riders to confirm their pickup. Confirmed riders receive departure updates.'),
        if (recoveryPending.isNotEmpty) const Text('Waiting for riders to finish recovery from the previous commute before starting another demo.'),
        FilledButton(onPressed: ready && recoveryPending.isEmpty ? () => _command('begin') : null, child: const Text('Begin Commute and Request Confirmations')),
      ],
      if (canCancelCommute) OutlinedButton(
        style: OutlinedButton.styleFrom(foregroundColor: AppColors.emergency),
        onPressed: ready ? _cancelCommute : null, child: const Text('Cancel Commute')),
      if (stage == 5 && _state?['autoResetPending'] == true)
        const Text('The demo will reset automatically after the completion notices.'),
      if (stage == 5) FilledButton(onPressed: () => Navigator.pop(context), child: const Text('End Ride')),
      if (stage >= 1 && stage <= 4) ...[
        const Divider(),
        const Text('Demo controls', style: TextStyle(fontSize: 12)),
        // One shortcut leaves time for the arrival notification before BLE pickup is enabled.
        FilledButton(onPressed: ready && canSkip ? () => _command(stage <= 2 ? 'skip_next_pickup' : 'skip') : null,
          child: Text(stage <= 2 ? 'Skip to Next Pick Up' : 'Skip to Next Drop-Off')),
        if (stage <= 2 && remaining <= 5)
          OutlinedButton(onPressed: ready ? () => _command('miss_pickup') : null,
            child: const Text('Simulate Missed Pickup')),
        OutlinedButton(onPressed: ready && remaining > 5 && _state?['delayAvailable'] == true ? () => _command('delay') : null,
          child: const Text('Simulate Traffic Delay +2 Min')),
      ],
      OutlinedButton(onPressed: ready ? _resetDemo : null,
        child: const Text('Reset Demo')),
      if (_error != null) Text(_error!, style: const TextStyle(color: AppColors.emergency)),
    ]);
  }

  // Render the rider’s individual state, including waiting, pickup, onboard,
  // completed and recovery views. Never substitute the driver’s whole route.
  Widget _riderPanel() {
    if (participationPending) {
      return _panel([
        const Text('Confirm your scheduled pickup', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Text('Pickup: ${DemoJourney.names[DemoJourney.pickup(participant)]}'),
        const Text('Are you planning to be at your scheduled carpool pickup?'),
        FilledButton(onPressed: ready ? () => _command('confirm_rider') : null, child: const Text("Yes, I'll Be There")),
        OutlinedButton(onPressed: ready ? _cancelPickup : null, child: const Text('No, Cancel Pickup')),
        if (_error != null) Text(_error!, style: const TextStyle(color: AppColors.emergency)),
      ]);
    }
    final record = rider(participant);
    final current = status(participant);
    final pickup = DemoJourney.pickup(participant);
    final dropoff = DemoJourney.dropoff(participant);
    final atPickup = stage == pickup && remaining <= 5 && current == 'waiting';
    final grace = record['graceRemaining'] as int?;
    final erAvailable = record['erAvailable'] == true;
    final waitingLate = current == 'missed' || (current == 'waiting' && record['riderConfirmed'] == true && grace != null);
    final canConfirm = _state != null && current == 'waiting' && (stage == 0 || record['confirmationRequested'] == true);
    final pickupEta = record['pickupEta'] as int? ?? 0;
    final dropoffEta = record['dropoffEta'] as int? ?? 0;
    final pickupEtaLabel = pickupEta > 0 && pickupEta < 60 ? 'Less than 1 minute' : DemoJourney.eta(pickupEta);
    final inquiryAvailable = !recoveryArchived && waitingLate && (current == 'missed' || pickupEta <= 0);
    final heading = riderDriverCancelled ? 'Driver cancelled your ride' : current == 'completed' ? 'Ride complete' : current == 'onboard' ? 'Commute active'
      : current == 'cancelled' ? 'Pickup cancelled' : waitingLate ? 'Waiting for your driver'
      : stage == 0 ? 'Scheduled pickup' : DemoJourney.pickupApproachHeading(pickupEta);
    return _panel([
      Text(heading, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
      const SizedBox(height: 8),
      if (current == 'waiting') ...[
        Text('Pickup: ${DemoJourney.names[pickup]}'),
        if (stage != 0 && _state != null && !waitingLate) Text(pickupEtaLabel,
          style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: AppColors.bluetooth)),
        if (canConfirm && record['riderConfirmed'] != true) ...[
          Text(stage == 0
            ? 'Are you planning to be at your scheduled carpool pickup?'
            : pickupEta > 0 && pickupEta <= 300
              ? 'Your Carpool is almost at the Pick Up. Please confirm you will be at the pickup spot.'
              : 'Please confirm you will be at the pickup spot.'),
          FilledButton(onPressed: ready ? () => _command('confirm_rider') : null, child: const Text("Yes, I'll Be There")),
          OutlinedButton(onPressed: ready ? _cancelPickup : null, child: const Text('No, Cancel Pickup')),
        ],
        if (record['riderConfirmed'] == true && record['driverConfirmed'] != true)
          const Text('Your response is confirmed. Waiting for your driver to depart.'),
        if (stage != 0 && record['riderConfirmed'] == true && pickupEta > 0 && pickupEta <= 300 && !waitingLate)
          const Text('Please make your way to the pickup spot.'),
        if (atPickup && eligible == participant) const Text('Waiting for the Bluetooth pickup handshake.'),
        if (!canConfirm || record['riderConfirmed'] == true)
          TextButton(onPressed: ready ? _cancelPickup : null, child: const Text('Cancel Pickup')),
      ],
      if (waitingLate) ...[
        Text(current == 'missed' ? 'Your scheduled pickup was missed.' : pickupEta > 0 ? 'Your maximum waiting threshold has been reached.${erAvailable ? '' : ' Updated ETA: $pickupEtaLabel.'}' : 'Your estimated pickup time has passed.'),
        if (inquiryAvailable)
          OutlinedButton(onPressed: ready ? () => _quickMessage(DemoRideRoster.driverToken, 'Are you on your way?') : null,
            child: const Text('Are you on your way?')),
        if (!erAvailable && grace != null && grace > 0) ...[
          Text('Emergency Ride Home available in ${grace ~/ 60}:${(grace % 60).toString().padLeft(2, '0')}'),
          OutlinedButton(onPressed: ready ? () => _command('skip_grace') : null,
            child: const Text('Demo: Skip Remaining Grace Period')),
        ],
        if (erAvailable) FilledButton(onPressed: ready ? _openErh : null,
          child: const Text('Emergency Ride Home')),
      ],
      if (riderDriverCancelled) ...[
        Text(record['pickedAt'] != null
          ? 'Your driver cannot complete the ride. Arrange a safe stop before continuing.'
          : 'Your scheduled pickup has been cancelled by the driver.'),
        const Text('Emergency Ride Home options may be available. Eligibility is not guaranteed.'),
        if (erAvailable) FilledButton(onPressed: ready ? _openErh : null,
          child: const Text('Emergency Ride Home')),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Return to Main Menu')),
      ],
      if (recoveryArchived && (riderDriverCancelled || current == 'missed' || current == 'cancelled')) ...[
        Text(current == 'cancelled' ? 'Your response has been recorded. You can continue to the next demo.' : 'The driver’s commute has ended. Your recovery options remain available.'),
        OutlinedButton(onPressed: ready ? _finishRecovery : null, child: const Text('Ready For Next Demo')),
      ],
      if (current == 'cancelled') ...[
        const Text('Your pickup has been cancelled. Emergency Ride Home is not automatically available.'),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Return to Main Menu')),
      ],
      if (current == 'onboard') ...[
        const Text('Estimated time to your destination'),
        Text(DemoJourney.eta(dropoffEta), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: AppColors.green)),
        if (participant == 'R-001' && stage <= 2 && status('R-002') == 'waiting') const Text('• Additional passenger pickup'),
        if (participant == 'R-001' && stage <= 3 && (status('R-002') == 'onboard' || status('R-002') == 'waiting')) const Text('• Additional passenger drop-off'),
      ],
      const SizedBox(height: 8),
      Text('Destination: ${DemoJourney.names[dropoff]}'),
      if (_error != null) Text(_error!, style: const TextStyle(color: AppColors.emergency)),
      if (current == 'completed') ...[
        Text('Simulated ride duration: ${DemoJourney.eta((record['droppedAt'] as int) - (record['pickedAt'] as int))}'),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('End Ride')),
      ],
    ]);
  }

  Widget _completedImpact(RideCompletion record) {
    final impact = CommuteImpact.fromCompletion(record, _state ?? {});
    if (impact == null) return const SizedBox.shrink();
    return Padding(padding: const EdgeInsets.all(12), child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!isRider) Text(DemoRideRoster.riderNames[record.riderToken] ?? record.riderToken),
        CommuteImpactSummary(impact: impact),
      ],
    ));
  }

  // Sum completed passenger estimates only; this is not the driver’s own savings.
  Widget _completedTotalImpact() {
    final total = CommuteImpactTotal.fromState(_state ?? {});
    if (total == null) return const SizedBox.shrink();
    return Padding(padding: const EdgeInsets.all(12),
      child: CommuteImpactTotalSummary(total: total));
  }

  Future<void> _enableCommuteNotifications() async {
    final result = await CommuteNotifications.enable(url: _url, participant: participant);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(result)));
  }

  @override
  Widget build(BuildContext context) => HandshakeConfirmationOverlay(
    snapshot: _state,
    riderToken: isRider ? participant : null,
    child: Scaffold(
      appBar: AppBar(title: Text(isRider ? 'Rider view' : 'Driver view'), actions: [
        if (CommuteNotifications.supported)
          IconButton(tooltip: 'Enable Background Commute Notifications',
            icon: const Icon(Icons.notifications_active_outlined),
            onPressed: _enableCommuteNotifications),
        if (!_relayMismatch && !participationPending && !recoveryArchived && (!isRider || (!completed && status(participant) != 'cancelled')))
          IconButton(tooltip: 'Messages', icon: const Icon(Icons.chat_bubble_outline), onPressed: _openChat),
        if (onboard) IconButton(tooltip: 'Emergency Ride Home',
          onPressed: _openErh,
          icon: const CircleAvatar(radius: 17, backgroundColor: AppColors.emergency,
            child: Text('ER', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14)))),
      ]),
      body: _relayMismatch ? const Center(child: Padding(padding: EdgeInsets.all(24),
        child: Text('Relay version mismatch. Restart the updated Smart-ER relay on the computer. Trip updates will resume automatically.'))) : ListView(padding: const EdgeInsets.only(bottom: 16), children: [
        if (!driverCancelled && !riderDriverCancelled) JourneyMap(stage: stage, remaining: vehicleRemaining, duration: vehicleDuration,
          riderToken: isRider ? participant : null, routeStops: routeStops,
          legStart: _state?['legStart'] as int? ?? 0,
          showRiderVehicle: onboard),
        if (!_online) const Padding(padding: EdgeInsets.all(12), child: Text('Trip updates unavailable — reconnecting')),
        if (isRider) _riderPanel() else _driverPanel(),
        if (!participationPending && (!completed || !isRider) && (!isRider || status(participant) != 'cancelled')) _latestMessage(),
        if (completed && !isRider) _completedTotalImpact(),
        if (completed && !driverCancelled)
          for (final record in RideCompletion.fromState(_state ?? {},
              riderTokens: isRider ? [participant] : DemoRideRoster.riderNames.keys))
            _completedImpact(record),
      ]),
    ),
  );
}
