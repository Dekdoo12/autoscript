#!/bin/bash
# Shared, feature-scoped operations. No automatic install calls.
STATE=$BASE/state
SS=/etc/shadowsocks/optional-inbounds.json
XR=/etc/xray/config.json
NG=/etc/nginx/conf.d/xray.conf
REPO=${AUTOSCRIPT_REPO:-$(cat "$BASE/repo" 2>/dev/null)}
REPO=${REPO:-https://raw.githubusercontent.com/Dekdoo12/autoscript/main}; REPO=${REPO%/}
LOCAL=$(cat "$BASE/source" 2>/dev/null)
asset() { local rel=$1 dest=$2 tmp; tmp=$(mktemp) || return 1; if [[ -n $LOCAL && -f $LOCAL/$rel ]]; then cp "$LOCAL/$rel" "$tmp"; else curl -fLsS --retry 2 --connect-timeout 15 --max-time 120 "$REPO/$rel" -o "$tmp"; fi && [[ -s $tmp ]] && install -m "${3:-644}" "$tmp" "$dest"; local r=$?; rm -f "$tmp"; return "$r"; }
# Check ELF architecture before executing downloaded binaries; no ldd/execution.
optional_binary() {
    python3 - "$1" <<'PYELF'
import sys, struct
try:
    with open(sys.argv[1], "rb") as f:
        head=f.read(64)
    valid=(len(head)==64 and head[:6]==b'\x7fELF\x02\x01' and
           struct.unpack_from('<H',head,18)[0]==62 and
           struct.unpack_from('<H',head,16)[0] in (2,3))
except OSError:
    valid=False
if not valid:
    print("Binary tidak sesuai ELF Linux x86_64: "+sys.argv[1],file=sys.stderr)
    sys.exit(1)
PYELF
}
units() { case $1 in
 openvpn) printf '%s\n' openvpn-server@server-tcp.service openvpn-server@server-udp.service;;
 noobzvpn) echo noobzvpns.service;; slowdns) echo slowdns.service;; udp-custom) echo udp-custom.service;;
 udp-mini) printf '%s\n' udp-mini-{1,2,3}.service;; shadowsocks) echo limitshadowsocks.service;; api) echo apisellvpn.service;; esac; }
exists_unit() { [[ $(systemctl show -p LoadState --value "$1" 2>/dev/null) == loaded ]]; }
ss_present() { python3 "$LIB/ss-config.py" present "$XR" "$NG" "$SS" 2>/dev/null; }
installed() { case $1 in
 shadowsocks) [[ -d /etc/shadowsocks ]] || ss_present;;
 openvpn) [[ -d /etc/openvpn/server ]] && { [[ -f /etc/openvpn/server/server-tcp.conf ]] || [[ -f /etc/openvpn/server/server-udp.conf ]]; };;
 slowdns) [[ -d /etc/slowdns ]] || exists_unit slowdns.service;;
 udp-custom) [[ -e /root/udp/udp-custom ]] || exists_unit udp-custom.service;;
 udp-mini) [[ -e /usr/local/kyt/udp-mini ]] || exists_unit udp-mini-1.service;;
 noobzvpn) [[ -d /etc/noobzvpns ]] || command -v noobzvpns >/dev/null || exists_unit noobzvpns.service;;
 api) api_present;; esac; }
