#!/bin/bash
install_shadowsocks() { ss_setup; }
remove_shadowsocks() {
 if ss_present; then ss_change disable || return; fi
 legacy_ports_off tcp 10004 10008 || return
 rm -rf /etc/shadowsocks /etc/limit/shadowsocks /etc/kyt/limit/shadowsocks /etc/kyt/shadowsocks /root/akun/shadowsocks /etc/systemd/system/limitshadowsocks.service.d
 rm -f /etc/systemd/system/limitshadowsocks.service /etc/xray/limit.shadowsocks /var/www/html/shadowsocks-*.txt /var/www/html/sodosokws-*.txt /var/www/html/sodosokgrpc-*.txt
}
