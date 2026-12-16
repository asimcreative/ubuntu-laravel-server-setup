# shellcheck shell=bash
# Install laravel-new-site and laravel-deploy system-wide and record the
# server settings they read.

TOOLS_DIR="/usr/local/lib/laravel-server-setup"
SERVER_CONF_FILE="/etc/laravel-server/server.conf"

step_install_tools() {
    step "Site tools (laravel-new-site, laravel-deploy)"
    local tpl

    run install -d -m 0755 "$TOOLS_DIR" "$TOOLS_DIR/lib" "$TOOLS_DIR/templates"
    if is_dry_run; then
        info "[dry-run] copy new-site.sh, deploy.sh, lib/common.sh and templates/*.tpl to $TOOLS_DIR"
    else
        install -m 0755 "$SCRIPT_DIR/new-site.sh" "$SCRIPT_DIR/deploy.sh" "$TOOLS_DIR/"
        install -m 0644 "$SCRIPT_DIR/lib/common.sh" "$TOOLS_DIR/lib/"
        for tpl in "$SCRIPT_DIR"/templates/*.tpl; do
            install -m 0644 "$tpl" "$TOOLS_DIR/templates/"
        done
    fi
    run ln -sfn "$TOOLS_DIR/new-site.sh" /usr/local/bin/laravel-new-site
    run ln -sfn "$TOOLS_DIR/deploy.sh" /usr/local/bin/laravel-deploy

    # Non-secret settings shared with the site tools (parsed, never sourced).
    write_file "$SERVER_CONF_FILE" 0644 root:root <<CONF
# Written by ubuntu-laravel-server-setup $SETUP_VERSION. Re-run setup.sh to update.
DEPLOY_USER="$DEPLOY_USER"
PHP_VERSION="$PHP_VERSION"
WEB_ROOT="$WEB_ROOT"
DB_ENGINE="$DB_ENGINE"
CERTBOT_EMAIL="$CERTBOT_EMAIL"
CONF
    note "New site: sudo laravel-new-site example.com --alias www.example.com --db --queue --scheduler --ssl"
}
