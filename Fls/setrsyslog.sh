#!/bin/bash
# Use the standard rsyslog drop-in directory, independent of OS release.
# Preserve existing rules and validate the entire configuration before restart.
# Do not enable additional Fail2ban jails or touch existing firewall rules.
configure_dropbear_logging() {
    local main=$1 confdir=$2 target stage file active=0
    target="$confdir/30-autoscript-dropbear.conf"
    if [[ ! -f "$main" || ! -d "$confdir" || -L "$confdir" ]]; then
        echo "Rsyslog configuration or drop-in directory unavailable." >&2
        return 1
    fi
    # Stock Ubuntu/Debian configs use $IncludeConfig, or the modern include()
    # equivalent. Do not rewrite a custom config with no standard include.
    if ! grep -Eq '^([[:space:]]*\$IncludeConfig[[:space:]]+/etc/rsyslog\.d/\*\.conf([[:space:]]|$)|[[:space:]]*include\([[:space:]]*file[[:space:]]*=[[:space:]]*"/etc/rsyslog\.d/\*\.conf")' "$main"; then
        echo "Standard rsyslog drop-in include not found; existing configuration preserved." >&2
        return 1
    fi
    command -v rsyslogd >/dev/null 2>&1 || return 1
    rsyslogd -N1 -f "$main" || { echo "Existing rsyslog configuration invalid; no change made." >&2; return 1; }

    # Never follow a symlink when publishing a managed rule.
    if [[ -L "$target" || ( -e "$target" && ! -f "$target" ) ]]; then
        echo "Unsafe managed rsyslog rule target; existing file preserved." >&2
        return 1
    fi
    stage=$(mktemp "$confdir/.autoscript-dropbear.XXXXXXXX") || return 1
    if ! cat > "$stage" <<'RULE'
# AUTOSCRIPT Dropbear auth logging
if ($programname == "dropbear") then {
    action(type="omfile" file="/var/log/auth.log")
    stop
}
RULE
    then rm -f -- "$stage"; return 1; fi
    if ! chmod 644 "$stage"; then rm -f -- "$stage"; return 1; fi
    if [[ -e "$target" ]]; then
        if cmp -s "$target" "$stage"; then
            rm -f -- "$stage"
            echo "Dropbear logging rule already configured."
            return 0
        fi
        rm -f -- "$stage"
        echo "Custom managed rsyslog rule preserved; review manually." >&2
        return 1
    fi
    # Prior releases wrote the original rule into the main config or the
    # distro's default drop-in. Never append a duplicate or override a custom
    # Dropbear route. A custom rule is retained but not declared verified.
    for file in "$main" "$confdir"/*.conf; do
        [[ -f "$file" ]] || continue
        if awk 'tolower($0) ~ /dropbear/ && $0 !~ /^[[:space:]]*#/ { found=1 } END { exit !found }' "$file"; then
            rm -f -- "$stage"
            if grep -Eq '^[[:space:]]*if[[:space:]]+\$programname[[:space:]]*==[[:space:]]*"dropbear"[[:space:]]+then[[:space:]]+/var/log/auth\.log[[:space:]]*$' "$file"; then
                echo "Legacy Dropbear auth.log rule already configured."
                return 0
            fi
            echo "Existing custom Dropbear logging rule preserved; review manually." >&2
            return 1
        fi
    done

    systemctl is-active --quiet rsyslog && active=1
    # Publish only a new file (no administrator file is overwritten).
    if ! ln -- "$stage" "$target"; then rm -f -- "$stage"; return 1; fi
    rm -f -- "$stage"
    if ! rsyslogd -N1 -f "$main"; then
        rm -f -- "$target"
        echo "New Dropbear logging rule invalid; configuration rolled back." >&2
        return 1
    fi
    if systemctl restart rsyslog && systemctl is-active --quiet rsyslog; then
        echo "Dropbear auth.log logging configured."
        return 0
    fi
    rm -f -- "$target"
    if (( active )); then
        systemctl restart rsyslog || echo "Rsyslog recovery restart failed; check service." >&2
    fi
    echo "Rsyslog failed after configuration; new rule rolled back." >&2
    return 1
}
set_permissions() {
    local logdir=$1 log_file failed=0 owner_available=0
    if getent passwd syslog >/dev/null && getent group adm >/dev/null; then owner_available=1; fi
    for log_file in "$logdir"/{auth,kern,mail,user,cron}.log; do
        [[ -e "$log_file" || -L "$log_file" ]] || continue
        if [[ ! -f "$log_file" || -L "$log_file" ]]; then
            echo "Unsafe log file; permissions unchanged." >&2
            failed=1
            continue
        fi
        # Retain the distro's owner when syslog:adm is not available.
        if (( owner_available )); then chown syslog:adm "$log_file" || failed=1; fi
        # Limit access without loosening any already more restrictive mode.
        chmod u-x,g-wx,o-rwx "$log_file" || failed=1
    done
    return "$failed"
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    configure_dropbear_logging /etc/rsyslog.conf /etc/rsyslog.d || exit 1
    set_permissions /var/log || exit 1
fi
