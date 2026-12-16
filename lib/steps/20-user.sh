# shellcheck shell=bash
# Deploy user: account, groups, SSH key, sudo.

# collect_pubkeys: print the configured public keys, one per line.
# Lines with authorized_keys options (command="...", no-pty, ...) are skipped:
# cloud images put a "please log in as ubuntu" command on root's keys, and
# copying it would lock the deploy user out.
collect_pubkeys() {
    local line
    if [[ -n "$DEPLOY_SSH_PUBKEY" ]]; then
        printf '%s\n' "$DEPLOY_SSH_PUBKEY"
    fi
    if [[ -n "$DEPLOY_SSH_PUBKEY_FILE" && -r "$DEPLOY_SSH_PUBKEY_FILE" ]]; then
        while IFS= read -r line || [[ -n "$line" ]]; do
            line=${line%$'\r'}
            [[ -z "$line" || "$line" == \#* ]] && continue
            if valid_ssh_pubkey "$line"; then
                printf '%s\n' "$line"
            else
                warn "skipping a line in $DEPLOY_SSH_PUBKEY_FILE that is not a plain public key"
            fi
        done <"$DEPLOY_SSH_PUBKEY_FILE"
    fi
}

# key_summary KEY: "ssh-ed25519 ...AbCdEf (comment)" for log output.
key_summary() {
    local type blob comment
    read -r type blob comment <<<"$1"
    printf '%s ...%s%s' "$type" "${blob: -8}" "${comment:+ ($comment)}"
}

# add_authorized_key FILE KEY: append KEY unless its key material is present.
add_authorized_key() {
    local file=$1 key=$2 blob
    blob=$(awk '{print $2}' <<<"$key")
    if is_dry_run; then
        info "[dry-run] add key to $file: $(key_summary "$key")"
        return 0
    fi
    if grep -qF -- "$blob" "$file" 2>/dev/null; then
        ok "key already present: $(key_summary "$key")"
        return 0
    fi
    printf '%s\n' "$key" >>"$file"
    ok "added key: $(key_summary "$key")"
}

authorized_keys_present() {
    local file
    file="$(user_home "$1")/.ssh/authorized_keys"
    [[ -s "$file" ]]
}

user_has_password() {
    [[ "$(passwd -S "$1" 2>/dev/null | awk '{print $2}')" == P ]]
}

step_deploy_user() {
    step "Deploy user ($DEPLOY_USER)"
    local home ak key keys=()

    if probe user_exists "$DEPLOY_USER"; then
        ok "user exists"
    else
        run useradd --create-home --shell /bin/bash --user-group "$DEPLOY_USER"
    fi
    # sudo: administration. www-data: shared group for storage/ and caches.
    run usermod -aG sudo,www-data "$DEPLOY_USER"

    home=$(user_home "$DEPLOY_USER")
    ak="$home/.ssh/authorized_keys"
    run install -d -m 0700 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$home/.ssh"
    if ! probe test -e "$ak"; then
        run install -m 0600 -o "$DEPLOY_USER" -g "$DEPLOY_USER" /dev/null "$ak"
    fi

    if is_dry_run; then
        if [[ -n "$DEPLOY_SSH_PUBKEY" ]]; then
            add_authorized_key "$ak" "$DEPLOY_SSH_PUBKEY"
        fi
        if [[ -n "$DEPLOY_SSH_PUBKEY_FILE" ]]; then
            info "[dry-run] add the plain public keys from $DEPLOY_SSH_PUBKEY_FILE to $ak"
        fi
    else
        mapfile -t keys < <(collect_pubkeys)
        for key in "${keys[@]}"; do
            add_authorized_key "$ak" "$key"
        done
    fi
    run chmod 0600 "$ak"
    run chown "$DEPLOY_USER:$DEPLOY_USER" "$ak"

    if [[ "$DEPLOY_SUDO" == nopasswd ]]; then
        write_sudoers /etc/sudoers.d/90-laravel-deploy-user <<EOF
# Managed by ubuntu-laravel-server-setup (DEPLOY_SUDO=nopasswd)
$DEPLOY_USER ALL=(ALL) NOPASSWD:ALL
EOF
    else
        if probe test -f /etc/sudoers.d/90-laravel-deploy-user; then
            run rm -f /etc/sudoers.d/90-laravel-deploy-user
        fi
        if probe user_has_password "$DEPLOY_USER"; then
            ok "$DEPLOY_USER has a password for sudo"
        elif is_dry_run; then
            info "[dry-run] ask for a sudo password for $DEPLOY_USER (passwd $DEPLOY_USER) if it has none"
        elif [[ -t 0 ]]; then
            info "Choose a password for $DEPLOY_USER. sudo will ask for it; SSH logins use the key."
            run passwd "$DEPLOY_USER" || warn "password not set; run: sudo passwd $DEPLOY_USER"
        else
            warn "$DEPLOY_USER has no password, so it cannot use sudo yet. Run: sudo passwd $DEPLOY_USER"
        fi
    fi
}
