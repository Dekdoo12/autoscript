#!/bin/bash
# Copy only assets needed for later optional installs; local package is authoritative.
set -e
src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
dst=/opt/kizaru-modules
install -d -m 700 "$dst" "$dst/Modules" "$dst/Cfg" "$dst/Fls" "$dst/Vpn" "$dst/Bot" "$dst/Cdy"
for f in Modules/config.py Modules/account-status.sh Modules/service-manager Modules/deploy.sh Cfg/config.json Cfg/tun.conf Cfg/slowdns.sh Cfg/m-noobz Fls/udp-mini Fls/udp-mini-1.service Fls/udp-mini-2.service Fls/udp-mini-3.service Fls/limit.sh Fls/limit-ip Fls/vmess Fls/vless Fls/trojan Fls/shadowsocks Fls/limitvmess.service Fls/limitvless.service Fls/limittrojan.service Fls/limitshadowsocks.service Vpn/openvpn Vpn/vpn.zip Bot/kyt.sh Bot/bot.zip Bot/kyt.zip Cdy/menu.zip update.sh; do
    if [[ "$src" != "$dst" ]]; then install -m 600 "$src/$f" "$dst/$f"; fi
done
install -m 755 "$dst/Modules/service-manager" /usr/local/sbin/service-manager
