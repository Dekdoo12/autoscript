#!/bin/bash
# Use the distribution's auth/authpriv routing; SSH menu also reads journald.
set -e
if command -v rsyslogd >/dev/null 2>&1; then
    rsyslogd -N1
    systemctl enable --now rsyslog.service
    echo "Rsyslog aktif; konfigurasi dan izin log bawaan OS dipertahankan."
else
    systemctl is-active --quiet systemd-journald.service
    echo "Menggunakan systemd-journald untuk log SSH."
fi
