import 'package:flutter_test/flutter_test.dart';
import 'package:smart_er_demo/handshake_server.dart';

void main() {
  const relay = 'http://10.23.45.1:8765';

  test('private local receiver and USB loopback are allowed in debug', () {
    expect(HandshakeServer.submissionUri('$relay/demo/submissions', relay),
      Uri.parse('$relay/demo/submissions'));
    const usb = 'http://127.0.0.1:8765';
    expect(HandshakeServer.submissionUri('$usb/demo/submissions', usb),
      Uri.parse('$usb/demo/submissions'));
  });

  test('unrelated cleartext endpoints cannot receive demo reports', () {
    for (final endpoint in [
      'http://192.168.137.2:8765/demo/submissions',
      '$relay/elsewhere',
      '$relay/demo/submissions?extra=1',
      'http://example.com/demo/submissions',
      'http://10.23.45.1:9999/demo/submissions',
    ]) {
      expect(HandshakeServer.submissionUri(endpoint, relay), isNull);
    }
    const publicRelay = 'http://8.8.8.8:8765';
    expect(HandshakeServer.submissionUri('$publicRelay/demo/submissions', publicRelay), isNull);
  });

  test('explicit HTTPS endpoint is still supported', () {
    const url = 'https://example.com/demo';
    expect(HandshakeServer.submissionUri(url, relay), Uri.parse(url));
    expect(HandshakeServer.submissionUri('https://user@example.com/demo', relay), isNull);
  });
}
