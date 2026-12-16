#!/bin/bash
# Core quota only. Shadowsocks is installed/managed by optional-features.
repo=${AUTOSCRIPT_REPO:-$(cat /etc/autoscript-optional/repo 2>/dev/null)}
repo=${repo:-https://raw.githubusercontent.com/Dekdoo12/autoscript/main}; repo=${repo%/}
local_source=${AUTOSCRIPT_SOURCE:-$(cat /etc/autoscript-optional/source 2>/dev/null)}
get() { local tmp rc; tmp=$(mktemp) || return; if [[ -n $local_source && -f $local_source/Fls/$1 ]]; then cp "$local_source/Fls/$1" "$tmp"; else wget --timeout=15 --tries=2 -q -O "$tmp" "$repo/Fls/$1"; fi && [[ -s $tmp ]] && sed -i 's/\r//' "$tmp" && install -m "$3" "$tmp" "$2"; rc=$?; rm -f "$tmp"; return "$rc"; }
mkdir -p /etc/xray /etc/limit/{vmess,vless,trojan}
get limit-ip /usr/bin/limit-ip 755 || exit 1
for p in vmess vless trojan; do get "limit$p.service" "/etc/systemd/system/limit$p.service" 644 && get "$p" "/etc/xray/limit.$p" 755 || exit 1; done
systemctl daemon-reload || exit 1
for p in vmess vless trojan; do systemctl enable "limit$p" >/dev/null 2>&1 && systemctl restart "limit$p" || exit 1; done
