#!/usr/bin/python3
"""Recognize exactly a previous empty fresh-install configuration, not arbitrary accounts."""
import importlib.util
from pathlib import Path
import sys
import uuid

ROOT = Path(__file__).resolve().parents[1]
def load(name, file):
    spec = importlib.util.spec_from_file_location(name, ROOT / file)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def matches(path):
    x = load('recovery_backend', 'Fls/xray-backend.py')
    c = load('recovery_config', 'Modules/config.py')
    template = (ROOT / 'Cfg/config.json').read_text()
    stock = x.parse_config(x.prepare_dynamic(c.shadow(template, template, False)))
    text = Path(path).read_text()
    if x.accounts(text): return False
    x.api_blocks_safe(text)
    cfg = x.parse_config(text)
    x.api_safe(cfg, False)
    # Normalize the known v1.2 missing Unix network before comparing.
    cfg = x.parse_config(x.prepare_dynamic(text))
    x.api_safe(cfg)
    credentials = set()
    for inbound in cfg['inbounds']:
        if inbound.get('tag') == 'api': continue
        clients = inbound.get('settings', {}).get('clients', [])
        if len(clients) != 1 or 'email' in clients[0]: return False
        key = 'password' if inbound['protocol'] == 'trojan' else 'id'
        value = clients[0][key]
        if str(uuid.UUID(value)) != value: return False
        credentials.add(value)
        clients[0][key] = x.STOCK_DUMMY
    # Previous fresh installer used a single UUID for all template anchors.
    return len(credentials) == 1 and cfg == stock

if __name__ == '__main__':
    try:
        if len(sys.argv) != 2 or not matches(sys.argv[1]): raise ValueError('Bukan konfigurasi fresh kosong yang dikenali')
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as exc:
        print('Pemulihan parsial ditolak:', exc, file=sys.stderr)
        sys.exit(1)
    print('Konfigurasi fresh kosong cocok; config lama akan dipertahankan.')
