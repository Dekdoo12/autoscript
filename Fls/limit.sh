#!/bin/bash
# Stage 3: one worker; preserve old per-protocol enable/disable selection on migration.
set -euo pipefail
LOCAL_FLS="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [[ ! -f "$LOCAL_FLS/xray-backend.py" ]]; then LOCAL_FLS=/opt/kizaru-modules/Fls; fi
mkdir -p /etc/xray /etc/limit/{vmess,vless,trojan,shadowsocks}
# The updater passes previous state captured before stopping legacy services.
if [[ ! -f /etc/xray/.kizaru-quota-settings.json ]]; then
    python3 - "${KIZARU_PREVIOUS_UNITS:-}" <<'PYSET'
import json,sys,os,tempfile
from pathlib import Path
p=Path('/etc/xray/.kizaru-quota-settings.json')
protocols=('vmess','vless','trojan','shadowsocks')
if sys.argv[1]:
    rows={line.split()[0]:line.split()[1:] for line in Path(sys.argv[1]).read_text().splitlines() if len(line.split())==3}
    legacy=any(rows.get('limit'+n,['unknown','not-found'])[1] not in ('not-found','unknown') for n in protocols)
    quota=[n for n in protocols if not legacy or any(x in ('active','enabled','enabled-runtime') for x in rows.get('limit'+n,[]))]
    # SS OFF on stage 4 is an absence of inbound, not a permanent quota policy.
    if not any('shadowsocks' in line and 'protocol' in line for line in Path('/etc/xray/config.json').read_text().splitlines()) and any(n in quota for n in protocols[:3]): quota.append('shadowsocks')
    ip=[n for n,u in zip(protocols,('vmip','vlip','trip','ssip')) if any(x in ('active','enabled','enabled-runtime') for x in rows.get(u,[]))]
else: quota=list(protocols); ip=[]
fd,tmp=tempfile.mkstemp(dir=p.parent,prefix='.quota-settings-')
with os.fdopen(fd,'w') as f: json.dump({'quota':sorted(set(quota)),'ip':ip,'dynamic':os.environ.get('KIZARU_DYNAMIC_FRESH')=='1'},f); f.write('\n'); f.flush(); os.fsync(f.fileno())
os.replace(tmp,p)
PYSET
fi
# Disable both old quota and IP units, if present. Legacy paths retained for compatibility.
for u in limitvmess limitvless limittrojan limitshadowsocks vmip vlip trip ssip; do
    if [[ $(systemctl show -p LoadState --value "$u.service" 2>/dev/null || true) == loaded ]]; then
        systemctl disable --now "$u.service" || exit 1
    fi
done
install -m 755 "$LOCAL_FLS/xray-backend.py" /usr/local/sbin/kizaru-xray
install -m 755 "$LOCAL_FLS/limit-ip" /usr/bin/limit-ip
# Replace legacy entrypoints with a harmless message, not extra pollers.
for p in vmess vless trojan shadowsocks; do
    install -m 755 "$LOCAL_FLS/$p" "/etc/xray/limit.$p"
    install -m 644 "$LOCAL_FLS/limit$p.service" "/etc/systemd/system/limit$p.service"
done
install -m 644 "$LOCAL_FLS/xray-quota.service" /etc/systemd/system/xray-quota.service
systemctl daemon-reload
systemctl enable xray-quota.service
systemctl restart xray-quota.service
systemctl is-active --quiet xray-quota.service
