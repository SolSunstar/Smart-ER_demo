import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Debug-only Android notification monitor. Does not control the BLE or relay
/// command lifecycle. A user explicitly arms monitoring from the ride screen.
class CommuteNotifications {
  static const _channel = MethodChannel('smart_er/commute_notifications');
  static bool get supported => kDebugMode && !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.android;

  static Future<String> enable({required String url, required String participant}) async {
    if (!supported) return 'Background notifications are available in the Android demo.';
    try {
      return await _channel.invokeMethod<String>('start', {
        'url': url,
        'participant': participant,
      }) ?? 'Unable to start commute monitoring.';
    } on PlatformException catch (error) {
      return error.message ?? 'Unable to start commute monitoring.';
    } on MissingPluginException {
      return 'Rebuild the Android app to enable background notifications.';
    }
  }
}
