"""Simulated staff-only Home Token issuance/revocation via authorized USB ADB.
Never use real addresses. No token is printed, embedded in an APK or sent to Webhook.site.
Run from project root with py demo/provision_home_tokens.py --issue all.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'relay'))
import erh_home_tokens as registry

PACKAGE = 'com.example.smart_er_demo'
LABELS = {'R-001': '12 Demo Home Lane (fictional)',
          'R-002': '24 Demo Home Lane (fictional)'}


def adb_path(override):
    if override:
        return override
    found = shutil.which('adb')
    if found:
        return found
    for root in (os.environ.get('ANDROID_HOME'), os.environ.get('ANDROID_SDK_ROOT'),
                 str(Path(os.environ.get('LOCALAPPDATA', '')) / 'Android' / 'Sdk')):
        if root:
            for executable in ('adb.exe', 'adb'):
                candidate = Path(root) / 'platform-tools' / executable
                if candidate.is_file():
                    return str(candidate)
    raise RuntimeError('ADB not found; supply --adb with the executable path.')


def adb_call(adb, serial, *args, payload=None):
    # Never print stderr/stdout from the staging operation (may contain device data).
    completed = subprocess.run([adb, '-s', serial, *args], input=payload,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=30)
    if completed.returncode != 0:
        raise RuntimeError(f'ADB operation failed for {serial}. Check USB authorization and debug APK.')
    return completed.stdout


# Simulate staff approval using fictional labels and a newly generated secret.
# The phone receives the credential, while the registry receives only its hash.
def issue(adb, participant, serial, records):
    token, reference = registry.new_credential(participant)
    payload = json.dumps({'participant': participant, 'token': token,
                          'homeReference': reference, 'label': LABELS[participant]}).encode('utf-8')
    # ADB's non-PTY stdin is used instead of embedding the credential in a command line.
    command = (f"run-as {PACKAGE} sh -c 'umask 077; mkdir -p no_backup && "
               "cat > no_backup/home_token_pending.tmp && "
               "mv no_backup/home_token_pending.tmp no_backup/home_token_pending'")
    if adb_call(adb, serial, 'get-state').strip() != b'device':
        raise RuntimeError(f'{participant}: device not authorized.')
    adb_call(adb, serial, 'shell', '-T', command, payload=payload)
    records[participant] = registry.record(token, reference)
    registry.save_registry(records)
    # Reopen the newly deployed debug APK so native code encrypts the staged credential.
    adb_call(adb, serial, 'shell', 'am', 'force-stop', PACKAGE)
    adb_call(adb, serial, 'shell', 'am', 'start', '-n', PACKAGE + '/.MainActivity')
    print(f'{participant}: demo Home Token issued; previous credential invalidated.')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--issue', choices=['all', *LABELS])
    group.add_argument('--revoke', choices=list(LABELS))
    parser.add_argument('--adb')
    args = parser.parse_args()
    records = registry.load_registry()
    if records is None:
        raise RuntimeError('Home Token registry unreadable; fix it before issuing credentials.')
    if args.revoke:
        if args.revoke in records:
            records[args.revoke]['active'] = False
            registry.save_registry(records)
        print(f'{args.revoke}: Home Token revoked (or already absent).')
        return
    devices = json.loads((ROOT / 'demo/config.json').read_text(encoding='utf-8-sig'))['devices']
    riders = {d['riderToken']: d['serial'] for d in devices if d['role'] == 'Rider'}
    if set(riders) != set(LABELS) or len(set(riders.values())) != 2:
        raise RuntimeError('Check the rider serials/tokens in demo/config.json.')
    adb = adb_path(args.adb)
    for participant in LABELS if args.issue == 'all' else [args.issue]:
        issue(adb, participant, riders[participant], records)


if __name__ == '__main__':
    main()
