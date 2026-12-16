#!/bin/bash
# Core quota only. Shadowsocks is installed/managed by optional-features.
repo=${AUTOSCRIPT_REPO:-$(cat /etc/autoscript-optional/repo 2>/dev/null)}
repo=${repo:-https://raw.githubusercontent.com/Dekdoo12/autoscript/main}; repo=${repo%/}
local_source=${AUTOSCRIPT_SOURCE:-$(cat /etc/autoscript-optional/source 2>/dev/null)}
get() { local tmp rc; tmp=$(mktemp) || return; if [[ -n $local_source && -f $local_source/Fls/$1 ]]; then cp "$local_source/Fls/$1" "$tmp"; else wget --timeout=15 --tries=2 -q -O "$tmp" "$repo/Fls/$1"; fi && [[ -s $tmp ]] && sed -i 's/\r//' "$tmp" && install -m "$3" "$tmp" "$2"; rc=$?; rm -f "$tmp"; return "$rc"; }

mkdir -p /etc/xray /etc/limit/{vmess,vless,trojan} || exit 1
get limit-ip /usr/bin/limit-ip 755 || exit 1
declare -A was_active fresh
for p in vmess vless trojan; do
    u="limit$p"
    [[ -f "/etc/systemd/system/$u.service" ]] || fresh[$u]=1
    systemctl is-active --quiet "$u" && was_active[$u]=1
    get "$u.service" "/etc/systemd/system/$u.service" 644 && get "$p" "/etc/xray/limit.$p" 755 || exit 1
done
for u in vmip vlip trip; do
    systemctl is-active --quiet "$u" && was_active[$u]=1
    get "$u.service" "/etc/systemd/system/$u.service" 644 || exit 1
done
systemctl daemon-reload || exit 1
for p in vmess vless trojan; do
    u="limit$p"
    if [[ ${fresh[$u]} == 1 ]]; then
        systemctl enable --now "$u" || exit 1
    elif [[ ${was_active[$u]} == 1 ]]; then
        systemctl restart "$u" || exit 1
    fi
done
# IP limits remain disabled on fresh installs; only restart existing active units.
for u in vmip vlip trip; do
    if [[ ${was_active[$u]} == 1 ]]; then systemctl restart "$u" || exit 1; fi
done
exit 0
