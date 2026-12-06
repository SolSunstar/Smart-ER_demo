import 'package:material_ui/material_ui.dart';

import '../data/commute_impact.dart';
import '../theme.dart';

String _timeLabel(int seconds) {
  if (seconds == 0) return 'Same time';
  final minutes = (seconds.abs() / 60).round();
  final value = minutes == 0 ? 'Under 1 min' : '$minutes min';
  return '$value ${seconds > 0 ? 'saved' : 'longer'}';
}

Widget _metric(IconData icon, String label, String value, bool favourable) =>
    Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(
      children: [
        Icon(icon, size: 18, color: favourable ? AppColors.green : Colors.orange[800]),
        const SizedBox(width: 6),
        Expanded(child: Text(label, style: const TextStyle(fontSize: 12))),
        Text(value, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
      ],
    ));


/// Signed estimates, not guaranteed savings or a reimbursement calculation.
class CommuteImpactSummary extends StatelessWidget {
  final CommuteImpact impact;
  const CommuteImpactSummary({super.key, required this.impact});

  @override
  Widget build(BuildContext context) {
    final co2 = impact.co2SavingsKg;
    final cost = impact.fuelSavingsCad;
    final seconds = impact.timeSavedSeconds;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.green.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Estimated passenger impact', style: TextStyle(fontWeight: FontWeight.bold)),
        _metric(Icons.eco_outlined, 'CO₂ vs. solo drive',
          '${co2.abs().toStringAsFixed(2)} kg ${co2 < 0 ? 'extra' : 'saved'}', co2 >= 0),
        _metric(Icons.savings_outlined, 'Fuel cost vs. solo drive',
          '\$${cost.abs().toStringAsFixed(2)} ${cost < 0 ? 'extra' : 'saved'}', cost >= 0),
        _metric(Icons.schedule, 'Time vs. transit', _timeLabel(seconds), seconds >= 0),
        Text('Based on ${impact.routeKm.toStringAsFixed(1)} km of demo route; '
          '${impact.transitSeconds ~/ 60} min transit estimate. '
          'Equal fuel shares; ride time excludes pre-pickup wait.',
          style: const TextStyle(fontSize: 11, color: Colors.black54)),
      ]),
    );
  }
}

/// Driver-facing combined impact of completed passengers only.
class CommuteImpactTotalSummary extends StatelessWidget {
  final CommuteImpactTotal total;
  const CommuteImpactTotalSummary({super.key, required this.total});

  @override
  Widget build(BuildContext context) {
    final co2 = total.co2SavingsKg;
    final cost = total.fuelSavingsCad;
    final seconds = total.timeSavedSeconds;
    final count = total.completedRiders;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.green.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Total commute impact', style: TextStyle(fontWeight: FontWeight.bold)),
        Text('$count ${count == 1 ? 'passenger' : 'passengers'} transported',
          style: const TextStyle(fontSize: 12)),
        _metric(Icons.eco_outlined, 'CO₂ vs. solo drive',
          '${co2.abs().toStringAsFixed(2)} kg ${co2 < 0 ? 'extra' : 'saved'}', co2 >= 0),
        _metric(Icons.savings_outlined, 'Fuel cost vs. solo drive',
          '\$${cost.abs().toStringAsFixed(2)} ${cost < 0 ? 'extra' : 'saved'}', cost >= 0),
        _metric(Icons.schedule, 'Passenger time vs. transit', _timeLabel(seconds), seconds >= 0),
        const Text('Combined passenger estimates using shared fuel allocation. '
          'Not net vehicle emissions or the driver’s own savings. Time excludes pre-pickup wait.',
          style: TextStyle(fontSize: 11, color: Colors.black54)),
      ]),
    );
  }
}
