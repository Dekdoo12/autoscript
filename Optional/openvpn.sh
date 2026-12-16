#!/bin/bash
install_openvpn() {
 local d=/etc/openvpn/server domain plugin proto port subnet serverproto clientproto
 [[ -c /dev/net/tun ]] || { echo "TUN tidak tersedia. Aktifkan TUN di panel VPS sebelum instal OpenVPN."; return 1; }
 apt-get install -y openvpn || return
 mkdir -p "$d" || return
 # Generate a VPS-specific PKI instead of distributing the private keys in legacy vpn.zip.
 (cd "$d" && umask 077 && openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=Autoscript-VPN-CA -keyout ca.key -out ca.crt && openssl req -newkey rsa:2048 -nodes -subj /CN=Autoscript-VPN-Server -keyout server.key -out server.csr && printf 'extendedKeyUsage=serverAuth\nkeyUsage=digitalSignature,keyEncipherment\n' >server.ext && openssl x509 -req -in server.csr -CA ca.crt -CAkey ca.key -CAcreateserial -days 825 -extfile server.ext -out server.crt && rm -f server.csr server.ext) || return
 plugin=$(dpkg -L openvpn 2>/dev/null | grep -m1 "/openvpn-plugin-auth-pam.so$");
 [[ -f $plugin ]] || plugin=$(find /usr/lib -name openvpn-plugin-auth-pam.so -type f -print -quit);
 [[ -f $plugin ]] || { echo "Plugin OpenVPN PAM tidak ditemukan."; return 1; }
 domain=$(cat /etc/xray/domain); [[ $domain =~ ^[A-Za-z0-9.-]+$ ]] || return 1
 for proto in tcp udp; do
   if [[ $proto == tcp ]]; then port=1194; subnet=10.6.0.0; serverproto=tcp-server; clientproto=tcp-client; else port=2200; subnet=10.7.0.0; serverproto=udp; clientproto=udp; fi
   cat >"$d/server-$proto.conf" <<EOF
port $port
proto $serverproto
dev tun
ca $d/ca.crt
cert $d/server.crt
key $d/server.key
dh none
plugin $plugin login
verify-client-cert none
username-as-common-name
server $subnet 255.255.255.0
ifconfig-pool-persist $d/ipp-$proto.txt
push "redirect-gateway def1 bypass-dhcp"
push "dhcp-option DNS 1.1.1.1"
keepalive 10 60
persist-key
persist-tun
status $d/openvpn-$proto.log
status-version 2
verb 3
EOF
   { printf 'client\ndev tun\nproto %s\nremote %s %s\nresolv-retry infinite\nnobind\npersist-key\npersist-tun\nremote-cert-tls server\nauth-user-pass\nverb 3\n<ca>\n' "$clientproto" "$domain" "$port"; cat "$d/ca.crt"; printf '</ca>\n'; } >"/etc/openvpn/$proto.ovpn" || return
 done
 chmod 600 "$d"/*.key; mkdir -p /var/www/html
 install -m 644 /etc/openvpn/{tcp,udp}.ovpn /var/www/html/ || return
 (cd /var/www/html && zip -q Kyt-Project.zip tcp.ovpn udp.ovpn) || return
 printf 'net.ipv4.ip_forward=1\n' >/etc/sysctl.d/90-autoscript-openvpn.conf
}
remove_openvpn() {
 legacy_ports_off tcp 1194 10012 && legacy_ports_off udp 2200 || return
 apt-get purge -y openvpn || return
 rm -rf /etc/openvpn /etc/default/openvpn /etc/systemd/system/openvpn-server@server-{tcp,udp}.service.d /var/log/openvpn /run/openvpn /run/openvpn-server
 rm -f /etc/sysctl.d/90-autoscript-openvpn.conf /var/www/html/{tcp,udp,ssl,ws-ssl}.ovpn /var/www/html/Kyt-Project.zip /root/openvpn /usr/lib/openvpn/openvpn-plugin-auth-pam.so /tmp/vpn-login-{tcp,udp}.txt
 if grep -q 'Simple OVPN Download site' /var/www/html/index.html 2>/dev/null; then rm -f /var/www/html/index.html; fi
}
