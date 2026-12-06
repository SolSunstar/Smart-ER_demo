import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// Lives in the visible dialog footer, independently of polling and HTTP.
class CompletionCountdown extends StatefulWidget {
  final bool returnHome;
  final VoidCallback onEnd;

  const CompletionCountdown({super.key, required this.returnHome,
    required this.onEnd});

  @override
  State<CompletionCountdown> createState() => _CompletionCountdownState();
}

class _CompletionCountdownState extends State<CompletionCountdown> {
  int _seconds = 10;
  Timer? _timer;
  bool _ended = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _ended) return;
      if (_seconds <= 1) {
        _end();
      } else {
        setState(() => _seconds--);
      }
    });
  }

  void _end() {
    if (_ended || !mounted) return;
    _ended = true;
    _timer?.cancel();
    widget.onEnd();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final destination = widget.returnHome ? 'the main menu' : 'navigation';
    final units = _seconds == 1 ? 'second' : 'seconds';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text('Automatically returning to $destination in $_seconds $units.',
          textAlign: TextAlign.end),
        const SizedBox(height: 8),
        FilledButton(onPressed: _end, child: Text('End Ride (${_seconds}s)')),
      ],
    );
  }
}
