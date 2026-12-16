#!/bin/bash
install_slowdns() {
 local domain ns
 domain=$(cat /etc/xray/domain); read -rp "Domain NS SlowDNS [ns-$domain]: " ns || return; ns=${ns:-ns-$domain}
 [[ $ns =~ ^[A-Za-z0-9][A-Za-z0-9.-]+$ ]] || { echo 'Domain NS tidak valid'; return 1; }
 mkdir -p /etc/slowdns; chmod 700 /etc/slowdns
 asset Fls/dnstt-server /etc/slowdns/dnstt-server 755 && optional_binary /etc/slowdns/dnstt-server || return
 /etc/slowdns/dnstt-server -gen-key -privkey-file /etc/slowdns/server.key -pubkey-file /etc/slowdns/server.pub || return
 printf 'SLOWDNS_DOMAIN=%s\nSLOWDNS_UPSTREAM_ADDR=127.0.0.1:22\n' "$ns" >/etc/slowdns/slowdns.env
 printf '%s\n' "$ns" >/etc/xray/dns
 cat >/etc/systemd/system/slowdns.service <<'EOF'
[Unit]
Description=Autoscript SlowDNS (dnstt)
After=network-online.target ssh.service
[Service]
EnvironmentFile=/etc/slowdns/slowdns.env
ExecStart=/etc/slowdns/dnstt-server -udp :5300 -privkey-file /etc/slowdns/server.key ${SLOWDNS_DOMAIN} ${SLOWDNS_UPSTREAM_ADDR}
Restart=on-failure
NoNewPrivileges=true
[Install]
WantedBy=multi-user.target
EOF
 echo "Pastikan DNS NS/A $ns mengarah ke VPS ini. Public key: $(cat /etc/slowdns/server.pub)"
}
remove_slowdns() {
 slow_fw off && slow_legacy_off || return
 for u in slowdns client-sldns server-sldns; do if exists_unit "$u.service"; then systemctl disable --now "$u.service" || return; fi; done
 rm -rf /etc/slowdns /etc/systemd/system/{slowdns,client-sldns,server-sldns}.service.d /var/log/slowdns
 rm -f /etc/systemd/system/{slowdns,client-sldns,server-sldns}.service /usr/local/bin/{dnstt-server,dnstt-client} /etc/xray/dns /tmp/nameserver
}
