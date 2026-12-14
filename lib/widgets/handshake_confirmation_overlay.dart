import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../services/proximity_service.dart';
import '../theme.dart';

/// Presentation only: the relay continues to advance the commute underneath.
/// Show each newly confirmed pickup once, on the driver and that rider only.
class HandshakeConfirmationOverlay extends StatefulWidget {
  final Widget child;
  final Map<String, dynamic>? snapshot;
  final String? riderToken;

  const HandshakeConfirmationOverlay({super.key, required this.child,
    required this.snapshot, this.riderToken});

  @override
  State<HandshakeConfirmationOverlay> createState() =>
      _HandshakeConfirmationOverlayState();
}

class _HandshakeConfirmationOverlayState
    extends State<HandshakeConfirmationOverlay> {
  static const _duration = Duration(seconds: 3);
  final Set<String> _shown = {};
  int _queued = 0;
  bool _visible = false;
  Timer? _timer;

  Map? _record(Map<String, dynamic>? snapshot, String token) {
    final riders = snapshot?['riders'];
    if (riders is! Map) return null;
    final record = riders[token];
    return record is Map ? record : null;
  }

  bool get _ended {
    final snapshot = widget.snapshot;
    if (snapshot == null || snapshot['stage'] == 5 ||
        snapshot['driverCancellation'] != null ||
        snapshot['recoveryArchived'] == true) {
      return true;
    }
    final token = widget.riderToken;
    if (token == null) return false;
    return const ['cancelled', 'driver_cancelled', 'missed', 'completed']
        .contains(_record(snapshot, token)?['status']);
  }

  // Trigger only when an authoritative snapshot changes a pickup to confirmed.
  // First-load history and duplicate snapshots must not replay the animation.
  @override
  void didUpdateWidget(covariant HandshakeConfirmationOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.snapshot;
    final current = widget.snapshot;
    if (current?['tripToken'] == null ||
        previous?['tripToken'] != current?['tripToken'] ||
        oldWidget.riderToken != widget.riderToken) {
      _clear();
      _shown.clear();
      return;
    }
    if (_ended) {
      _clear();
      return;
    }
    final tokens = widget.riderToken == null
        ? DemoRideRoster.riderNames.keys : [widget.riderToken!];
    for (final token in tokens) {
      final before = _record(previous, token);
      final after = _record(current, token);
      final reports = after?['reports'];
      if (before?['status'] == 'waiting' && after?['status'] == 'onboard' &&
          after?['pickedAt'] is int && reports is List &&
          reports.contains(DemoRideRoster.driverToken) &&
          reports.contains(token) && _shown.add(token)) {
        _queued++;
      }
    }
    if (!_visible) _showNext();
  }

  // Show one confirmation at a time without pausing trip progress underneath.
  // A separate timer removes the overlay after three seconds.
  void _showNext() {
    if (_queued == 0) {
      _visible = false;
      return;
    }
    _queued--;
    _visible = true;
    _timer = Timer(_duration, () {
      if (!mounted) return;
      setState(_showNext);
    });
  }

  void _clear() {
    _timer?.cancel();
    _timer = null;
    _queued = 0;
    _visible = false;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_visible,
    child: Stack(fit: StackFit.expand, children: [
      widget.child,
      if (_visible) ...[
        const ModalBarrier(color: Colors.black54, dismissible: false),
        SafeArea(child: Center(child: Padding(
          padding: const EdgeInsets.all(24),
          child: Material(
            color: Colors.white,
            borderRadius: const BorderRadius.all(Radius.circular(24)),
            child: Padding(padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
              child: Semantics(liveRegion: true, child: Column(
                mainAxisSize: MainAxisSize.min,
                children: const [
                  CircleAvatar(radius: 64, backgroundColor: AppColors.green,
                    child: Icon(Icons.check, color: Colors.white, size: 82)),
                  SizedBox(height: 20),
                  Text('Handshake Confirmed', textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold,
                      color: AppColors.greenDark)),
                ],
              )),
            ),
          ),
        ))),
      ],
    ]),
  );
}
