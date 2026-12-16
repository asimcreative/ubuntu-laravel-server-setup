# shellcheck shell=bash
# Preflight: supported OS, privileges, where the deploy user's key comes from.

# os_release_value KEY: read a value from /etc/os-release without sourcing it.
os_release_value() {
    local key=$1 line
    [[ -r "$OS_RELEASE_FILE" ]] || return 1
    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == "$key="* ]]; then
            line=${line#*=}
            line=${line#\"}
            line=${line%\"}
            printf '%s' "$line"
            return 0
        fi
    done <"$OS_RELEASE_FILE"
    return 1
}

step_preflight() {
    step "Preflight checks"
    local id version
    id=$(os_release_value ID || true)
    version=$(os_release_value VERSION_ID || true)

    if [[ "$id" == ubuntu && "$version" == "24.04" ]]; then
        ok "Ubuntu 24.04 LTS"
    elif [[ "$ALLOW_UNSUPPORTED_OS" == yes ]]; then
        warn "unsupported OS (${id:-unknown} ${version:-?}); continuing because ALLOW_UNSUPPORTED_OS=yes"
    elif is_dry_run; then
        warn "this is ${id:-unknown} ${version:-?}, not Ubuntu 24.04; showing the plan anyway"
    else
        die "only Ubuntu 24.04 LTS is supported (found ${id:-unknown} ${version:-?}); set ALLOW_UNSUPPORTED_OS=yes to override"
    fi

    if is_dry_run; then
        info "a real run needs root"
    else
        ok "running as root"
    fi

    if [[ -z "$DEPLOY_SSH_PUBKEY" && -z "$DEPLOY_SSH_PUBKEY_FILE" ]]; then
        if probe authorized_keys_present "$DEPLOY_USER"; then
            ok "no new key configured; $DEPLOY_USER already has authorized_keys"
        elif is_dry_run; then
            warn "neither DEPLOY_SSH_PUBKEY nor DEPLOY_SSH_PUBKEY_FILE is set: $DEPLOY_USER would get no SSH key"
        else
            die "set DEPLOY_SSH_PUBKEY or DEPLOY_SSH_PUBKEY_FILE so $DEPLOY_USER can log in with a key"
        fi
    fi

    if [[ -n "$DEPLOY_SSH_PUBKEY_FILE" ]] && ! is_dry_run; then
        [[ -r "$DEPLOY_SSH_PUBKEY_FILE" ]] || die "DEPLOY_SSH_PUBKEY_FILE is not readable: $DEPLOY_SSH_PUBKEY_FILE"
        [[ -n "$(collect_pubkeys 2>/dev/null)" ]] || die "no usable public keys found in $DEPLOY_SSH_PUBKEY_FILE"
    fi
}
