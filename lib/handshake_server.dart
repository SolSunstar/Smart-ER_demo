import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'services/proximity_service.dart';
import 'data/ride_completion.dart';


/// Transport for demo evidence reports, separate from trip-state synchronization.
/// Local HTTP is restricted to the configured demo relay; external mode uses HTTPS.
class HandshakeServer {
  // SERVER CONFIGURATION
  // Replace the endpoint through --dart-define at build time.
  // SmartCommute developers can configure their own server here.
  static const String serverUrl = String.fromEnvironment(
    'HANDSHAKE_SERVER_URL',
  );

  static const String relayUrl = String.fromEnvironment(
    'DEMO_RELAY_URL', defaultValue: 'http://127.0.0.1:8765',
  );

  // HTTPS remains supported. Cleartext is allowed only for the exact local
  // demo receiver on the configured private relay, in debug builds.
  static Uri? submissionUri(String endpoint, String relay) {
    final uri = Uri.tryParse(endpoint);
    if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty ||
        uri.hasFragment) {
      return null;
    }
    if (uri.scheme == 'https') return uri;
    final relayUri = Uri.tryParse(relay);
    if (!kDebugMode || relayUri == null || relayUri.scheme != 'http' ||
        relayUri.userInfo.isNotEmpty || relayUri.hasQuery || relayUri.hasFragment ||
        (relayUri.path.isNotEmpty && relayUri.path != '/') ||
        uri != relayUri.replace(path: '/demo/submissions') ||
        uri.port != 8765) {
      return null;
    }
    final parts = uri.host.split('.').map(int.tryParse).toList();
    if (parts.length != 4 || parts.any((p) => p == null || p < 0 || p > 255)) {
      return null;
    }
    final a = parts[0]!;
    final b = parts[1]!;
    if (uri.host == '127.0.0.1' || a == 10 ||
        (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168)) {
      return uri;
    }
    return null;
  }

  // HANDSHAKE CONFIRMATION SUBMISSION
  static Future<int> sendHandshakeConfirmation({
    required String tripToken,
    required String driverToken,
    required String riderToken,
    required String reportedBy,
  }) async {
    final uri = submissionUri(serverUrl, relayUrl);

    if (uri == null) {
      throw StateError('Valid demo submission server URL not configured.');
    }

    final client = http.Client();

    try {
      final request = http.Request('POST', uri);

      request.followRedirects = false;

      request.headers['Content-Type'] = 'application/json';

      request.body = jsonEncode({
        'event': 'handshake_confirmed',
        'tripToken': tripToken,
        'driverToken': driverToken,
        'riderToken': riderToken,
        'reportedBy': reportedBy,
        'status': 'confirmed',
      });

      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 10));

      await response.stream.drain<void>().timeout(const Duration(seconds: 10));

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw StateError(
          'Server rejected confirmation: ${response.statusCode}',
        );
      }

      return response.statusCode;
    } finally {
      client.close();
    }
  }
}

// DEMONSTRATION SUBMISSION MANAGEMENT
// Production implementations should obtain participant tokens
// from the scheduled SmartCommute ride.

class DemoHandshakeSubmission {
  // One submission per rider and reporting role, per ride screen.
  final Map<String, Future<int?>> _submissions = {};

  Future<int?> submitOnce({
    required String reportedBy,
    required String riderToken,
    required String tripToken,
  }) {
    return _submissions.putIfAbsent(
      '$tripToken:$reportedBy:$riderToken',
      () => _submit(reportedBy, riderToken, tripToken),
    );
  }

  Future<int?> _submit(String reportedBy, String riderToken, String tripToken) async {
    try {
      return await HandshakeServer.sendHandshakeConfirmation(
        tripToken: tripToken,
        driverToken: DemoRideRoster.driverToken,
        riderToken: riderToken,
        reportedBy: reportedBy,
      );
    } catch (_) {
      // Do not print the private webhook URL.
      return null;
    }
  }
}

// RIDE COMPLETION SUBMISSION
// This remains separate from BLE and navigation. The phone reports only
// fictional participant tokens and simulated elapsed ride time, not location.
/// Obtain the relay claim before reporting a completed passenger ride.
/// Driver and rider reports are distinct; elapsed time comes from relay state.
class DemoCompletionSubmission {
  static final Map<String, Future<String>> _submissions = {};

  static Future<String> submitOnce({required RideCompletion completion,
    required String participant, required String relayUrl}) {
    final key = '${completion.key}:$participant';
    return _submissions.putIfAbsent(key, () => _submit(completion, participant, relayUrl));
  }

  // Kept explicit so the demo never sends pickup/drop-off coordinates or names.
  static Map<String, dynamic> payloadFor(RideCompletion completion, String participant) => {
    'event': 'ride_completed',
    'tripToken': completion.tripToken,
    'driverToken': DemoRideRoster.driverToken,
    'riderToken': completion.riderToken,
    'reportedBy': participant == DemoRideRoster.driverToken ? 'driver' : 'rider',
    'elapsedSeconds': completion.elapsedSeconds,
    'simulated': true,
    'status': 'completed',
  };