status() {
 local f=$1 u total=0 running=0 found=0 wanted
 wanted=$(cat "$STATE/$f" 2>/dev/null)
 if ! installed "$f"; then [[ $wanted == partial ]] && echo PARTIAL || echo 'NOT INSTALLED'; return; fi
 if [[ $f == shadowsocks ]]; then
    if ss_present; then systemctl is-active --quiet xray && systemctl is-active --quiet limitshadowsocks && echo ACTIVE || echo ERROR
    elif [[ -f $SS ]]; then echo INACTIVE; else echo PARTIAL; fi; return
 fi
 while read -r u; do ((total+=1)); exists_unit "$u" && ((found+=1)); systemctl is-active --quiet "$u" && ((running+=1)); done < <(units "$f")
 if ((found != total)); then echo PARTIAL; elif ((running == total)); then echo ACTIVE; elif ((running)) || [[ $wanted == partial ]]; then echo PARTIAL; elif [[ $wanted == active ]] || any_enabled "$f"; then echo ERROR; else echo INACTIVE; fi
}
any_enabled() { local u; while read -r u; do systemctl is-enabled --quiet "$u" && return 0; done < <(units "$1"); return 1; }
mark() { mkdir -p "$STATE" && printf '%s\n' "$2" > "$STATE/$1"; }
svc_on() { local u; systemctl daemon-reload || return; while read -r u; do systemctl enable --now "$u" || return; done < <(units "$1"); }
svc_off() { local u rc=0; while read -r u; do if exists_unit "$u"; then systemctl disable --now "$u" || rc=1; fi; done < <(units "$1"); return "$rc"; }
restart_feature() { local f=$1 u; [[ $f == shadowsocks ]] && { systemctl try-restart xray limitshadowsocks; return; }; while read -r u; do systemctl try-restart "$u" || return; done < <(units "$f"); }
fw() { local mode=$1 table=$2 chain=$3; shift 3; if [[ $mode == on ]]; then iptables -t "$table" -C "$chain" "$@" 2>/dev/null || iptables -t "$table" -I "$chain" "$@"; else while iptables -t "$table" -C "$chain" "$@" 2>/dev/null; do iptables -t "$table" -D "$chain" "$@" || return; done; fi; }
# Remove only rules matching the previous autoscript's optional port rules.
legacy_ports_off() { local proto=$1 p; shift; for p in "$@"; do fw off filter INPUT -p "$proto" --dport "$p" -j ACCEPT || return; done; netfilter-persistent save; }
slow_fw() { fw "$1" filter INPUT -p udp --dport 5300 -m comment --comment autoscript-slowdns -j ACCEPT && fw "$1" nat PREROUTING -p udp --dport 53 -m comment --comment autoscript-slowdns -j REDIRECT --to-ports 5300 && netfilter-persistent save; }
ovpn_fw() { local mode=$1; fw "$mode" filter INPUT -p tcp --dport 1194 -m comment --comment autoscript-openvpn -j ACCEPT && fw "$mode" filter INPUT -p udp --dport 2200 -m comment --comment autoscript-openvpn -j ACCEPT && fw "$mode" nat POSTROUTING -s 10.6.0.0/24 -m comment --comment autoscript-openvpn -j MASQUERADE && fw "$mode" nat POSTROUTING -s 10.7.0.0/24 -m comment --comment autoscript-openvpn -j MASQUERADE && netfilter-persistent save; }
# Old releases had untagged SlowDNS rules in rc.local and firewall. Remove only exact legacy signatures.
slow_legacy_off() { local i; if [[ -f /etc/rc.local ]]; then sed -i '\|^iptables -I INPUT -p udp --dport 5300 -j ACCEPT$|d; \|^iptables -t nat -I PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300$|d' /etc/rc.local; fi; fw off filter INPUT -p udp --dport 5300 -j ACCEPT || return; fw off nat PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 5300 || return; while read -r i; do [[ -z $i ]] || fw off nat PREROUTING -i "$i" -p udp --dport 53 -j REDIRECT --to-ports 5300 || return; done < <(ip -o link show | awk -F': ' '{print $2}' | cut -d@ -f1); netfilter-persistent save; }
ss_change() {
 local action=$1 tmp rc=0; tmp=$(mktemp -d) || return 1
 cp -a "$XR" "$tmp/x" && cp -a "$NG" "$tmp/n" || { rm -rf "$tmp"; return 1; }
 [[ ! -f $SS ]] || cp -a "$SS" "$tmp/s"
 python3 "$LIB/ss-config.py" "$action" "$XR" "$NG" "$SS" && /usr/local/bin/xray run -test -config "$XR" && nginx -t && systemctl restart xray && systemctl reload nginx || rc=1
 if ((rc)); then cp -a "$tmp/x" "$XR"; cp -a "$tmp/n" "$NG"; if [[ -f $tmp/s ]]; then cp -a "$tmp/s" "$SS"; else rm -f "$SS"; fi; systemctl restart xray; systemctl reload nginx; fi
 rm -rf "$tmp"; return "$rc"
}
ss_setup() { mkdir -p /etc/shadowsocks /etc/kyt/limit/shadowsocks/ip /etc/limit/shadowsocks || return; [[ -f /etc/shadowsocks/.shadowsocks.db ]] || printf '& plughin Account\n' >/etc/shadowsocks/.shadowsocks.db; if [[ ! -f $SS ]] && ! ss_present; then
    local secret; secret=$(openssl rand -hex 24) || return
    sed "s/1d1c1d94-6987-4658-a4dc-8821a30fe7e0/$secret/g" "$LIB/ss-template.json" >"$SS" || return
 fi
 [[ -x /etc/xray/limit.shadowsocks ]] || asset Fls/shadowsocks /etc/xray/limit.shadowsocks 755 || return
 [[ -f /etc/systemd/system/limitshadowsocks.service ]] || asset Fls/limitshadowsocks.service /etc/systemd/system/limitshadowsocks.service || return
 return 0; }
