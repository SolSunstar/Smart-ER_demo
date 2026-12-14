import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Fictional, staff-provisioned Home Token. Never log or forward to Webhook.site.
class HomeToken {
  final String token;
  final String label;

  const HomeToken({required this.token, required this.label});

  static const _channel = MethodChannel('smart_er/home_token');

  // Read the native encrypted store via the platform channel. Missing or
  // malformed credentials return null so the relay can require manual review.
  static Future<HomeToken?> read(String participant) async {
    if (!kDebugMode || kIsWeb || !['R-001', 'R-002'].contains(participant)) {
      return null;
    }
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>('read', {
        'participant': participant,
      });
      final token = value?['token'];
      final label = value?['label'];
      if (token is! String || !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(token) ||
          label is! String || label.isEmpty) {
        return null;
      }
      return HomeToken(token: token, label: label);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
