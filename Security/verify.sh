#!/bin/bash
# Integrity helpers. Source from a trusted repository release, never from an unverified download.
kizaru_verify_release() (
    set -e
    cd -- "$1"
    [[ -s Security/SHA256SUMS ]] || { echo 'Manifest rilis tidak ditemukan.' >&2; exit 1; }
    sha256sum --strict --quiet -c Security/SHA256SUMS
)
kizaru_pin() {
    local label=$1 localpolicy=/etc/kizaru-security/upstream.sha256 policy value
    [[ $label =~ ^[a-z0-9-]+$ ]] || return 2
    for policy in "$localpolicy" "${V5_ROOT:-${ROOT:-}}/Security/upstream.sha256"; do
        [[ -e $policy || -L $policy ]] || continue
        [[ -f $policy && ! -L $policy ]] || return 2
        if [[ $policy == "$localpolicy" ]]; then
            [[ $(stat -c %u "$policy") == 0 && $(stat -c %a "$policy") == 600 ]] || return 2
        fi
        value=$(awk -v n="$label" '$1 !~ /^#/ && $2==n {if (NF!=2) print "INVALID"; else print $1}' "$policy") || return 2
        [[ -n $value ]] || continue
        [[ $value =~ ^[[:xdigit:]]{64}$ ]] || { echo "Pin invalid/duplikat: $label" >&2; return 2; }
        printf '%s\n' "${value,,}"; return 0
    done
    return 1
}
kizaru_fetch() (
    set -e
    local label=$1 url=$2 dest=$3 expected tmp
    local pin_rc=0
    expected=$(kizaru_pin "$label") || pin_rc=$?
    if ((pin_rc == 1)); then
        if declare -F kizaru_publisher_hash >/dev/null; then expected=$(kizaru_publisher_hash "$label" "$url") || exit 1; else echo "Hash terpercaya belum tersedia: $label" >&2; exit 1; fi
    elif ((pin_rc != 0)); then exit 1; fi
    [[ $expected =~ ^[[:xdigit:]]{64}$ ]] || exit 1
    [[ $url == https://* ]] || exit 1
    tmp=$(mktemp -- "${dest}.download.XXXXXXXX") || exit 1
    trap 'rm -f -- "$tmp"' EXIT
    curl --proto '=https' --proto-redir '=https' -fLsS --connect-timeout 15 --max-time 300 --retry 2 -o "$tmp" "$url" || exit 1
    [[ -s $tmp ]] && printf '%s  %s\n' "$expected" "$tmp" | sha256sum --strict --quiet -c - || { echo "SHA-256 tidak cocok: $label. File ditolak." >&2; exit 1; }
    chmod 600 "$tmp" || exit 1
    mv -fT -- "$tmp" "$dest"
)
# Copy from verified release instead of re-fetching from a mutable main branch.
kizaru_asset() {
    local rel=$1 dest=$2 mode=$3
    [[ -f "$V5_ROOT/$rel" && ! -L "$V5_ROOT/$rel" ]] || return 1
    install -m "$mode" -- "$V5_ROOT/$rel" "$dest"
}
