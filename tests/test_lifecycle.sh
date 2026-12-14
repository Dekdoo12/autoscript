#!/bin/bash
# Mock only: never touches service files, packages, firewall or actual data.
# Invoking run_action from a conditional avoids inherited errexit in mock subcommands.
ROOT=$(cd -- "$(dirname -- "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
BASE=$tmp/base; LIB=$ROOT/Optional; OPTIONAL_LOCK_DIR=$tmp/locks
source "$LIB/common.sh"
set -e
installed() { [[ -f "$tmp/data" ]]; }
exists_unit() { installed; }
systemctl() { case $1 in daemon-reload) return 0;; is-active|is-enabled) [[ -f "$tmp/on" ]];; *) return 0;; esac; }
install_feature() { echo 'ACCOUNT_DATA' >"$tmp/data"; }
enable_feature() { touch "$tmp/on"; }
disable_feature() { rm -f "$tmp/on"; }
remove_feature() { rm -f "$tmp/data"; }
[[ $(status udp-custom) == 'NOT INSTALLED' ]]
run_action install udp-custom || exit 1
[[ $(status udp-custom) == ACTIVE ]]
run_action disable udp-custom || exit 1
[[ $(status udp-custom) == INACTIVE && $(cat "$tmp/data") == ACCOUNT_DATA ]]
run_action enable udp-custom || exit 1
[[ $(status udp-custom) == ACTIVE && $(cat "$tmp/data") == ACCOUNT_DATA ]]
if run_action uninstall udp-custom <<< BATAL; then exit 1; fi
[[ -f "$tmp/data" ]]
run_action uninstall udp-custom <<< HAPUS || exit 1
[[ $(status udp-custom) == 'NOT INSTALLED' && ! -e "$tmp/data" ]]
echo 'PASS lifecycle mock: install -> disable (data intact) -> enable -> cancel -> delete'
