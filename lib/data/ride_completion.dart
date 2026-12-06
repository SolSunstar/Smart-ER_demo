/// An individual completed passenger ride from the authoritative relay state.
/// All times are simulated seconds, not measured real-world travel times.
class RideCompletion {
  final String tripToken;
  final String riderToken;
  final int elapsedSeconds;
  final int droppedAt;

  const RideCompletion({required this.tripToken, required this.riderToken,
    required this.elapsedSeconds, required this.droppedAt});

  String get key => '$tripToken:$riderToken';

  /// A terminal route with no rides because every scheduled rider cancelled.
  static bool allPickupsCancelled(Map<String, dynamic> state,
      {required Iterable<String> riderTokens}) {
    final riders = state['riders'];
    if (state['stage'] != 5 || riders is! Map || riderTokens.isEmpty) {
      return false;
    }
    return riderTokens.every((token) {
      final record = riders[token];
      return record is Map && record['status'] == 'cancelled';
    });
  }

  static List<RideCompletion> fromState(Map<String, dynamic> state,
      {required Iterable<String> riderTokens}) {
    final trip = state['tripToken'];
    final riders = state['riders'];
    if (trip is! String || riders is! Map) return [];
    final results = <RideCompletion>[];
    for (final token in riderTokens) {
      final record = riders[token];
      if (record is! Map || record['status'] != 'completed') continue;
      final picked = record['pickedAt'];
      final dropped = record['droppedAt'];
      if (picked is! int || dropped is! int || dropped < picked) continue;
      results.add(RideCompletion(tripToken: trip, riderToken: token,
        elapsedSeconds: dropped - picked, droppedAt: dropped));
    }
    // A reconnect can reveal multiple drop-offs in a single snapshot.
    results.sort((a, b) => a.droppedAt.compareTo(b.droppedAt));
    return results;
  }
}
