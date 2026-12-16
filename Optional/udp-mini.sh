#!/bin/bash
install_udp_mini() { local i; mkdir -p /usr/local/kyt; asset Fls/udp-mini /usr/local/kyt/udp-mini 755 && optional_binary /usr/local/kyt/udp-mini || return; for i in 1 2 3; do asset "Fls/udp-mini-$i.service" "/etc/systemd/system/udp-mini-$i.service" || return; done; }
remove_udp_mini() { legacy_ports_off udp 7100 7200 7300 || return; rm -f /usr/local/kyt/udp-mini /etc/systemd/system/udp-mini-{1,2,3}.service; rm -rf /etc/systemd/system/udp-mini-{1,2,3}.service.d /var/log/udp-mini; }
