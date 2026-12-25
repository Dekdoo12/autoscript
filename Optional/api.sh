#!/bin/bash
# Source API V1.7.0 (migrasi akun: export/import); installed only by explicit optional action.
# All managed program files live below one dedicated path. Configuration and journal are separate.
API_STAGE_PARENT=/opt
API_HOME=/opt/serversellvpn-autoscript
API_ENV=/etc/apisellvpn/autoscript.env
API_UNIT=/etc/systemd/system/apisellvpn.service
API_DROP=/etc/systemd/system/apisellvpn.service.d/90-autoscript-api.conf
API_JOURNAL=/var/lib/serversellvpn/transactions
API_LEGACY_DIRS=(/etc/apisellvpn /opt/apisellvpn /var/lib/apisellvpn /var/log/apisellvpn /root/apisellvpn)
API_LEGACY_FILES=(/root/apiserver /usr/local/bin/apisellvpn /usr/bin/apisellvpn /usr/local/sbin/apisellvpn /lib/systemd/system/apisellvpn.service)
API_SOURCE_SHA=9c5beed8aa2d236926a0f3f8fbb861aeb6a99785895ab99a378f888d01090102
API_NODE_VERSION=22.24.0
API_NODE_SHA=d97f6cf3dcda8aac8401ffc168b0e6b6debb387a10816752e40e4bc88de33fa2
api_present() {
 exists_unit apisellvpn.service || [[ -e $API_HOME || -e $API_ENV || -e $API_DROP || -e /root/apiserver || -e /etc/apisellvpn || -e /opt/apisellvpn ]]
}
api_version() { [[ -r $API_HOME/VERSION ]] && cat "$API_HOME/VERSION" || echo 'Legacy / belum terpasang'; }
api_require_helpers() {
 local f
 for f in ssh-account-safe ssh-monitor xray-account autoscript_unlock.py; do
  [[ -f /usr/local/sbin/$f ]] || { echo "Helper $f belum tersedia. Update Script (8) dahulu."; return 1; }
 done
}
api_prepare() {
 local dst=$1 file hash
 api_require_helpers || return 1
 [[ $(uname -m) == x86_64 ]] || { echo 'Runtime API tahap ini hanya untuk Linux x86_64.'; return 1; }
 for file in python3 curl tar xz sha256sum timeout; do command -v "$file" >/dev/null || { echo "Prasyarat tidak ada: $file"; return 1; }; done
 asset Optional/api-source.zip "$dst/source.zip" || return 1
 printf '%s  %s\n' "$API_SOURCE_SHA" "$dst/source.zip" | sha256sum -c - || return 1
 python3 - "$dst" <<'PY'
import ast, pathlib, zipfile, stat, sys, subprocess
p=pathlib.Path(sys.argv[1])
expected={'api.js','account_bridge.py','account_maintenance.py','reseller_ctl.py','transaction_bridge.py','backfill-ssh-db.sh','sync-limit-ip.sh','VERSION','package.json'}
expected.update(f'{a}_{kind}.sh' for a in ('create','delete','renew','trial') for kind in ('ssh','vmess','vless','trojan'))
with zipfile.ZipFile(p/'source.zip') as z:
    infos=z.infolist()
    if len(infos)!=len(expected) or set(z.namelist())!=expected:
        raise SystemExit('Isi paket API tidak sesuai')
    for i in infos:
        if i.is_dir() or stat.S_ISLNK(i.external_attr >> 16) or i.file_size>1024*1024:
            raise SystemExit('Entry paket API tidak valid')
        data=z.read(i)
        if i.filename.endswith('.py'): ast.parse(data,filename=i.filename)
        out=p/i.filename
        out.write_bytes(data)
        if out.suffix=='.sh':
            subprocess.run(['bash','-n',str(out)],check=True)
            out.chmod(0o700)
PY
 [[ $? == 0 ]] || return 1
 rm -f "$dst/source.zip" || return 1
 # Runtime isolated; do not replace system Node used by the bot. Pinned official x64 SHA256.
 file="node-v$API_NODE_VERSION-linux-x64.tar.xz"
 curl -fLsS --retry 2 --connect-timeout 15 --max-time 300 "https://nodejs.org/dist/v$API_NODE_VERSION/$file" -o "$dst/$file" || return 1
 printf '%s  %s\n' "$API_NODE_SHA" "$dst/$file" | sha256sum -c - || return 1
 mkdir "$dst/runtime" || return 1
 tar -xJf "$dst/$file" -C "$dst/runtime" --strip-components=1 --no-same-owner || return 1
 rm -f "$dst/$file" || return 1
 "$dst/runtime/bin/node" --check "$dst/api.js" || return 1
 # Install runtime dependencies only in dedicated program dir; no lifecycle scripts.
 (cd "$dst" && export PATH="$dst/runtime/bin:$PATH" && timeout 300 npm install --registry https://registry.npmjs.org/ --ignore-scripts --no-audit --no-fund --omit=dev --cache "$dst/.npm-cache" && node -e 'require("express")') || return 1
 rm -rf "$dst/.npm-cache" || return 1
}
api_check_auth() {
 # No credentials are printed. Read-only loopback challenge, no account mutation.
 python3 - <<'PY'
import urllib.request, urllib.error, ssl, time, json
for _ in range(15):
    for scheme in ('http','https'):
        try:
            op=urllib.request.build_opener(urllib.request.ProxyHandler({}),urllib.request.HTTPSHandler(context=ssl._create_unverified_context()))
            op.open(scheme+'://127.0.0.1:5888/checkuser',timeout=1).close()
        except urllib.error.HTTPError as e:
            try:
                if e.code==403 and json.load(e).get('message')=='Unauthorized': raise SystemExit(0)
            except (ValueError,OSError): pass
        except (OSError,ValueError): pass
    time.sleep(1)
raise SystemExit('API tidak menjawab challenge lokal (port 5888 / AUTH_KEY / TLS).')
PY
}
api_env_fingerprint() {
 local pid
 pid=$(systemctl show -p MainPID --value apisellvpn.service) || return 1
 [[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
 python3 - "$pid" <<'PYENV'
import sys, hashlib
try:
    env=dict(x.split(b'=',1) for x in open('/proc/'+sys.argv[1]+'/environ','rb').read().split(b'\0') if b'=' in x)
    if not env.get(b'AUTH_KEY'): raise ValueError()
    h=hashlib.sha256()
    for k in (b'AUTH_KEY',b'VPN_API_REQUIRE_TX',b'VPN_API_TLS_CERT',b'VPN_API_TLS_KEY',b'HARD_MAX_IP'):
        h.update(k+b'='+env.get(k,b'')+b'\0')
    print(h.hexdigest())
except (OSError,ValueError):
    sys.exit('AUTH_KEY service tidak dapat diverifikasi.')
PYENV
}
api_probe() {
 local pid exe
 systemctl is-active --quiet apisellvpn.service || return 1
 pid=$(systemctl show -p MainPID --value apisellvpn.service) || return 1
 [[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
 exe=$(readlink -f "/proc/$pid/exe") || return 1
 [[ $exe == "$API_HOME/runtime/bin/node" ]] || { echo 'PID API bukan runtime yang baru.'; return 1; }
 api_check_auth
}
api_install_unit() {
 cat > "$API_UNIT" <<UNIT
[Unit]
Description=ServerSellVPN API (autoscript)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=$API_HOME
EnvironmentFile=$API_ENV
ExecStart=$API_HOME/runtime/bin/node $API_HOME/api.js
Restart=on-failure
RestartSec=5
TimeoutStopSec=190

[Install]
WantedBy=multi-user.target
UNIT
 chmod 644 "$API_UNIT"
}
api_install_dropin() {
 mkdir -p "$(dirname "$API_DROP")" || return 1
 cat > "$API_DROP" <<UNIT
[Service]
ExecStart=
ExecStart=$API_HOME/runtime/bin/node $API_HOME/api.js
WorkingDirectory=$API_HOME
UNIT
 chmod 644 "$API_DROP"
}
api_legacy_compatible() {
 local type user fragment
 type=$(systemctl show -p Type --value apisellvpn.service) || return 1
 user=$(systemctl show -p User --value apisellvpn.service) || return 1
 fragment=$(systemctl show -p FragmentPath --value apisellvpn.service) || return 1
 [[ $type == simple || $type == exec ]] && [[ -z $user || $user == root || $user == 0 ]] && [[ -f $fragment ]] || { echo 'Unit API legacy tidak standar; migrasi otomatis dibatalkan.'; return 1; }
 # Avoid changing custom service hooks, credentials or sandboxing without review.
 local prop
 for prop in ExecStartPre ExecStartPost ExecStop ExecStopPost RootDirectory RootImage; do
  [[ -z $(systemctl show -p "$prop" --value apisellvpn.service) ]] || { echo "Unit legacy memiliki $prop; perlu review manual."; return 1; }
 done
 [[ ! -e $API_DROP && ! -L $API_DROP ]] || return 1
}
api_fresh_key() {
 local key
 read -rsp 'Masukkan AUTH_KEY yang akan dipakai bot: ' key || return 1
 echo
 [[ $key =~ ^[A-Za-z0-9._~:+/@=-]{8,256}$ ]] || { echo 'Key wajib 8-256 karakter; tanpa spasi/quote.'; return 1; }
 install -d -m 700 "$(dirname "$API_ENV")" || return 1
 (umask 077; printf 'AUTH_KEY=%s\n' "$key" > "$API_ENV") || return 1
 chmod 600 "$API_ENV"
}
# Prepare before stopping the service; retain config and journal; rollback program on failure.
api_deploy() (
 local mode=$1 stage old active=0 legacy=0 unit_created=0 drop_created=0 env_created=0 moved=0 candidate=0 committed=0
 local confirm fingerprint= newfinger= stopped=0 leftover
 for leftover in "$API_STAGE_PARENT"/.serversellvpn-stage.*; do
  if [[ -e $leftover || -L $leftover ]]; then
   echo "Ada staging API tersisa: $leftover. Periksa hasil update sebelumnya dan salinan program; jangan hapus sebelum verifikasi."
   return 1
  fi
 done
 [[ ! -L $API_HOME ]] || { echo 'Path program API symlink; deployment dibatalkan.'; return 1; }
 if [[ -e $API_HOME && ! -f $API_HOME/VERSION ]]; then
  echo 'Direktori program API tidak memiliki VERSION; jangan timpa data yang tidak dikenali.'; return 1
 fi
 if [[ $mode == update ]]; then
  exists_unit apisellvpn.service || { echo 'Service API tidak ditemukan. Periksa instalasi parsial.'; return 1; }
  if [[ ! -f $API_HOME/VERSION ]]; then api_legacy_compatible || return 1; legacy=1; fi
  systemctl is-active --quiet apisellvpn.service && active=1
  if ((legacy && !active)); then
   echo 'Aktifkan API legacy dahulu agar AUTH_KEY dan respons dapat diverifikasi saat migrasi.'; return 1
  fi
  if ((active)); then fingerprint=$(api_env_fingerprint) || return 1; fi
  echo 'Update API akan menghentikan API sementara. Pastikan transaksi bot tidak berjalan.'
  read -rp 'Lanjut? [y/N] ' confirm || return 1
  [[ $confirm == y || $confirm == Y ]] || return 1
 else
  [[ ! -e $API_HOME && ! -e $API_UNIT && ! -e $API_ENV && ! -e $API_DROP ]] || return 1
 fi
 # Stage on the same filesystem; no program replacement until all validation passes.
 stage=$(mktemp -d "$API_STAGE_PARENT/.serversellvpn-stage.XXXXXX") || return 1
 old="$stage/previous"
 mkdir "$stage/program" || { rm -rf "$stage"; return 1; }
 rollback() {
  local rc=$?
  trap - EXIT
  if (( !committed )); then
   if (( candidate || moved || unit_created || drop_created )); then systemctl stop apisellvpn.service >/dev/null 2>&1 || :; fi
   if (( candidate )); then rm -rf "$API_HOME"; fi
   if (( moved )); then mv "$old" "$API_HOME" || { echo "Rollback file gagal; salinan tersimpan di $old"; exit 1; }; fi
   if (( drop_created )); then rm -f "$API_DROP"; fi
   if (( unit_created )); then systemctl disable apisellvpn.service >/dev/null 2>&1 || :; rm -f "$API_UNIT"; fi
   if (( env_created )); then rm -f "$API_ENV"; rmdir "$(dirname "$API_ENV")" 2>/dev/null || :; fi
   systemctl daemon-reload >/dev/null 2>&1 || :
   if (( active && stopped )); then systemctl start apisellvpn.service || { echo 'Rollback service gagal; periksa systemctl status apisellvpn.'; rc=1; }; fi
  fi
  rm -rf "$stage"
  exit "$rc"
 }
 trap rollback EXIT
 trap 'exit 130' INT TERM
 api_prepare "$stage/program" || exit 1
 if [[ $mode == install ]]; then
  env_created=1; api_fresh_key || exit 1
 fi
 if ((active)); then stopped=1; systemctl stop apisellvpn.service || exit 1; fi
 if [[ -e $API_HOME ]]; then mv "$API_HOME" "$old" || exit 1; moved=1; fi
 mv "$stage/program" "$API_HOME" || exit 1; candidate=1
 if [[ $mode == install ]]; then unit_created=1; api_install_unit || exit 1
 elif ((legacy)); then drop_created=1; api_install_dropin || exit 1; fi
 systemctl daemon-reload || exit 1
 if [[ $mode == install ]]; then
  systemctl enable --now apisellvpn.service && api_probe || exit 1
 elif ((active)); then
  systemctl start apisellvpn.service && api_probe || exit 1
  newfinger=$(api_env_fingerprint) || exit 1
  [[ $newfinger == "$fingerprint" ]] || { echo 'AUTH_KEY atau pengaturan environment berbeda; rollback.'; exit 1; }
 fi
 committed=1
 echo "API V$(api_version) siap. Konfigurasi dan jurnal dipertahankan."
)
install_api() { api_deploy install; }
update_api() { api_deploy update; }
enable_api() {
 svc_on api || return 1
 if [[ -f $API_HOME/VERSION ]]; then
  api_probe || { svc_off api; return 1; }
 fi
}
remove_api() {
 # User explicitly confirmed permanent removal. No shared VPN data / dependencies removed.
 rm -rf -- "$API_HOME" "$API_JOURNAL" "${API_LEGACY_DIRS[@]}" "$(dirname "$API_DROP")" || return
 rm -f -- "$API_ENV" "$API_UNIT" "${API_LEGACY_FILES[@]}" || return
 rmdir "$(dirname "$API_JOURNAL")" 2>/dev/null || :
 echo 'Path API yang diketahui sudah dihapus. Node sistem, akun VPN dan bot tidak dihapus; lokasi legacy custom perlu audit tersendiri.'
}
