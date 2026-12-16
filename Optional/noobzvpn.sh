#!/bin/bash
# Paths match the public upstream installer/uninstaller. Copy only its required assets.
install_noobzvpn() {
 local tmp domain
 [[ $(uname -m) == x86_64 ]] || return 1
 tmp=$(mktemp -d) || return 1
 git clone --depth 1 https://github.com/Ilham24022001/noobzvpn.git "$tmp/noobzvpn" || { rm -rf "$tmp"; return 1; }
 optional_external_verify noobzvpn-binary "$tmp/noobzvpn/noobzvpns.x86_64" && optional_external_verify noobzvpn-service "$tmp/noobzvpn/noobzvpns.service" && optional_external_verify noobzvpn-config "$tmp/noobzvpn/config.json" || { rm -rf "$tmp"; return 1; }
 domain=$(cat /etc/xray/domain); [[ $domain =~ ^[A-Za-z0-9.-]+$ ]] || { rm -rf "$tmp"; return 1; }
 (set -e; cd "$tmp/noobzvpn"; install -d -m 700 /etc/noobzvpns; install -m 700 noobzvpns.x86_64 /usr/bin/noobzvpns; install -m 644 noobzvpns.service /etc/systemd/system/noobzvpns.service; sed -i '/^\[Service\]/a WorkingDirectory=/etc/noobzvpns' /etc/systemd/system/noobzvpns.service; jq '.tcp_std=[8081]' config.json >/etc/noobzvpns/config.json; chmod 600 /etc/noobzvpns/config.json; openssl req -x509 -newkey rsa:2048 -nodes -days 825 -subj "/CN=$domain" -keyout /etc/noobzvpns/key.pem -out /etc/noobzvpns/cert.pem); local rc=$?; rm -rf "$tmp"; return "$rc"
}
remove_noobzvpn() {
 rm -rf /etc/noobzvpn /etc/noobzvpns /opt/noobzvpn /opt/noobzvpns /var/lib/noobzvpn /var/lib/noobzvpns /var/log/noobzvpn /var/log/noobzvpns /root/noobzvpn /etc/systemd/system/noobzvpns.service.d
 rm -f /usr/local/bin/noobzvpns /usr/bin/noobzvpns /usr/local/sbin/noobzvpns /etc/systemd/system/noobzvpns.service /lib/systemd/system/noobzvpns.service
}
