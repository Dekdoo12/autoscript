#!/bin/bash
# Core quota only. Shadowsocks is installed/managed by optional-features.
# The existing GitHub installer/update uses the same entry point.
repo=${AUTOSCRIPT_REPO:-$(cat /etc/autoscript-optional/repo 2>/dev/null)}
repo=${repo:-https://raw.githubusercontent.com/Dekdoo12/autoscript/main}; repo=${repo%/}
local_source=${AUTOSCRIPT_SOURCE:-$(cat /etc/autoscript-optional/source 2>/dev/null)}
mode=${AUTOSCRIPT_LIMIT_MODE:-install}
[[ $mode == install || $mode == update ]] || exit 1
get() {
    local tmp rc=0 expected actual manifest=${AUTOSCRIPT_RELEASE_MANIFEST:-}
    tmp=$(mktemp) || return 1
    if [[ -n $local_source && -f $local_source/Fls/$1 ]]; then cp "$local_source/Fls/$1" "$tmp" || rc=$?;
    else wget --timeout=15 --tries=2 -q -O "$tmp" "$repo/Fls/$1" || rc=$?; fi
    [[ -n "$manifest" || -z "$local_source" || ! -f "$local_source/release-manifest.json" ]] || manifest="$local_source/release-manifest.json"
    if (( rc == 0 )) && [[ -n "$manifest" ]]; then
        expected=$(jq -er --arg p "Fls/$1" '.files[$p]|select(type=="string")' "$manifest") || rc=1
        actual=$(sha256sum "$tmp"); actual=${actual%% *}
        [[ "$expected" =~ ^[0-9a-f]{64}$ && "$expected" == "$actual" ]] || { echo "Core Limit: hash asset mismatch: $1" >&2; rc=1; }
    fi
    if (( rc == 0 )) && [[ -s $tmp ]] && sed -i 's/\r//' "$tmp" && install -m "$3" "$tmp" "$2"; then rc=0; else rc=1; fi
    rm -f "$tmp"; return "$rc"
}
stock_unit() {
    local digest
    [[ -f $2 && ! -L $2 ]] || return 1
    digest=$(sha256sum "$2") || return 1; digest=${digest%% *}
    case $1 in
        limitvmess) [[ $digest == ce934e4c6e0d224495835172bb6179f7d3f108f0e801598b03550c13a8ecc716 || $digest == f5a5c1fa00b7ae6c13c85eeace14e18c79e2655932a1059a2d98e1c65c498d4b || $digest == a2aa8bafe067ed04d93cce5d52555801d980f3adbae3ef8b9027107de1c22734 ]];;
        limitvless) [[ $digest == af5b081ca20322967bcfc304bda0e7deeac82e37f83966435da19d83399e212f || $digest == 3e25df5c06a96b052d7d62a276da8cf2282a7424e59d8da92150c3b5980f9b55 || $digest == 90e3da1e31b54a2a13d46714088a09bd694ce0d4eec9232f0f3208bde2d9c6bc ]];;
        limittrojan) [[ $digest == 8868626c0bc6862f6c076930ecf67bf0b5b1e6c26236459bd6061dcd0098b691 || $digest == f44f1684058a03e9d830d638f0966c75d7046f401cf00767a3bdcb5bdc9bf8c5 || $digest == 84da35996890e8590f23d74a77a6468517f2b255af53bde9465bc465de102a50 ]];;
        limitshadowsocks) [[ $digest == 30a80a3bd2e0478434ed05b58c0b0e1ede06749ffce2f2500cf78f7b41d12019 || $digest == ca034f0fed5db2dec001c0b5f157369ba6205274de36ccfff1a82bbe3d636710 || $digest == 421c996336cc48128fe71d051fe679501da4fc5b2fa6e3927a1e8e8c5cf7f6cd ]];;
        vmip) [[ $digest == bfb170ac0a189ad52ce809b0e77f9fe0ac00cee57376b36fe8adc1a038cd5b6a || $digest == c4ade2467e709200bb63aafc53dfbd8ef796f0dea5fe52dfaf7295fb07e75643 || $digest == 671dcad9608dfaa6a0cd3d1cf0b04435268b71a81f57a68e5d01bfc5a2483df5 ]];;
        vlip) [[ $digest == a2a93346628537d889f26ca26c57c3bb30b27668337133224b42b5e6537bbcbc || $digest == b10a8a70c66f3496de953eb09651a2e6ca07656fcf4fffd9c770e05b35a89284 || $digest == d784d63bec2b375f7405f6e68e158a47851873ad370727c888048c03d17ad459 ]];;
        trip) [[ $digest == 39dbb8f276ab13e669be8350b2c271e4461fc8825d215fee9ccce7c11c9f5ed1 || $digest == 9be1c576eac5d415f8b3437d9e61d53f2581fbb7caf10330b20f9d4c87968209 || $digest == bd2211f63829627e4a68462b249fa5739b15dda12f9ca218749f7d3a030d58a1 ]];;
        *) return 1;;
    esac
}
# Serialize installer/update against another instance and the optional menu.
# No service is touched if the maintenance lock cannot be obtained.
mkdir -p /run/lock || exit 1
exec 6>/run/lock/autoscript-optional.lock || exit 1
flock -w 60 6 || { echo 'Core Limit: optional operation busy' >&2; exit 1; }
stage=$(mktemp -d) || exit 1
chmod 700 "$stage" || exit 1
active=(); stopped=(); started=(); enabled_new=(); unit_changes=(); file_changes=(); planned_units=(); planned_files=(); changed_files=(); fresh_core=(); units=(); mutex_held=0
lock_workers() {
    if (( mutex_held )); then return 0; fi
    exec 7>/run/lock/autoscript-xray-quota.lock || return 1
    if flock -w 60 7; then mutex_held=1; return 0; fi
    exec 7>&-; return 1
}
unlock_workers() { if (( mutex_held )); then exec 7>&-; mutex_held=0; fi; }
# Atomic replacement keeps already-open script readers on the old inode.
replace_file() {
    local source=$1 dest=$2 permissions=$3 temp
    temp=$(mktemp "${dest}.autoscript.XXXXXX") || return 1
    if install -m "$permissions" "$source" "$temp" && mv -fT "$temp" "$dest"; then return 0; fi
    rm -f "$temp"; return 1
}
restore_file() {
    local target=$1 saved=$2
    local temp
    if [[ -e $saved ]]; then
        temp=$(mktemp "${target}.rollback.XXXXXX") || return 1
        if cp -a -- "$saved" "$temp" && mv -fT -- "$temp" "$target"; then return 0; fi
        rm -f -- "$temp"; return 1
    else rm -f -- "$target"; fi
}
cleanup() {
    local rc=$? u p failed=0
    trap - EXIT INT TERM
    if (( rc != 0 )); then
        if (( ${#file_changes[@]} || ${#unit_changes[@]} || ${#stopped[@]} || ${#started[@]} || ${#enabled_new[@]} )); then
            if ! lock_workers; then
                echo "Core Limit: rollback could not acquire worker mutex; backup retained: $stage" >&2
                exit "$rc"
            fi
            for u in "${started[@]}"; do systemctl stop "$u" || failed=1; done
            for u in "${enabled_new[@]}"; do systemctl disable "$u" || failed=1; done
            for p in "${file_changes[@]}"; do
                if [[ $p == limit-ip ]]; then restore_file /usr/bin/limit-ip "$stage/old-$p" || failed=1
                else restore_file "/etc/xray/limit.$p" "$stage/old-$p" || failed=1; fi
            done
            for u in "${unit_changes[@]}"; do restore_file "/etc/systemd/system/$u.service" "$stage/old-$u.service" || failed=1; done
            systemctl daemon-reload || failed=1
            unlock_workers
            for u in "${stopped[@]}"; do
                if [[ " ${active[*]} " == *" $u "* ]]; then systemctl start "$u" || failed=1; fi
            done
        fi
        if (( failed )); then echo "Core Limit: incomplete rollback; backup retained: $stage" >&2; exit "$rc"; fi
    fi
    unlock_workers
    rm -rf "$stage"
    exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
mkdir -p /etc/xray /etc/limit/{vmess,vless,trojan} || exit 1
protocols=(vmess vless trojan)
# Do not install/enable optional SS on an VPS without the existing files.
if [[ -f /etc/xray/limit.shadowsocks && -f /etc/systemd/system/limitshadowsocks.service ]]; then protocols+=(shadowsocks); fi
get limit-ip "$stage/limit-ip" 755 && bash -n "$stage/limit-ip" || exit 1
planned_files+=(limit-ip)
for p in "${protocols[@]}"; do
    get "$p" "$stage/$p" 755 && bash -n "$stage/$p" || exit 1
    planned_files+=("$p"); units+=("limit$p")
done
units+=(vmip vlip trip)
for u in "${units[@]}"; do
    target=/etc/systemd/system/$u.service
    if [[ -e $target || -L $target ]]; then
        if ! stock_unit "$u" "$target"; then echo "Core Limit: custom/masked unit $u preserved"; continue; fi
    elif [[ -e /lib/systemd/system/$u.service || -L /lib/systemd/system/$u.service || -e /usr/lib/systemd/system/$u.service || -L /usr/lib/systemd/system/$u.service ]]; then
        echo "Core Limit: vendor unit $u preserved"; continue
    fi
    get "$u.service" "$stage/$u.service" 644 && stock_unit "$u" "$stage/$u.service" || { echo "Core Limit: invalid/unknown stock unit $u" >&2; exit 1; }
    if [[ ! -e $target ]]; then
        case $u in limitvmess|limitvless|limittrojan) fresh_core+=("$u");; esac
    fi
    if ! cmp -s "$stage/$u.service" "$target"; then planned_units+=("$u"); fi
done
# Snapshot before touching any worker. Never stop workers mid quota/IP transaction.
lock_workers || { echo 'Core Limit: worker transaction busy; update skipped' >&2; exit 1; }
for p in "${planned_files[@]}"; do
    if [[ $p == limit-ip ]]; then target=/usr/bin/limit-ip; else target=/etc/xray/limit.$p; fi
    if [[ -L $target || ( -e $target && ! -f $target ) ]]; then echo "Core Limit: unexpected file type $target" >&2; exit 1; fi
    if cmp -s "$stage/$p" "$target" && [[ -x $target ]]; then continue; fi
    changed_files+=("$p")
    if [[ -f $target ]]; then cp -a "$target" "$stage/old-$p" || exit 1; fi
done
for u in "${planned_units[@]}"; do
    target=/etc/systemd/system/$u.service
    if [[ -f $target ]]; then cp -a "$target" "$stage/old-$u.service" || exit 1; fi
done
for u in "${units[@]}"; do
    status=$(systemctl show -p ActiveState --value "$u" 2>/dev/null) || status=
    case $status in activating|deactivating|reloading)
        echo "Core Limit: $u is transitioning; retry update later" >&2; exit 1;;
    esac
    if systemctl is-active --quiet "$u"; then active+=("$u"); fi
done
for u in "${active[@]}"; do
    # Preserve existing custom IP wrapper as in the original update; atomically
    # replace its command, with the shared mutex still held.
    case $u in vmip|vlip|trip)
        if [[ " ${planned_units[*]} " != *" $u "* ]]; then continue; fi;;
        limit*)
        if [[ " ${planned_units[*]} " != *" $u "* && " ${changed_files[*]} " != *" ${u#limit} "* ]]; then continue; fi;;
    esac
    stopped+=("$u"); systemctl stop "$u" || exit 1
