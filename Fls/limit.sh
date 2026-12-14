#!/bin/bash
REPOSLIM="https://raw.githubusercontent.com/Dekdoo12/autoscript/main/Fls/"
W="wget --timeout=15 --tries=2 -q"
LOCAL_FLS="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [[ ! -f "$LOCAL_FLS/vmess" && -f /opt/kizaru-modules/Fls/vmess ]]; then LOCAL_FLS=/opt/kizaru-modules/Fls; fi

# unduh ke file sementara; file lama hanya diganti kalau unduhan berhasil & tidak kosong
get() {
    local tmp; tmp=$(mktemp)
    if { if [[ -s "$LOCAL_FLS/$1" ]]; then cp "$LOCAL_FLS/$1" "$tmp"; else $W -O "$tmp" "${REPOSLIM}$1"; fi; } && [[ -s "$tmp" ]]; then
        sed -i 's/\r//' "$tmp"
        mv -f "$tmp" "$2"; chmod "$3" "$2"
        echo "   - $1 -> $2 OK"
    else
        rm -f "$tmp"
        echo "   ! gagal unduh $1, file lama dipertahankan"
        [[ -s "$2" ]] || return 1
    fi
}

echo "   - hentikan daemon limit"
systemctl stop limitvmess limitvless limittrojan limitshadowsocks >/dev/null 2>&1
mkdir -p /etc/xray /etc/limit/vmess /etc/limit/vless /etc/limit/trojan /etc/limit/shadowsocks

get limit-ip /usr/bin/limit-ip 755 || exit 1
for p in vmess vless trojan shadowsocks; do
    get limit${p}.service /etc/systemd/system/limit${p}.service 644 || exit 1
    get ${p} /etc/xray/limit.${p} 755 || exit 1
done

systemctl daemon-reload
for p in vmess vless trojan shadowsocks; do
    if [[ $p == shadowsocks ]] && ! grep -qE '^[[:space:]]*"protocol"[[:space:]]*:[[:space:]]*"shadowsocks"' /etc/xray/config.json; then
        systemctl disable --now limitshadowsocks >/dev/null 2>&1 || true
        echo "   - limitshadowsocks: OFF (modul tidak aktif)"
        continue
    fi
    systemctl enable limit${p} >/dev/null 2>&1
    systemctl restart limit${p}
    echo "   - limit${p}: $(systemctl is-active limit${p})"
done
