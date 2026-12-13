#!/usr/bin/env python3
"""Non-destructive stage-4 unit tests; no production paths or network calls."""
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('module_config', ROOT / 'Modules/config.py')
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)


class ConfigTests(unittest.TestCase):
    def setUp(self):
        self.template = (ROOT / 'Cfg/config.json').read_text()

    def test_shadow_off(self):
        disabled = c.shadow(self.template, self.template, False)
        actual = [obj for obj, _ in c.inbounds(disabled)[2]]
        expected = [obj for obj, _ in c.inbounds(self.template)[2] if obj['protocol'] != 'shadowsocks']
        self.assertEqual(actual, expected)
        self.assertEqual(len(actual), 7)
        for marker in ['#vless', '#vmess', '#trojanws', '#vlessgrpc', '#vmessgrpc', '#trojangrpc']:
            self.assertIn(marker+'\n', disabled)
        self.assertEqual(c.shadow(disabled, self.template, False), disabled)

    def test_shadow_roundtrip(self):
        disabled = c.shadow(self.template, self.template, False)
        enabled = c.shadow(disabled, self.template, True)
        self.assertEqual(json.loads(c.uncomment(enabled)), json.loads(c.uncomment(self.template)))
        self.assertIn('#ssws\n', enabled)
        self.assertIn('#ssgrpc\n', enabled)
        self.assertEqual(c.shadow(enabled, self.template, True), enabled)

    def test_preserve_existing_vmess_account(self):
        original = self.template.replace('#vmess\n', '#vmess\n### test-user 2099-01-01\n},{"id":"f8c10b48-cac7-4a6d-a349-a3bff97692a2","email":"test-user"\n', 1)
        disabled = c.shadow(original, self.template, False)
        self.assertIn('### test-user 2099-01-01', disabled)
        self.assertIn('"email":"test-user"', disabled)
        self.assertIn('"f8c10b48-cac7-4a6d-a349-a3bff97692a2"', disabled)

    def test_refuse_remove_ss_accounts(self):
        original = self.template.replace('#ssws\n', '#ssws\n#!# existing-ss 2099-01-01\n},{"method":"aes-128-gcm","password":"test-only","email":"existing-ss"\n', 1)
        with self.assertRaises(ValueError):
            c.shadow(original, self.template, False)

    def test_refuse_custom_ss_config(self):
        custom = self.template.replace('"port": "10004"', '"port": "11004"')
        with self.assertRaises(ValueError):
            c.shadow(custom, self.template, False)

    def test_openvpn_ws(self):
        original = (ROOT / 'Cfg/tun.conf').read_text()
        disabled = c.ovpn_tun(original, False)
        self.assertIn('  listen_port: 10015', disabled)
        self.assertIn('#   listen_port: 10012', disabled)
        self.assertEqual(c.ovpn_tun(disabled, False), disabled)
        self.assertEqual(c.ovpn_tun(disabled, True), original)

    def test_nginx_routes(self):
        original = (ROOT / 'Cfg/xray.conf').read_text()
        disabled = c.nginx_optional(c.nginx_optional(original, 'shadowsocks', False), 'openvpn', False)
        self.assertEqual(disabled.count('return 503; # module-off'), 2)
        self.assertIn('# module-ovpn-off     listen 1012', disabled)
        self.assertNotIn('\n    listen 1012 ', disabled)
        for port in [10001,10002,10003,10005,10006,10007,10015]:
            self.assertIn(f'127.0.0.1:{port};', disabled)
        self.assertEqual(c.nginx_optional(c.nginx_optional(disabled, 'openvpn', True), 'shadowsocks', True), original)

    def test_status_with_mock_systemctl(self):
        with tempfile.TemporaryDirectory() as d:
            mock = Path(d) / 'systemctl'
            mock.write_text('''#!/bin/bash
case "$1" in
 show) case "${@: -1}" in udp-mini-1.service|udp-mini-2.service|udp-mini-3.service|apisellvpn.service) echo loaded;; *) echo not-found;; esac;;
 is-active) [[ "${@: -1}" == udp-mini-1.service ]];;
 list-unit-files) :;;
 *) exit 99;;
esac
''')
            mock.chmod(0o755)
            env = dict(os.environ, PATH=f'{d}:{os.environ["PATH"]}')
            def run(*args):
                return subprocess.run(['bash', str(ROOT/'Modules/service-manager'), *args], env=env, text=True, capture_output=True)
            self.assertEqual(run('status','udp-mini').stdout.strip(), 'ON (1 aktif)')
            self.assertEqual(run('status','api').stdout.strip(), 'OFF (terpasang)')
            self.assertEqual(run('status','openvpn').stdout.strip(), 'BELUM TERPASANG')
            self.assertEqual(run('active','api').returncode, 1)
            self.assertEqual(run('active','udp-mini').returncode, 0)


if __name__ == '__main__':
    unittest.main(verbosity=2)
