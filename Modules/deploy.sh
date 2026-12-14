#!/bin/bash
# Copy only assets needed for later optional installs; local package is authoritative.
set -e
src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
dst=/opt/kizaru-modules
install -d -m 700 "$dst" "$dst/Modules" "$dst/Cfg" "$dst/Fls" "$dst/Vpn" "$dst/Bot" "$dst/Cdy" "$dst/Security"
files=(Cfg/nginx.conf Cfg/xray.conf Cfg/haproxy.cfg Modules/network.py Modules/firewall.sh Modules/resource.py Modules/info.py Modules/net-client.sh Modules/account-api.py Modules/sellvpn-install.py Security/sellvpn-drive.conf Modules/account-templates.json Modules/bot-ssh.py Modules/bot-sync.py Modules/config.py Modules/account-status.sh Modules/service-manager Modules/deploy.sh Cfg/config.json Cfg/tun.conf Cfg/slowdns.sh Cfg/m-noobz Fls/ssh-sessions.py Fls/ssh-profile.py Fls/ssh-ws-repair Fls/ws Fls/ws.service Fls/udp-mini Fls/udp-mini-1.service Fls/udp-mini-2.service Fls/udp-mini-3.service Fls/limit.sh Fls/xray-backend.py Fls/xray-quota.service Fls/limit-ip Fls/vmess Fls/vless Fls/trojan Fls/shadowsocks Fls/limitvmess.service Fls/limitvless.service Fls/limittrojan.service Fls/limitshadowsocks.service Vpn/openvpn Vpn/vpn.zip Bot/kyt.sh Bot/bot.zip Bot/kyt.zip Cdy/menu.zip update.sh Security/verify.sh Security/upstream-auto.sh Security/acme.allowed_signers Security/safe-archive.py Security/legacy-zip.py Security/backup-manager Security/upstream.sha256.example Security/upstream.sha256)
for f in "${files[@]}"; do
    if [[ "$src" != "$dst" ]]; then install -m 600 "$src/$f" "$dst/$f"; fi
done
install -m 755 "$dst/Modules/service-manager" /usr/local/sbin/service-manager

# The cache is a subset of the already verified release, not a new trust source.
(cd "$dst" && sha256sum "${files[@]}" > Security/SHA256SUMS)
install -m 755 "$dst/Security/backup-manager" /usr/local/sbin/kizaru-backup

# Stage 2: install shared SSH monitor and verified explicit WS repair.
install -m 755 "$dst/Fls/ssh-sessions.py" /usr/local/sbin/kizaru-ssh-sessions
install -m 755 "$dst/Fls/ssh-ws-repair" /usr/local/sbin/kizaru-ssh-ws-repair

# Stage 3 account/usage backend, also installed by limit.sh.
install -m 755 "$dst/Fls/xray-backend.py" /usr/local/sbin/kizaru-xray

# Stage 5: explicit maintenance commands; no live changes during update.
install -m 755 "$dst/Modules/network.py" /usr/local/sbin/kizaru-network
install -m 755 "$dst/Modules/firewall.sh" /usr/local/sbin/kizaru-firewall

# Stage 6: resource maintenance, no cron/swap edits during update.
install -m 755 "$dst/Modules/resource.py" /usr/local/sbin/kizaru-resource

# Stage 7: on-demand cache, monitoring and root-only account/bot integration.
install -m 755 "$dst/Modules/info.py" /usr/local/sbin/kizaru-info
install -m 755 "$dst/Modules/account-api.py" /usr/local/sbin/kizaru-account-api
install -m 755 "$dst/Modules/bot-ssh.py" /usr/local/sbin/kizaru-bot-ssh
install -m 755 "$dst/Modules/bot-sync.py" /usr/local/sbin/kizaru-bot-sync