  static Future<String> _submit(RideCompletion completion, String participant,
      String relayUrl) async {
    final uri = HandshakeServer.submissionUri(HandshakeServer.serverUrl, relayUrl);
    if (uri == null) {
      return 'Not sent: submission server URL not configured';
    }
    final client = http.Client();
    try {
      // A relay reservation also prevents duplicate POSTs after reopening or
      // restarting the app. Reuse this ID only for retries of the reservation.
      final claimId = '$participant-${DateTime.now().microsecondsSinceEpoch}';
      final body = jsonEncode({'tripToken': completion.tripToken,
        'riderToken': completion.riderToken, 'claimId': claimId});
      http.Response? claim;
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          claim = await client.post(Uri.parse('$relayUrl/completion_claim'),
            headers: {'Content-Type': 'application/json', 'X-Demo-Participant': participant},
            body: body).timeout(const Duration(seconds: 3));
          break;
        } catch (_) {
          if (attempt == 1) return 'Not sent: relay reservation unavailable';
        }
      }
      if (claim == null || claim.statusCode != 200) return 'Not sent: relay rejected reservation';
      final data = jsonDecode(claim.body) as Map<String, dynamic>;
      if (data['granted'] != true) return 'Duplicate suppressed by relay';
      final elapsed = data['elapsedSeconds'];
      if (elapsed is! int || elapsed != completion.elapsedSeconds) {
        return 'Not sent: inconsistent elapsed time';
      }
      final reportedBy = participant == DemoRideRoster.driverToken ? 'driver' : 'rider';
      final request = http.Request('POST', uri)
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..headers['Idempotency-Key'] = '${completion.key}:$reportedBy'
        ..body = jsonEncode(payloadFor(completion, participant));
      final response = await client.send(request).timeout(const Duration(seconds: 10));
      await response.stream.drain<void>().timeout(const Duration(seconds: 10));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return 'Received (${response.statusCode})';
      }
      return 'Not confirmed: HTTP ${response.statusCode}';
    } catch (_) {
      // Do not print the private endpoint. Do not retry an uncertain external
      // POST: Webhook.site does not guarantee idempotent processing.
      return 'Not confirmed: submission error or timeout';
    } finally {
      client.close();
    }
  }
}

/// A single driver-side cancellation event for the entire affected commute.
/// Reserve it with the relay before POSTing; no locations or names are sent.
/// Submit one whole-commute cancellation report using the relay’s claim.
/// Do not transmit emergency explanations, Home Tokens or residential addresses.
class DemoCancellationSubmission {
  static final Map<String, Future<String>> _submissions = {};

  static Future<String> submitOnce({required String tripToken, required String relayUrl}) =>
      _submissions.putIfAbsent(tripToken, () => _submit(tripToken, relayUrl));

  static Future<String> _submit(String tripToken, String relayUrl) async {
    final uri = HandshakeServer.submissionUri(HandshakeServer.serverUrl, relayUrl);
    if (uri == null) {
      return 'Not sent: submission server URL not configured';
    }
    final client = http.Client();
    try {
      final claimId = 'cancel-${DateTime.now().microsecondsSinceEpoch}';
      final body = jsonEncode({'tripToken': tripToken, 'claimId': claimId});
      http.Response? claim;
      for (var attempt = 0; attempt < 2; attempt++) {
        try {
          claim = await client.post(Uri.parse('$relayUrl/cancellation_claim'),
            headers: {'Content-Type': 'application/json',
              'X-Demo-Participant': DemoRideRoster.driverToken}, body: body)
            .timeout(const Duration(seconds: 3));
          break;
        } catch (_) {
          if (attempt == 1) return 'Not sent: relay reservation unavailable';
        }
      }
      if (claim == null || claim.statusCode != 200) return 'Not sent: relay rejected reservation';
      final data = jsonDecode(claim.body) as Map<String, dynamic>;
      if (data['granted'] != true) return 'Duplicate suppressed by relay';
      final cancellation = data['cancellation'] as Map<String, dynamic>;
      final request = http.Request('POST', uri)
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..headers['Idempotency-Key'] = '$tripToken:driver_cancelled'
        ..body = jsonEncode({
          'event': 'commute_cancelled', 'tripToken': tripToken,
          'driverToken': DemoRideRoster.driverToken, 'reportedBy': 'driver',
          'affectedRiderTokens': cancellation['affectedRiderTokens'],
          'onboardRiderTokens': cancellation['onboardRiderTokens'],
          'beforeDeparture': cancellation['beforeDeparture'],
          'simulated': true, 'status': 'cancelled',
        });
      final response = await client.send(request).timeout(const Duration(seconds: 10));
      await response.stream.drain<void>().timeout(const Duration(seconds: 10));
      return response.statusCode >= 200 && response.statusCode < 300
        ? 'Received (${response.statusCode})' : 'Not confirmed: HTTP ${response.statusCode}';
    } catch (_) {
      // Never retry an uncertain external POST or log the private endpoint.
      return 'Not confirmed: submission error or timeout';
    } finally {
      client.close();
    }
  }
}
