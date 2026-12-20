#!/bin/bash
# Mock systemd/runtime and isolate all paths; exercise actual deployment logic.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
BASE=$tmp/base; LIB=$ROOT/Optional; OPTIONAL_LOCK_DIR=$tmp/locks
source "$LIB/common.sh"
set -e
API_STAGE_PARENT=$tmp
API_HOME=$tmp/program; API_ENV=$tmp/etc/apisellvpn/autoscript.env
API_UNIT=$tmp/etc/systemd/apisellvpn.service
API_DROP=$tmp/etc/systemd/apisellvpn.service.d/90-autoscript-api.conf
API_JOURNAL=$tmp/data/journal
API_LEGACY_DIRS=("$tmp/etc/apisellvpn" "$tmp/legacy-dir")
API_LEGACY_FILES=("$tmp/legacy-file")
mkdir -p "$(dirname "$API_UNIT")" "$API_JOURNAL" "$tmp/legacy-dir"
touch "$tmp/legacy-file" "$tmp/customer-data"
echo receipt > "$API_JOURNAL/data"
systemctl() {
 case $1 in
 show)
  case $3 in
   LoadState) [[ -e $API_UNIT ]] && echo loaded || echo not-found;;
   Type) echo simple;; User) echo root;; FragmentPath) echo "$API_UNIT";;
   *) echo '';;
  esac;;
 is-active) [[ -e $tmp/on ]];;
 is-enabled) [[ -e $tmp/enabled ]];;
 enable) touch "$tmp/enabled"; [[ $2 != --now ]] || touch "$tmp/on";;
 disable) rm -f "$tmp/enabled"; [[ $2 != --now ]] || rm -f "$tmp/on";;
 start) touch "$tmp/on";;
 stop) rm -f "$tmp/on";;
 daemon-reload) :;;
 *) return 1;;
 esac
}
api_present() { exists_unit apisellvpn.service || [[ -e $API_HOME || -e $API_ENV ]]; }
api_prepare() {
 [[ ! -f $tmp/failprepare ]] || return 1
 echo 1.6 >"$1/VERSION"; cat "$tmp/payload" >"$1/api.js"
}
api_probe() { [[ ! -e $tmp/failprobe ]]; }
api_env_fingerprint() { if [[ -e $tmp/keychanged && -e $API_DROP ]]; then echo different; else echo original; fi; }
echo first >"$tmp/payload"
run_action install api <<< 'test-secret-key' || exit 1
[[ $(status api) == ACTIVE && $(cat "$API_HOME/api.js") == first ]]
[[ $(stat -c '%a' "$API_ENV") == 600 ]]
before=$(sha256sum "$API_ENV"); jbefore=$(sha256sum "$API_JOURNAL/data")
echo second >"$tmp/payload"
run_action update api <<< y || exit 1
[[ $(cat "$API_HOME/api.js") == second && $(status api) == ACTIVE ]]
[[ $(sha256sum "$API_ENV") == "$before" && $(sha256sum "$API_JOURNAL/data") == "$jbefore" ]]
touch "$tmp/failprobe"; echo third >"$tmp/payload"
if run_action update api <<< y; then exit 1; fi
[[ $(cat "$API_HOME/api.js") == second && $(status api) == ACTIVE ]]
rm "$tmp/failprobe"
touch "$tmp/failprepare"
if run_action update api <<< y; then exit 1; fi
[[ $(cat "$API_HOME/api.js") == second && $(status api) == ACTIVE ]]
rm "$tmp/failprepare"
mkdir "$tmp/.serversellvpn-stage.interrupted"
if run_action update api <<< y; then exit 1; fi
[[ $(cat "$API_HOME/api.js") == second && $(status api) == ACTIVE ]]
rmdir "$tmp/.serversellvpn-stage.interrupted"
run_action disable api
[[ $(status api) == INACTIVE ]]
run_action update api <<< y
[[ $(status api) == INACTIVE && $(cat "$API_HOME/api.js") == third ]]
run_action enable api
[[ $(status api) == ACTIVE ]]
[[ $(sha256sum "$API_ENV") == "$before" && $(sha256sum "$API_JOURNAL/data") == "$jbefore" ]]
# Legacy migration retains base unit and existing key; failure restores old start path.
rm -rf "$API_HOME"; rm -f "$API_ENV"
printf '[Service]\nEnvironment=AUTH_KEY=legacy-key\nExecStart=/legacy/node api.js\n' > "$API_UNIT"
legacy=$(sha256sum "$API_UNIT")
touch "$tmp/keychanged"
if run_action update api <<< y; then exit 1; fi
[[ ! -e $API_HOME && ! -e $API_DROP && $(status api) == ACTIVE && $(sha256sum "$API_UNIT") == "$legacy" ]]
rm "$tmp/keychanged"
run_action update api <<< y
[[ -f $API_DROP && -f $API_HOME/api.js && $(sha256sum "$API_UNIT") == "$legacy" && $(status api) == ACTIVE ]]
[[ $(sha256sum "$API_JOURNAL/data") == "$jbefore" ]]
if run_action uninstall api <<< BATAL; then exit 1; fi
[[ -f $API_JOURNAL/data ]]
run_action uninstall api <<< HAPUS
[[ $(status api) == 'NOT INSTALLED' && ! -e $API_HOME && ! -e $API_JOURNAL && ! -e $API_DROP && ! -e $API_UNIT && ! -e $tmp/legacy-dir && ! -e $tmp/legacy-file && -e $tmp/customer-data ]]
echo 'PASS API fresh, update, rollback startup, rollback prepare, disabled update, reenable, legacy rollback, legacy migration, cancel and remove'
