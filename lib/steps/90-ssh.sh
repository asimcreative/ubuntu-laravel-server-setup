# shellcheck shell=bash
# SSH hardening: disable root login and password authentication, but only
# after proving the deploy user can still get in and become root.

SSHD_DROPIN="/etc/ssh/sshd_config.d/00-laravel-server-hardening.conf"
SSH_HARDENING_STATUS="not-run"
GUARD_REASON=""

# ---------------------------------------------------------------- checks
# Each check is a separate function (tests replace them) and explains a
# failure in GUARD_REASON.

check_deploy_user_exists() {
    user_exists "$DEPLOY_USER" && return 0
    GUARD_REASON="user $DEPLOY_USER does not exist"
    return 1
}

# Valid key present, and modes that sshd's StrictModes accepts.
check_authorized_keys() {
    local home ssh_dir ak path mode line valid=0
    home=$(user_home "$DEPLOY_USER")
    ssh_dir="$home/.ssh"
    ak="$ssh_dir/authorized_keys"
    if [[ ! -s "$ak" ]]; then
        GUARD_REASON="$ak is missing or empty"
        return 1
    fi
    if [[ "$(stat -c %U "$ak")" != "$DEPLOY_USER" ]]; then
        GUARD_REASON="$ak is not owned by $DEPLOY_USER"
        return 1
    fi
    for path in "$home" "$ssh_dir" "$ak"; do
        mode=$(stat -c %a "$path")
        if (((8#$mode & 8#022) != 0)); then
            GUARD_REASON="$path is group- or world-writable, so sshd would ignore the keys"
            return 1
        fi
    done
    while IFS= read -r line || [[ -n "$line" ]]; do
        [[ -z "$line" || "$line" == \#* ]] && continue
        if ssh-keygen -l -f /dev/stdin <<<"$line" >/dev/null 2>&1; then
            valid=1
        fi
    done <"$ak"
    if ((valid == 0)); then
        GUARD_REASON="$ak contains no valid public key"
        return 1
    fi
}

# After root login is disabled, sudo is the only way to administer the box.
check_deploy_sudo() {
    if [[ "$DEPLOY_SUDO" == nopasswd ]]; then
        [[ -f /etc/sudoers.d/90-laravel-deploy-user ]] && return 0
        GUARD_REASON="/etc/sudoers.d/90-laravel-deploy-user is missing"
        return 1
    fi
    if ! id -nG "$DEPLOY_USER" | tr ' ' '\n' | grep -qx sudo; then
        GUARD_REASON="$DEPLOY_USER is not in the sudo group"
        return 1
    fi
    if ! user_has_password "$DEPLOY_USER"; then
        GUARD_REASON="$DEPLOY_USER has no password, so sudo would not work (run: passwd $DEPLOY_USER)"
        return 1
    fi
}

# Proof that the key really works: sshd logged a successful public-key login
# for the deploy user. The server cannot test a private key it does not have.
check_key_login_seen() {
    local needle="Accepted publickey for $DEPLOY_USER from" logs file
    if [[ "$SKIP_SSH_LOGIN_CHECK" == yes ]]; then
        warn "SKIP_SSH_LOGIN_CHECK=yes: not looking for a successful key login as $DEPLOY_USER"
        return 0
    fi
    # OpenSSH 9.8 and newer log logins from the per-connection sshd-session
    # process, older versions from sshd. Two _COMM= matches are ORed.
    logs=$(journalctl --quiet --no-pager --output=cat _COMM=sshd _COMM=sshd-session 2>/dev/null || true)
    [[ "$logs" == *"$needle"* ]] && return 0
    for file in /var/log/auth.log /var/log/auth.log.1; do
        if [[ -r "$file" ]] && grep -qF -- "$needle" "$file"; then
            return 0
        fi
    done
    GUARD_REASON="no successful key login as $DEPLOY_USER in the SSH log yet"
    return 1
}

# ssh_lockout_guard: all checks must pass before sshd is touched.
ssh_lockout_guard() {
    GUARD_REASON=""
    check_deploy_user_exists &&
        check_authorized_keys &&
        check_deploy_sudo &&
        check_key_login_seen
}

# ------------------------------------------------------------- hardening

sshd_hardening_config() {
    printf '%s\n' \
        "# Managed by ubuntu-laravel-server-setup" \
        "# Named 00-* so it is read first: sshd keeps the first value it finds," \
        "# so later files (such as cloud-init's) cannot switch passwords back on."
    if [[ "$DISABLE_ROOT_LOGIN" == yes ]]; then
        printf '%s\n' "PermitRootLogin no"
    fi
    if [[ "$DISABLE_PASSWORD_AUTH" == yes ]]; then
        printf '%s\n' \
            "PasswordAuthentication no" \
            "KbdInteractiveAuthentication no" \
            "PermitEmptyPasswords no"
    fi
    printf '%s\n' \
        "PubkeyAuthentication yes" \
        "X11Forwarding no" \
        "MaxAuthTries 4"
}

# sshd_effective_ok: the running configuration really has our values.
sshd_effective_ok() {
    local effective
    effective=$(sshd -T 2>/dev/null) || return 1
    if [[ "$DISABLE_ROOT_LOGIN" == yes ]]; then
        grep -qx 'permitrootlogin no' <<<"$effective" || return 1
    fi
    if [[ "$DISABLE_PASSWORD_AUTH" == yes ]]; then
        grep -qx 'passwordauthentication no' <<<"$effective" || return 1
        grep -qx 'kbdinteractiveauthentication no' <<<"$effective" || return 1
    fi
}

reload_ssh() {
    # Ubuntu 24.04 starts ssh.service on demand (ssh.socket). If it is not
    # running, the next connection starts it with the new configuration.
    if systemctl is-active --quiet ssh; then
        systemctl reload ssh
    fi
}

step_ssh_hardening() {
    step "SSH hardening"
    if [[ "$DISABLE_ROOT_LOGIN" == no && "$DISABLE_PASSWORD_AUTH" == no ]]; then
        info "DISABLE_ROOT_LOGIN=no and DISABLE_PASSWORD_AUTH=no, skipping"
        SSH_HARDENING_STATUS="disabled"
        return 0
    fi

    if is_dry_run; then
        info "[dry-run] check first: $DEPLOY_USER exists, has a valid authorized_keys file with safe permissions,"
        info "[dry-run]   can use sudo, and a successful key login as $DEPLOY_USER is in the SSH log"
        info "[dry-run] only if every check passes:"
        write_file "$SSHD_DROPIN" 0644 root:root < <(sshd_hardening_config)
        info "[dry-run] sshd -t, confirm the effective values with sshd -T, reload ssh"
        info "[dry-run] otherwise: leave sshd unchanged and explain how to finish"
        SSH_HARDENING_STATUS="dry-run"
        return 0
    fi

    # Already applied on an earlier run: nothing to change, nothing to guard.
    if [[ -f "$SSHD_DROPIN" && "$(cat "$SSHD_DROPIN")" == "$(sshd_hardening_config)" ]] && sshd_effective_ok; then
        SSH_HARDENING_STATUS="applied"
        ok "already applied ($SSHD_DROPIN)"
        return 0
    fi

    if ! ssh_lockout_guard; then
        SSH_HARDENING_STATUS="postponed"
        warn "SSH hardening postponed: $GUARD_REASON"
        note "SSH hardening was postponed ($GUARD_REASON). Keep this session open, log in from a NEW terminal with: ssh $DEPLOY_USER@<server>, then run: sudo $SCRIPT_DIR/setup.sh --config $CONFIG_FILE --only ssh_hardening"
        return 0
    fi

    # Process substitution, not a pipe: write_file must run in this shell so
    # FILE_CHANGED is visible here.
    write_file "$SSHD_DROPIN" 0644 root:root < <(sshd_hardening_config)
    local changed=$FILE_CHANGED
    if ! sshd -t; then
        rm -f "$SSHD_DROPIN"
        die "sshd rejected the new settings; removed $SSHD_DROPIN, nothing was reloaded"
    fi
    if ! sshd_effective_ok; then
        rm -f "$SSHD_DROPIN"
        die "the effective sshd settings do not match (another file or a Match block overrides them); removed $SSHD_DROPIN"
    fi
    if [[ "$changed" == 1 ]]; then
        reload_ssh
    fi
    # shellcheck disable=SC2034 # read by tests/test_ssh_guard.sh
    SSH_HARDENING_STATUS="applied"
    ok "root login: $([[ "$DISABLE_ROOT_LOGIN" == yes ]] && echo disabled || echo unchanged), password authentication: $([[ "$DISABLE_PASSWORD_AUTH" == yes ]] && echo disabled || echo unchanged)"
    note "SSH is hardened. Before closing this session, confirm that a NEW login as $DEPLOY_USER works."
}
