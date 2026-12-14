#!/bin/bash
# Distro-independent rsyslog drop-in. Do not rewrite packaged configuration.
set -euo pipefail
command -v rsyslogd >/dev/null
install -d -m 755 /etc/rsyslog.d
owner=root
getent passwd syslog >/dev/null && owner=syslog
if [[ ! -e /var/log/auth.log ]]; then
    install -m 640 -o "$owner" -g adm /dev/null /var/log/auth.log
fi
path=/etc/rsyslog.d/10-kizaru-dropbear.conf
# Use a standalone filter before the distro auth selector to avoid duplicate entries.
tmp=$(mktemp /etc/rsyslog.d/.kizaru.XXXXXXXX)
trap 'rm -f -- "$tmp"' EXIT
cat > "$tmp" <<'RULE'
if $programname == "dropbear" then {
    action(type="omfile" file="/var/log/auth.log")
    stop
}
RULE
chmod 644 "$tmp"
created=0
if [[ -e $path ]]; then
    cmp -s "$tmp" "$path" || echo 'Konfigurasi Dropbear custom dipertahankan.' >&2
else
    mv -f "$tmp" "$path"
    created=1
fi
if ! rsyslogd -N1; then
    echo 'Validasi rsyslog gagal; konfigurasi baru tidak diaktifkan.' >&2
    if ((created)); then rm -f "$path"; fi
    exit 1
fi
systemctl enable --now rsyslog
systemctl restart rsyslog
