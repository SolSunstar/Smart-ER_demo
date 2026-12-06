import contextlib
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import erh_home_tokens as homes

spec = importlib.util.spec_from_file_location('home_provisioning',
    Path(__file__).resolve().parents[1] / 'demo' / 'provision_home_tokens.py')
provisioning = importlib.util.module_from_spec(spec)
spec.loader.exec_module(provisioning)


class ProvisioningTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        registry = patch.object(homes, 'REGISTRY', Path(directory.name) / 'home_tokens.json')
        registry.start()
        self.addCleanup(registry.stop)
        self.records = {}

    def test_provision_rotates_credential_without_printing_secret(self):
        staged = []
        def adb(*args, payload=None):
            if payload:
                staged.append(json.loads(payload))
                self.assertIn('run-as', args[-1])
                self.assertNotIn(staged[-1]['token'], ' '.join(args))
            return b'device\n' if args[-1] == 'get-state' else b''
        log = io.StringIO()
        with patch.object(provisioning, 'adb_call', side_effect=adb), contextlib.redirect_stdout(log):
            provisioning.issue('adb', 'R-001', 'test-serial', self.records)
            provisioning.issue('adb', 'R-001', 'test-serial', self.records)
        old, current = staged
        self.assertNotEqual(old['token'], current['token'])
        self.assertIsNone(homes.verify('R-001', old['token']))
        self.assertEqual(homes.verify('R-001', current['token']), 'DEMO-HOME-JORDAN')
        self.assertNotIn(current['token'], log.getvalue())
        self.assertNotIn(current['label'], homes.REGISTRY.read_text())

    def test_staging_failure_keeps_previous_registration(self):
        old, ref = homes.new_credential('R-001')
        self.records['R-001'] = homes.record(old, ref)
        homes.save_registry(self.records)
        with patch.object(provisioning, 'adb_call', side_effect=[b'device\n', RuntimeError('staging failed')]):
            with self.assertRaises(RuntimeError):
                provisioning.issue('adb', 'R-001', 'test-serial', self.records)
        self.assertEqual(homes.verify('R-001', old), ref)

    def test_operator_revocation(self):
        token, ref = homes.new_credential('R-001')
        homes.save_registry({'R-001': homes.record(token, ref)})
        with patch('sys.argv', ['provision_home_tokens.py', '--revoke', 'R-001']), contextlib.redirect_stdout(io.StringIO()):
            provisioning.main()
        self.assertIsNone(homes.verify('R-001', token))
