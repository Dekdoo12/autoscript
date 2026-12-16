#!/bin/bash
install_api() {
 local tmp rc
 tmp=$(mktemp) || return
 curl -fLsS --retry 2 --connect-timeout 15 --max-time 120 'https://drive.google.com/uc?export=download&id=1N6iGa4XC_yk-81oEih9ujj2lYFU2XNpL' -o "$tmp" || { rm -f "$tmp"; return 1; }
 if [[ $(head -c4 "$tmp") != $'\x7fELF' && $(head -c2 "$tmp") != '#!' ]]; then echo 'Installer API tidak valid / URL berubah'; rm -f "$tmp"; return 1; fi
 if [[ $(head -c4 "$tmp") == $'\x7fELF' ]]; then optional_binary "$tmp" || { rm -f "$tmp"; return 1; }; fi
 install -m 700 "$tmp" /root/apiserver || { rm -f "$tmp"; return 1; }; rm -f "$tmp"
 (cd /root && ./apiserver apisellvpn)
}
remove_api() {
 rm -rf /etc/apisellvpn /opt/apisellvpn /var/lib/apisellvpn /var/log/apisellvpn /root/apisellvpn /etc/systemd/system/apisellvpn.service.d || return
 rm -f /root/apiserver /usr/local/bin/apisellvpn /usr/bin/apisellvpn /usr/local/sbin/apisellvpn /etc/systemd/system/apisellvpn.service /lib/systemd/system/apisellvpn.service || return
 echo 'Pembersihan path yang dikenal selesai. Installer API belum diaudit; sisa di lokasi lain tidak dapat dijamin.'
}