# Feature-specific installers
for module in openvpn noobzvpn slowdns udp-custom udp-mini shadowsocks api; do source "$LIB/$module.sh" || return 1; done
install_feature() { "install_${1//-/_}"; }
remove_feature() { "remove_${1//-/_}"; }
enable_feature() { local f=$1; case $f in
 shadowsocks) ss_setup && ss_change enable && svc_on "$f";;
 slowdns) svc_on "$f" && slow_legacy_off && slow_fw on;;
 api) enable_api;;
 openvpn) printf "net.ipv4.ip_forward=1\n" >/etc/sysctl.d/90-autoscript-openvpn.conf && sysctl -w net.ipv4.ip_forward=1 && ovpn_fw on && svc_on "$f";;
 *) svc_on "$f";; esac; }
disable_feature() { local f=$1; case $f in
 shadowsocks) svc_off "$f" && { if ss_present; then ss_change disable; else [[ -s $XR ]]; fi; };;
 slowdns) svc_off "$f" && slow_fw off && slow_legacy_off;;
 openvpn) svc_off "$f" && { if exists_unit openvpn.service; then systemctl disable --now openvpn.service; fi; } && ovpn_fw off && rm -f /etc/sysctl.d/90-autoscript-openvpn.conf;;
 *) svc_off "$f";; esac; }
run_action() {
 local act=$1 f=$2 st rc=0 confirm
 local lock_dir=${OPTIONAL_LOCK_DIR:-/run/lock}
 mkdir -p "$BASE" "$STATE" "$lock_dir" || return; chmod 700 "$BASE" "$STATE"
 ( flock -n 9 || { echo 'Operasi lain sedang berjalan'; return 1; }
 st=$(status "$f"); case $act in
  install) if [[ $st != 'NOT INSTALLED' ]]; then echo 'Sudah ada / parsial. Aktifkan atau hapus dahulu; data tidak ditimpa.'; return 1; fi
    mark "$f" partial
    if [[ $f == api ]]; then
      if install_feature "$f" && [[ $(status "$f") == ACTIVE ]]; then mark "$f" active
      else
        if ! installed "$f"; then rm -f "$STATE/$f"; fi
        echo 'Instalasi API gagal. Periksa pesan; program kandidat dibatalkan.'; return 1
      fi
    elif install_feature "$f" && enable_feature "$f" && [[ $(status "$f") == ACTIVE ]]; then mark "$f" active; else disable_feature "$f" >/dev/null 2>&1 || :; echo 'Instalasi gagal/parsial; service dihentikan sebisa mungkin. Gunakan Hapus setelah memeriksa log.'; return 1; fi;;
  update) [[ $f == api ]] || { echo 'Update terpisah hanya untuk API'; return 1; }
    installed "$f" || { echo 'Instal API terlebih dahulu'; return 1; }
    update_api || return 1
    if systemctl is-active --quiet apisellvpn.service; then mark "$f" active
    elif any_enabled "$f"; then echo 'API enabled tetapi tidak berjalan; periksa service.'
    else mark "$f" inactive; fi;;
  enable) installed "$f" || { echo 'Instal fitur terlebih dahulu'; return 1; }; enable_feature "$f" && [[ $(status "$f") == ACTIVE ]] && mark "$f" active || return 1;;
  disable) installed "$f" || { echo 'Fitur belum terpasang'; return 1; }; disable_feature "$f" && mark "$f" inactive || return 1;;
  uninstall) echo "PERINGATAN: data khusus $f akan dihapus permanen. Data bersama tidak dihapus."
    if [[ $f == api ]]; then echo 'Jurnal transaksi API juga dihapus. Selesaikan transaksi bot yang belum pasti sebelum melanjutkan.'; fi
    read -rp 'Ketik HAPUS untuk konfirmasi: ' confirm || return 1; [[ $confirm == HAPUS ]] || return 1
    if installed "$f"; then disable_feature "$f" || { echo 'Gagal menghentikan fitur, penghapusan dibatalkan'; return 1; }; fi
    remove_feature "$f" || { mark "$f" partial; return 1; }; systemctl daemon-reload || return 1
    if installed "$f"; then mark "$f" partial; echo 'Masih ada komponen terdeteksi'; return 1; fi
    rm -f "$STATE/$f";; esac
 ) 9>"$lock_dir/autoscript-optional.lock"
}
