"""Fictional Home Token registry. No address or raw credential is stored here.

Demo bearer credentials over trusted private LAN HTTP are NOT production authentication.
Registry lives outside the project/checkpoints; only the desktop operator issues tokens.
"""
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import secrets
import tempfile

REGISTRY = Path.home() / '.smart_er_demo' / 'home_tokens.json'
HOME_REFERENCES = {'R-001': 'DEMO-HOME-JORDAN', 'R-002': 'DEMO-HOME-TAYLOR'}
TOKEN_PATTERN = re.compile(r'[A-Za-z0-9_-]{43}')


def load_registry():
    try:
        data = json.loads(REGISTRY.read_text(encoding='utf-8'))
        if not isinstance(data, dict):
            return None
        return data
    except FileNotFoundError:
        return {}
    except (OSError, ValueError):
        return None


def save_registry(data):
    REGISTRY.parent.mkdir(parents=True, exist_ok=True)
    # Atomic replacement so a concurrent relay read never sees a partial file.
    fd, path = tempfile.mkstemp(dir=REGISTRY.parent, prefix='.home_tokens_')
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as output:
            json.dump(data, output, indent=2)
        os.replace(path, REGISTRY)
    finally:
        if os.path.exists(path):
            os.unlink(path)


def new_credential(participant):
    return secrets.token_urlsafe(32), HOME_REFERENCES[participant]


def record(token, reference):
    return {'sha256': hashlib.sha256(token.encode('ascii')).hexdigest(),
            'homeReference': reference, 'active': True}


# Validate the rider-specific active hash on every request so a staff-side
# revocation takes effect without reinstalling the app. No address is returned.
def verify(participant, token):
    if participant not in HOME_REFERENCES or not isinstance(token, str) or not TOKEN_PATTERN.fullmatch(token):
        return None
    registry = load_registry()
    item = registry.get(participant) if registry is not None else None
    if not isinstance(item, dict) or item.get('active') is not True:
        return None
    digest = item.get('sha256')
    if not isinstance(digest, str) or not re.fullmatch(r'[0-9a-f]{64}', digest):
        return None
    if item.get('homeReference') != HOME_REFERENCES[participant]:
        return None
    if not hmac.compare_digest(digest, hashlib.sha256(token.encode('ascii')).hexdigest()):
        return None
    return item['homeReference']
