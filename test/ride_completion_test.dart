import 'package:flutter_test/flutter_test.dart';
import 'package:smart_er_demo/data/ride_completion.dart';
import 'package:smart_er_demo/handshake_server.dart';

void main() {
  final state = <String, dynamic>{
    'tripToken': 'DEMO-test',
    'riders': {
      'R-001': {'status': 'completed', 'pickedAt': 115, 'droppedAt': 1910},
      'R-002': {'status': 'completed', 'pickedAt': 290, 'droppedAt': 1190},
      'R-003': {'status': 'missed', 'pickedAt': null, 'droppedAt': null},
      'R-004': {'status': 'cancelled', 'pickedAt': null, 'droppedAt': null},
      'R-005': {'status': 'completed', 'pickedAt': 200, 'droppedAt': 100},
    },
  };

  test('driver sees both completed rides in drop-off order', () {
    final events = RideCompletion.fromState(state,
      riderTokens: ['R-001', 'R-002', 'R-003', 'R-004', 'R-005']);
    expect(events.map((event) => event.riderToken).toList(), ['R-002', 'R-001']);
    expect(events.map((event) => event.elapsedSeconds).toList(), [900, 1795]);
  });

  test('rider sees only their own ride', () {
    final event = RideCompletion.fromState(state, riderTokens: ['R-002']).single;
    expect(event.key, 'DEMO-test:R-002');
    expect(event.elapsedSeconds, 900);
  });

  test('driver and rider payloads contain no location or names', () {
    final event = RideCompletion.fromState(state, riderTokens: ['R-002']).single;
    final driver = DemoCompletionSubmission.payloadFor(event, 'D-001');
    final rider = DemoCompletionSubmission.payloadFor(event, 'R-002');
    expect(driver, {
      'event': 'ride_completed', 'tripToken': 'DEMO-test',
      'driverToken': 'D-001', 'riderToken': 'R-002', 'reportedBy': 'driver',
      'elapsedSeconds': 900, 'simulated': true, 'status': 'completed',
    });
    expect(rider, {...driver, 'reportedBy': 'rider'});
  });

  test('missing or incomplete records never create reports', () {
    expect(RideCompletion.fromState({}, riderTokens: ['R-002']), isEmpty);
    expect(RideCompletion.fromState(state, riderTokens: ['R-003', 'R-004', 'R-005']), isEmpty);
  });

  test('all cancelled is distinct from a completed or missed commute', () {
    const tokens = ['R-001', 'R-002'];
    Map<String, dynamic> snapshot(int stage, String first, String second) => {
      'stage': stage, 'tripToken': 'DEMO-cancelled',
      'riders': {
        'R-001': {'status': first},
        'R-002': {'status': second},
      },
    };
    bool allCancelled(Map<String, dynamic> state) =>
      RideCompletion.allPickupsCancelled(state, riderTokens: tokens);
    expect(allCancelled(snapshot(5, 'cancelled', 'cancelled')), isTrue);
    expect(allCancelled(snapshot(0, 'cancelled', 'cancelled')), isFalse);
    expect(allCancelled(snapshot(5, 'completed', 'cancelled')), isFalse);
    expect(allCancelled(snapshot(5, 'missed', 'cancelled')), isFalse);
    expect(allCancelled(snapshot(5, 'completed', 'completed')), isFalse);
    expect(allCancelled({}), isFalse);
    expect(RideCompletion.allPickupsCancelled(snapshot(5, 'cancelled', 'cancelled'),
      riderTokens: []), isFalse);
    expect(RideCompletion.fromState(snapshot(5, 'cancelled', 'cancelled'),
      riderTokens: tokens), isEmpty);
  });

}
