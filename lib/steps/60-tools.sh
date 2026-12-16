# shellcheck shell=bash
# Node.js, Supervisor, Certbot and log rotation.

NODESOURCE_KEY_URL="https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key"
NODESOURCE_KEYRING="/etc/apt/keyrings/nodesource.gpg"

step_node() {
    step "Node.js ($NODE_METHOD)"
    case "$NODE_METHOD" in
        none) info "NODE_METHOD=none, skipping" ;;
        nodesource) node_nodesource ;;
        nvm) node_nvm ;;
    esac
}

# System-wide Node.js from NodeSource's signed apt repository. Updates come
# with normal apt upgrades. No remote script is executed.
node_nodesource() {
    run install -d -m 0755 /etc/apt/keyrings
    if probe test -s "$NODESOURCE_KEYRING"; then
        ok "NodeSource signing key present"
    elif is_dry_run; then
        info "[dry-run] download $NODESOURCE_KEY_URL into $NODESOURCE_KEYRING (gpg --dearmor)"
    else
        local tmp
        tmp=$(mktemp)
        curl -fsSL "$NODESOURCE_KEY_URL" -o "$tmp"
        gpg --dearmor --yes --output "$NODESOURCE_KEYRING" "$tmp"
        rm -f "$tmp"
        chmod 0644 "$NODESOURCE_KEYRING"
    fi

    write_file /etc/apt/sources.list.d/nodesource.list 0644 root:root <<LIST
deb [signed-by=$NODESOURCE_KEYRING] https://deb.nodesource.com/node_${NODE_MAJOR}.x nodistro main
LIST
    if [[ "$FILE_CHANGED" == 1 ]]; then
        # New or changed major version: install/upgrade explicitly.
        apt_update
        run apt-get install -y -q nodejs
    else
        apt_install nodejs
    fi
}

# Per-user Node.js for DEPLOY_USER via nvm (pinned release tag). deploy.sh
# loads nvm automatically when `node` is not on the PATH.
node_nvm() {
    local home
    home=$(user_home "$DEPLOY_USER")
    if probe test -s "$home/.nvm/nvm.sh"; then
        ok "nvm already installed for $DEPLOY_USER"
    elif is_dry_run; then
        info "[dry-run] download nvm $NVM_VERSION install.sh and run it as $DEPLOY_USER"
    else
        local tmp
        tmp=$(mktemp)
        curl -fsSL "https://raw.githubusercontent.com/nvm-sh/nvm/${NVM_VERSION}/install.sh" -o "$tmp"
        chmod 0644 "$tmp"
        sudo -u "$DEPLOY_USER" -H bash "$tmp"
        rm -f "$tmp"
    fi
    run sudo -u "$DEPLOY_USER" -H bash -c ". \"\$HOME/.nvm/nvm.sh\" && nvm install $NODE_MAJOR && nvm alias default $NODE_MAJOR"
}

step_supervisor() {
    step "Supervisor"
    if [[ "$INSTALL_SUPERVISOR" != yes ]]; then
        info "INSTALL_SUPERVISOR=no, skipping"
        return 0
    fi
    apt_install supervisor
    run systemctl enable --now supervisor
}

snap_has() { snap list "$1" >/dev/null 2>&1; }
snap_available() { command -v snap >/dev/null 2>&1; }

# Certbot from the snap, as recommended by the Certbot project. The snap
# installs its own renewal timer.
step_certbot() {
    step "Certbot"
    if [[ "$INSTALL_CERTBOT" != yes ]]; then
        info "INSTALL_CERTBOT=no, skipping"
        return 0
    fi
    if probe pkg_installed certbot; then
        # The apt package and the snap conflict; the snap wins.
        run apt-get remove -y -q certbot
    fi
    if ! probe snap_available; then
        apt_install snapd
    fi
    if probe snap_has certbot; then
        ok "certbot snap installed"
    else
        run snap install core
        run snap install --classic certbot
    fi
    run ln -sfn /snap/bin/certbot /usr/bin/certbot
    if [[ -z "$CERTBOT_EMAIL" ]]; then
        note "CERTBOT_EMAIL is empty: pass --email to laravel-new-site --ssl, or set it and re-run with --only install_tools."
    fi
}

step_logrotate() {
    step "Log rotation"
    # laravel.log ("single" channel) and queue worker logs. The "daily"
    # channel rotates its own files, so they are left alone. `su` is required
    # because storage/logs is group-writable.
    write_file /etc/logrotate.d/laravel-sites 0644 root:root <<CONF
# Managed by ubuntu-laravel-server-setup
$WEB_ROOT/*/shared/storage/logs/laravel.log $WEB_ROOT/*/shared/storage/logs/worker.log {
    su $DEPLOY_USER www-data
    daily
    rotate $LOG_RETENTION_DAYS
    missingok
    notifempty
    compress
    delaycompress
    copytruncate
}
CONF
    if ! is_dry_run && ! logrotate --debug /etc/logrotate.d/laravel-sites >/dev/null 2>&1; then
        warn "logrotate reports a problem with /etc/logrotate.d/laravel-sites; run: logrotate --debug /etc/logrotate.d/laravel-sites"
    fi
}
