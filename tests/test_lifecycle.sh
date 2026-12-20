#!/bin/bash
# Mock only: never touches service files, packages, firewall or actual data.
# Invoking run_action from a conditional avoids inherited errexit in mock subcommands.
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d) || exit 1; trap 'rm -rf "$tmp"' EXIT
BASE=$tmp/base; LIB=$ROOT/Optional; OPTIONAL_LOCK_DIR=$tmp/locks
source "$LIB/common.sh"
set -e
installed() { [[ -f "$tmp/data" ]]; }
exists_unit() { installed; }
systemctl() { case $1 in daemon-reload) return 0;; is-active|is-enabled) [[ -f "$tmp/on" ]];; *) return 0;; esac; }
install_feature() { echo 'ACCOUNT_DATA' >"$tmp/data"; if [[ $1 == api ]]; then touch "$tmp/on"; fi; }
enable_feature() { touch "$tmp/on"; }
disable_feature() { rm -f "$tmp/on"; }
remove_feature() { rm -f "$tmp/data"; }
for feature in openvpn noobzvpn slowdns udp-custom udp-mini api; do
    [[ $(status "$feature") == 'NOT INSTALLED' ]]
    if [[ $feature == api ]]; then run_action install "$feature" <<< y || exit 1
    else run_action install "$feature" || exit 1; fi
    [[ $(status "$feature") == ACTIVE ]]
    run_action disable "$feature" || exit 1
    [[ $(status "$feature") == INACTIVE && $(cat "$tmp/data") == ACCOUNT_DATA ]]
    run_action enable "$feature" || exit 1
    [[ $(status "$feature") == ACTIVE && $(cat "$tmp/data") == ACCOUNT_DATA ]]
    if run_action uninstall "$feature" <<< BATAL; then exit 1; fi
    [[ -f "$tmp/data" ]]
    run_action uninstall "$feature" <<< HAPUS || exit 1
    [[ $(status "$feature") == 'NOT INSTALLED' && ! -e "$tmp/data" ]]
    echo "PASS lifecycle mock: $feature"
done
# Shadowsocks uses a separate config transaction; tested in test_optional.py.
