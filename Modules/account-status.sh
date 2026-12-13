#!/bin/bash
# Sourced by SSH account display scripts; no modifications to accounts.
# Default OFF unless the respective optional daemon is running.
module_ovpn_ws=OFF; module_ovpn_ssl=OFF; module_ovpn_tcp=OFF; module_ovpn_udp=OFF; module_ovpn_url=OFF; module_ovpn_ntls=OFF
module_udp=OFF; module_udp_link=OFF; module_mini=OFF
if command -v service-manager >/dev/null 2>&1; then
    if service-manager active openvpn; then
        module_ovpn_ws=443; module_ovpn_ssl=443; module_ovpn_tcp='443, 1194'; module_ovpn_udp=2200; module_ovpn_ntls='80, 8080, 8880'; module_ovpn_url="https://${domain}:81/"
    fi
    if service-manager active udp-custom; then module_udp=1-65535; module_udp_link="${domain}:1-65535@${Login:-}:${Pass:-}"; fi
    for i in 1 2 3; do
        if systemctl is-active --quiet "udp-mini-$i"; then
            [[ $module_mini == OFF ]] && module_mini= || module_mini+=,
            module_mini+="$((7000+i*100))"
        fi
    done
fi
