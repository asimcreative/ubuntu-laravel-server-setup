# shellcheck shell=bash
# Nginx, PHP-FPM (optionally from the ondrej/php PPA) and Composer.

COMPOSER_INSTALLER_URL="https://getcomposer.org/installer"
COMPOSER_SIGNATURE_URL="https://composer.github.io/installer.sig"

# nginx_test_or_revert FILE...: run `nginx -t`; on failure remove the given
# files (the ones this step just wrote) and stop.
nginx_test_or_revert() {
    is_dry_run && {
        info "[dry-run] nginx -t"
        return 0
    }
    if ! nginx -t 2>/dev/null; then
        nginx -t || true
        rm -f "$@"
        die "nginx configuration test failed; removed: $*"
    fi
}

step_nginx() {
    step "Nginx"
    apt_install nginx

    # Hardening and sensible defaults for every site. Ubuntu's nginx.conf
    # only has these directives commented out, so there are no duplicates.
    # The request limit follows PHP_UPLOAD_MAX: with a lower one, Nginx answers
    # 413 before PHP sees the upload.
    write_file /etc/nginx/conf.d/laravel-server.conf 0644 root:root <<CONF
# Managed by ubuntu-laravel-server-setup
server_tokens off;
server_names_hash_bucket_size 128;
client_max_body_size ${PHP_UPLOAD_MAX,,};

gzip_vary on;
gzip_proxied any;
gzip_comp_level 5;
gzip_min_length 1024;
gzip_types text/plain text/css text/xml application/json application/javascript application/xml application/rss+xml image/svg+xml;
CONF
    local changed=$FILE_CHANGED

    # Requests for unknown host names (scanners hitting the bare IP) get no
    # answer instead of the first site. HTTPS handshakes are rejected without
    # needing a certificate.
    write_file /etc/nginx/sites-available/000-default-deny 0644 root:root <<'CONF'
# Managed by ubuntu-laravel-server-setup
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    listen 443 ssl default_server;
    listen [::]:443 ssl default_server;
    server_name _;
    ssl_reject_handshake on;
    return 444;
}
CONF
    changed=$((changed | FILE_CHANGED))
    if probe test -L /etc/nginx/sites-enabled/default; then
        run rm -f /etc/nginx/sites-enabled/default
        changed=1
    fi
    if ! probe test -L /etc/nginx/sites-enabled/000-default-deny; then
        run ln -sfn /etc/nginx/sites-available/000-default-deny /etc/nginx/sites-enabled/000-default-deny
        changed=1
    fi

    nginx_test_or_revert /etc/nginx/conf.d/laravel-server.conf /etc/nginx/sites-enabled/000-default-deny
    run systemctl enable --now nginx
    if [[ "$changed" == 1 ]]; then
        run systemctl reload nginx
    fi
}

ppa_ondrej_present() {
    grep -rqs 'ondrej/php' /etc/apt/sources.list.d/
}

step_php() {
    step "PHP $PHP_VERSION"
    local v=$PHP_VERSION ext packages=() changed=0

    if [[ "$PHP_USE_PPA" == yes ]]; then
        if probe ppa_ondrej_present; then
            ok "ondrej/php PPA already configured"
        else
            info "Adding the ondrej/php PPA (third-party archive maintained by Ondrej Sury)"
            apt_install software-properties-common
            run add-apt-repository -y ppa:ondrej/php
            apt_update
        fi
    fi

    for ext in $PHP_EXTENSIONS; do
        packages+=("php${v}-${ext}")
    done
    apt_install "${packages[@]}"

    local opcache_ts=0
    [[ "$PHP_OPCACHE_CHECK_TIMESTAMPS" == yes ]] && opcache_ts=1

    write_file "/etc/php/$v/fpm/conf.d/99-laravel.ini" 0644 root:root <<INI
; Managed by ubuntu-laravel-server-setup
memory_limit = $PHP_MEMORY_LIMIT
upload_max_filesize = $PHP_UPLOAD_MAX
post_max_size = $PHP_UPLOAD_MAX
max_execution_time = 60
expose_php = Off
display_errors = Off
log_errors = On

opcache.enable = 1
opcache.memory_consumption = 256
opcache.interned_strings_buffer = 32
opcache.max_accelerated_files = 30000
opcache.validate_timestamps = $opcache_ts
opcache.save_comments = 1

realpath_cache_size = 4096K
realpath_cache_ttl = 600
INI
    changed=$((changed | FILE_CHANGED))

    write_file "/etc/php/$v/cli/conf.d/99-laravel.ini" 0644 root:root <<INI
; Managed by ubuntu-laravel-server-setup
memory_limit = 512M
expose_php = Off
INI

    # Group-writable files (umask 002) so PHP-FPM (www-data) and the deploy
    # user can both write to storage/ and bootstrap/cache/.
    write_file "/etc/systemd/system/php${v}-fpm.service.d/laravel-umask.conf" 0644 root:root <<'UNIT'
# Managed by ubuntu-laravel-server-setup
[Service]
UMask=0002
UNIT
    if [[ "$FILE_CHANGED" == 1 ]]; then
        run systemctl daemon-reload
        changed=1
    fi

    # Make `php` on the command line the configured version.
    run update-alternatives --set php "/usr/bin/php$v"

    run systemctl enable --now "php${v}-fpm"
    if [[ "$changed" == 1 ]]; then
        run "php-fpm$v" -t
        run systemctl restart "php${v}-fpm"
    fi

    ensure_fpm_reload_sudoers "$DEPLOY_USER" "$v"
}

# sha384_of FILE: hex SHA-384 digest.
sha384_of() {
    sha384sum "$1" | awk '{print $1}'
}

# verify_sha384 FILE EXPECTED: succeed only if FILE's SHA-384 equals EXPECTED.
verify_sha384() {
    local file=$1 expected=$2 actual
    [[ "$expected" =~ ^[0-9a-f]{96}$ ]] || return 1
    actual=$(sha384_of "$file") || return 1
    [[ "$actual" == "$expected" ]]
}

step_composer() {
    step "Composer"
    if probe test -x /usr/local/bin/composer; then
        ok "composer is installed ($(/usr/local/bin/composer --version 2>/dev/null | head -n1 || true))"
        return 0
    fi
    if is_dry_run; then
        info "[dry-run] download $COMPOSER_SIGNATURE_URL (expected SHA-384)"
        info "[dry-run] download $COMPOSER_INSTALLER_URL"
        info "[dry-run] verify the installer's SHA-384, abort on mismatch"
        info "[dry-run] php composer-setup.php --install-dir=/usr/local/bin --filename=composer"
        return 0
    fi

    local tmp expected
    tmp=$(mktemp -d)
    expected=$(curl -fsSL "$COMPOSER_SIGNATURE_URL")
    curl -fsSL "$COMPOSER_INSTALLER_URL" -o "$tmp/composer-setup.php"
    if ! verify_sha384 "$tmp/composer-setup.php" "$expected"; then
        rm -rf "$tmp"
        die "Composer installer checksum mismatch; not installing (see https://getcomposer.org/download/)"
    fi
    ok "installer signature verified"
    php "$tmp/composer-setup.php" --quiet --install-dir=/usr/local/bin --filename=composer
    rm -rf "$tmp"
    ok "$(/usr/local/bin/composer --version 2>/dev/null | head -n1)"
}