done
for p in "${changed_files[@]}"; do
    if [[ $p == limit-ip ]]; then target=/usr/bin/limit-ip; else target=/etc/xray/limit.$p; fi
    file_changes+=("$p"); replace_file "$stage/$p" "$target" 755 || exit 1
done
for u in "${planned_units[@]}"; do
    unit_changes+=("$u"); replace_file "$stage/$u.service" "/etc/systemd/system/$u.service" 644 || exit 1
done
if (( ${#unit_changes[@]} )); then systemctl daemon-reload || exit 1; fi
unlock_workers
# Fresh core install/repair keeps original enable/start behaviour; existing
# units during Update Script keep their previous enable and running state.
for u in limitvmess limitvless limittrojan; do
    if [[ " ${fresh_core[*]} " == *" $u "* ]] || { [[ $mode == install ]] && stock_unit "$u" "/etc/systemd/system/$u.service"; }; then
        if ! systemctl is-enabled --quiet "$u"; then enabled_new+=("$u"); systemctl enable "$u" || exit 1; fi
        if [[ " ${stopped[*]} " != *" $u "* && " ${active[*]} " != *" $u "* ]]; then stopped+=("$u"); fi
    fi
done
for u in "${stopped[@]}"; do
    started+=("$u"); systemctl start "$u" || exit 1
done
exit 0
