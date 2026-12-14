#!/usr/bin/env python3
"""Text-preserving optional protocol switches; Xray's # markers are account API."""
import argparse
import json
import re
from pathlib import Path


def uncomment(text):
    # Only full-line # comments are present in the shipped Xray config.
    return re.sub(r'(?m)^\s*#[^\n]*', lambda m: ''.join('\n' if c == '\n' else ' ' for c in m[0]), text)


def inbounds(text):
    clean = uncomment(text)
    match = re.search(r'"inbounds"\s*:\s*\[', clean)
    if not match:
        raise ValueError('inbounds tidak ditemukan')
    start = match.end()
    i = start
    items = []
    decoder = json.JSONDecoder()
    while True:
        while i < len(clean) and clean[i].isspace():
            i += 1
        if clean[i] == ']':
            return start, i, items
        begin = i
        obj, i = decoder.raw_decode(clean, i)
        items.append((obj, text[begin:i]))
        while clean[i].isspace():
            i += 1
        if clean[i] == ',':
            i += 1
        elif clean[i] != ']':
            raise ValueError('pemisah inbound tidak valid')


def shadow(text, template, enabled):
    start, end, items = inbounds(text)
    # Derive template anchor from the existing stock VMess anchor when rotated.
    # Never change the managed client rows or custom inbound settings.
    dummy = '1d1c1d94-6987-4658-a4dc-8821a30fe7e0'
    vm = [obj for obj, raw in items if obj.get('protocol') == 'vmess']
    seeds = [obj.get('settings', {}).get('clients', [{}])[0].get('id') for obj in vm if obj.get('settings', {}).get('clients') and not obj['settings']['clients'][0].get('email')]
    if len(seeds)==2 and seeds[0]==seeds[1] and isinstance(seeds[0],str) and re.fullmatch(r'[a-fA-F0-9-]{36}',seeds[0]):
        template=template.replace(dummy,seeds[0])
    ss = [item for item in items if item[0].get('protocol') == 'shadowsocks']
    dynamic = any(obj.get('tag')=='api' and obj.get('listen')=='/run/kizaru-xray-api/api.sock,0600' for obj,raw in items)
    def ss_tag(obj):
        return {'10004':'kizaru-shadowsocks-ws','10008':'kizaru-shadowsocks-grpc'}.get(str(obj.get('port')))
    def compare(obj):
        obj=dict(obj)
        if dynamic and obj.get('tag')==ss_tag(obj): obj.pop('tag',None)
        return obj
    if enabled and ss:
        if len(ss) != 2:
            raise ValueError('inbound Shadowsocks tidak lengkap; periksa manual')
        return text
    if not enabled and not ss:
        return text
    if not enabled:
        for obj, raw in ss:
            if re.search(r'(?m)^#!#\s', raw) or any(c.get('email') for c in obj.get('settings', {}).get('clients', [])):
                raise ValueError('masih ada akun Shadowsocks; migrasikan akun sebelum menonaktifkan')
            # Do not discard custom inbound credentials or settings.
        original = [obj for obj, raw in inbounds(template)[2] if obj.get('protocol') == 'shadowsocks']
        if [compare(obj) for obj, raw in ss] != original:
            raise ValueError('inbound Shadowsocks berbeda dari template; nonaktifkan secara manual agar data tidak hilang')
        items = [item for item in items if item[0].get('protocol') != 'shadowsocks']
    else:
        for pos, item in enumerate(inbounds(template)[2]):
            if item[0].get('protocol') == 'shadowsocks':
                if dynamic:
                    obj,raw=item; tag=ss_tag(obj)
                    if not tag or obj.get('tag'): raise ValueError('Template SS custom')
                    obj=dict(obj,tag=tag); raw=raw.replace('{','{\n        "tag": "'+tag+'",',1); item=(obj,raw)
                items.insert(min(pos, len(items)), item)
    result = text[:start] + '\n      ' + ',\n      '.join(raw for _, raw in items) + '\n  ' + text[end:]
    json.loads(uncomment(result))
    return result


def ovpn_tun(text, enabled):
    # Keep SSH entries and local customizations intact; toggle only original OVPN entry.
    pattern = r'(?m)^# // OpenVPN[^\n]*\n(?:#? ?- target_host: 127\.0\.0\.1\n#? *target_port: 1194\n#? *listen_port: 10012\n?)'
    match = re.search(pattern, text)
    if not match:
        if enabled and 'listen_port: 10012' not in text:
            return text.rstrip() + '\n\n# // OpenVPN\n- target_host: 127.0.0.1\n  target_port: 1194\n  listen_port: 10012\n'
        if not enabled and 'listen_port: 10012' in text:
            raise ValueError('konfigurasi OpenVPN custom; periksa tun.conf manual')
        return text
    lines = match[0].splitlines(keepends=True)
    body = [line[2:] if line.startswith('# ') else line for line in lines[1:]]
    return text[:match.start()] + lines[0] + ''.join(body if enabled else ['# ' + l for l in body]) + text[match.end():]


def nginx_optional(text, protocol, enabled):
    if protocol == 'openvpn':
        # Dedicated 1012 server belongs only to OpenVPN. Keep it as reversible
        # comments, so OFF has no listening socket on 1012 at all.
        if enabled:
            text = re.sub(r'(?m)^# module-ovpn-off ', '', text)
        else:
            servers = list(re.finditer(r'(?m)^server\s*\{.*?^\}', text, re.S | re.M))
            for match in reversed(servers):
                block = match.group(0)
                if re.search(r'(?m)^\s*listen\s+1012(?:\s|;)', block) and '127.0.0.1:10012;' in block:
                    text = text[:match.start()] + '\n'.join('# module-ovpn-off ' + line for line in block.split('\n')) + text[match.end():]
        # Older custom installations can contain a different OVPN location;
        # disable its upstream as well rather than editing unrelated routes.
    ports = {'shadowsocks': ('10004', '10008'), 'openvpn': ('10012',)}[protocol]
    for port in ports:
        if enabled:
            text = re.sub(r'(?m)^(\s*)return 503; # module-off (.*127\.0\.0\.1:' + port + r';)\s*$', r'\1\2', text)
        else:
            text = re.sub(r'(?m)^([ \t]*)((?:proxy_pass http|grpc_pass grpc)://127\.0\.0\.1:' + port + r';)[ \t]*$', r'\1return 503; # module-off \2', text)
    return text


def main():
    p = argparse.ArgumentParser()
    p.add_argument('kind', choices=['shadow', 'tun', 'nginx-ss', 'nginx-ovpn', 'has-shadow'])
    p.add_argument('file', type=Path)
    p.add_argument('mode', nargs='?', choices=['on', 'off'])
    p.add_argument('--template', type=Path)
    a = p.parse_args()
    text = a.file.read_text()
    if a.kind == 'has-shadow':
        return 0 if any(o.get('protocol') == 'shadowsocks' for o, _ in inbounds(text)[2]) else 1
    enabled = a.mode == 'on'
    if a.kind == 'shadow':
        result = shadow(text, a.template.read_text(), enabled)
    elif a.kind == 'tun':
        result = ovpn_tun(text, enabled)
    else:
        result = nginx_optional(text, 'shadowsocks' if a.kind == 'nginx-ss' else 'openvpn', enabled)
    if result != text:
        a.file.write_text(result)
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (ValueError, OSError, IndexError, AttributeError) as exc:
        print(f'Konfigurasi ditolak: {exc}', file=__import__('sys').stderr)
        raise SystemExit(2)
