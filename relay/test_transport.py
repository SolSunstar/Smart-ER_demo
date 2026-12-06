"""Check both relay modes and their real HTTP health responses."""
import json
import threading
import unittest
from urllib.request import urlopen

from server import create_server, RELAY_PROTOCOL


class TransportTests(unittest.TestCase):
    def check_server(self, lan, expected_host):
        with create_server(port=0, lan=lan) as server:
            host, port = server.server_address
            self.assertEqual(host, expected_host)
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                with urlopen(f'http://127.0.0.1:{port}/health', timeout=3) as response:
                    self.assertEqual(json.load(response), {'status': 'ready', 'relayProtocol': RELAY_PROTOCOL})
            finally:
                server.shutdown()
                thread.join(timeout=3)

    def test_default_usb_health(self):
        self.check_server(lan=False, expected_host='127.0.0.1')

    def test_lan_opt_in_health(self):
        self.check_server(lan=True, expected_host='0.0.0.0')


if __name__ == '__main__':
    unittest.main()
