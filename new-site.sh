#!/usr/bin/env bash
# Create everything a Laravel site needs on a server prepared by setup.sh:
# directories, Nginx server block, optional PHP-FPM pool, database, queue
# workers, scheduler and Let's Encrypt certificate.
#
#   sudo laravel-new-site example.com --alias www.example.com --db --queue --scheduler --ssl
#   laravel-new-site example.com --dry-run
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
TEMPLATE_DIR="$SCRIPT_DIR/templates"
SERVER_CONF="${LARAVEL_SERVER_CONF:-/etc/laravel-server/server.conf}"
SERVER_KEYS=(DEPLOY_USER PHP_VERSION WEB_ROOT DB_ENGINE CERTBOT_EMAIL)

# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

usage() {
    cat <<'EOF'
Usage: sudo laravel-new-site <domain> [options]

Options:
  --alias NAME        extra server name, e.g. www.example.com (repeatable)
  --php VERSION       PHP version for this site (default: from server.conf)
  --repo URL          git repository, written to deploy.conf
  --branch NAME       branch or tag to deploy (default: main)
  --pool              dedicated PHP-FPM pool running as the deploy user
  --db                create a MySQL/MariaDB database and user; credentials go
                      into shared/.env (never printed)
  --queue             Supervisor queue workers
  --workers N         number of queue workers (default: 1)
  --scheduler         cron entry for `php artisan schedule:run`
  --ssl               Let's Encrypt certificate via certbot (DNS must point here)
  --email ADDRESS     e-mail for Let's Encrypt (default: CERTBOT_EMAIL)
  --force             rewrite an existing Nginx server block (re-run certbot afterwards)
  --config FILE       server settings (default: /etc/laravel-server/server.conf)
  -n, --dry-run       print the plan without changing anything
  -h, --help          show this help
EOF
}

DOMAIN=""
ALIASES=()
OPT_PHP=""
REPO=""
BRANCH="main"
WITH_POOL=0
WITH_DB=0
WITH_QUEUE=0
WORKERS=1
WITH_SCHEDULER=0
WITH_SSL=0
EMAIL=""
FORCE=0

parse_args() {
    while (($# > 0)); do
        case "$1" in
            --alias) ALIASES+=("${2:?--alias needs a name}") && shift 2 ;;
            --php) OPT_PHP=${2:?--php needs a version} && shift 2 ;;
            --repo) REPO=${2:?--repo needs a URL} && shift 2 ;;
            --branch) BRANCH=${2:?--branch needs a name} && shift 2 ;;
            --pool) WITH_POOL=1 && shift ;;
            --db) WITH_DB=1 && shift ;;
            --queue) WITH_QUEUE=1 && shift ;;
            --workers) WORKERS=${2:?--workers needs a number} && shift 2 ;;
            --scheduler) WITH_SCHEDULER=1 && shift ;;
            --ssl) WITH_SSL=1 && shift ;;
            --email) EMAIL=${2:?--email needs an address} && shift 2 ;;
            --force) FORCE=1 && shift ;;
            --config) SERVER_CONF=${2:?--config needs a file} && shift 2 ;;
            -n | --dry-run) DRY_RUN=1 && shift ;;
            -v | --verbose) VERBOSE=1 && shift ;;
            -h | --help) usage && exit 0 ;;
            -*) die "unknown option: $1 (see --help)" ;;
            *)
                [[ -z "$DOMAIN" ]] || die "only one domain per run (use --alias for more names)"
                DOMAIN=$1
                shift
                ;;
        esac
    done
}

load_server_settings() {
    DEPLOY_USER="deploy"
    PHP_VERSION="8.4"
    WEB_ROOT="/var/www"
    DB_ENGINE="mysql"
    CERTBOT_EMAIL=""
    if [[ -f "$SERVER_CONF" ]]; then
        load_config "$SERVER_CONF" "${SERVER_KEYS[@]}"
    elif ! is_dry_run; then
        warn "$SERVER_CONF not found (was setup.sh run?); using defaults"
    fi
    [[ -n "$OPT_PHP" ]] && PHP_VERSION=$OPT_PHP
    [[ -n "$EMAIL" ]] || EMAIL=$CERTBOT_EMAIL
}

validate_args() {
    local name
    [[ -n "$DOMAIN" ]] || {
        usage >&2
        exit 1
    }
    valid_domain "$DOMAIN" || die "not a valid lowercase domain name: $DOMAIN"
    for name in "${ALIASES[@]}"; do
        valid_domain "$name" || die "not a valid lowercase domain name: $name"
    done
    valid_php_version "$PHP_VERSION" || die "invalid PHP version: $PHP_VERSION"
    valid_username "$DEPLOY_USER" || die "invalid DEPLOY_USER in $SERVER_CONF"
    valid_abs_path "$WEB_ROOT" || die "invalid WEB_ROOT in $SERVER_CONF"
    [[ "$WORKERS" =~ ^[1-9][0-9]?$ ]] || die "--workers must be 1-99"
    [[ "$BRANCH" =~ ^[A-Za-z0-9._/-]+$ && "$BRANCH" != -* ]] || die "invalid branch name: $BRANCH"
    if [[ -n "$REPO" && ("$REPO" == -* || "$REPO" =~ [[:space:]\"\'\$\`]) ]]; then
        die "invalid repository URL: $REPO"
    fi
    if ((WITH_SSL)); then
        [[ -n "$EMAIL" ]] || die "--ssl needs --email (or CERTBOT_EMAIL in $SERVER_CONF)"
        valid_email "$EMAIL" || die "invalid e-mail address: $EMAIL"
    fi
    if ((WITH_DB)) && [[ "$DB_ENGINE" == none ]]; then
        die "--db needs a database server (DB_ENGINE is none in $SERVER_CONF)"
    fi
}

db_user_exists() {
    [[ -n "$(mysql --protocol=socket --user=root --batch --skip-column-names \
        -e "SELECT 1 FROM mysql.user WHERE User='$1' AND Host='localhost'" 2>/dev/null)" ]]
}

# create_database NAME: creates database and user NAME@localhost with a
# random password, stored in DB_PASSWORD. The SQL is sent on stdin so the
# password never shows up in the process list, and it is never printed.
DB_PASSWORD=""
DB_CREATED=0
create_database() {
    local name=$1
    if probe db_user_exists "$name"; then
        warn "database user $name already exists; its password is left unchanged"
        return 0
    fi
    if is_dry_run; then
        info "[dry-run] mysql: CREATE DATABASE IF NOT EXISTS \`$name\` (utf8mb4); CREATE USER '$name'@'localhost' IDENTIFIED BY '<random>'; GRANT ALL ON \`$name\`.*"
        return 0
    fi
    DB_PASSWORD=$(random_secret 24)
    mysql --protocol=socket --user=root --batch <<SQL
CREATE DATABASE IF NOT EXISTS \`$name\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER '$name'@'localhost' IDENTIFIED BY '$DB_PASSWORD';
GRANT ALL PRIVILEGES ON \`$name\`.* TO '$name'@'localhost';
FLUSH PRIVILEGES;
SQL
    DB_CREATED=1
    ok "created database and user $name"
}

app_key() {
    printf 'base64:%s' "$(head -c 32 /dev/urandom | base64 -w0)"
}

write_env_file() {
    local env_file=$1 slug=$2 key db_name="" db_user="" db_pass="" scheme=http
    ((WITH_SSL)) && scheme=https
    if ((WITH_DB)); then
        db_name=$slug
        db_user=$slug
    fi
    if is_dry_run; then
        key="<random value on a real run>"
        ((WITH_DB)) && db_pass="<random value on a real run>"
    else
        key=$(app_key)
        db_pass=$DB_PASSWORD
    fi
    write_file "$env_file" 0640 "$DEPLOY_USER:www-data" <<ENV
APP_NAME=Laravel
APP_ENV=production
APP_KEY=$key
APP_DEBUG=false
APP_URL=$scheme://$DOMAIN

LOG_CHANNEL=stack
LOG_STACK=single
LOG_LEVEL=warning

DB_CONNECTION=mysql
DB_HOST=127.0.0.1
DB_PORT=3306
DB_DATABASE=$db_name
DB_USERNAME=$db_user
DB_PASSWORD=$db_pass

# Switch these to redis if Redis is installed (INSTALL_REDIS=yes).
SESSION_DRIVER=database
CACHE_STORE=database
QUEUE_CONNECTION=database
REDIS_HOST=127.0.0.1
REDIS_PORT=6379
ENV
}

main() {
    parse_args "$@"
    load_server_settings
    validate_args
    require_root

    local slug site_dir socket php_bin pool_file nginx_file program cron_file dir names content
    slug=$(site_slug "$DOMAIN")
    site_dir="$WEB_ROOT/$DOMAIN"
    php_bin="/usr/bin/php$PHP_VERSION"
    socket="/run/php/php${PHP_VERSION}-fpm.sock"
    names="$DOMAIN${ALIASES[*]:+ ${ALIASES[*]}}"

    is_dry_run && printf 'Dry run: nothing will be changed.\n'

    if ! is_dry_run; then
        command -v nginx >/dev/null || die "nginx is not installed; run setup.sh first"
        [[ -x "$php_bin" ]] || die "$php_bin not found; install PHP $PHP_VERSION first"
        user_exists "$DEPLOY_USER" || die "user $DEPLOY_USER does not exist; run setup.sh first"
    fi

    step "Directories ($site_dir)"
    run install -d -m 0755 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$site_dir" "$site_dir/releases" "$site_dir/shared"
    # Shared storage: group www-data + setgid, so PHP-FPM and the deploy user
    # can both write (see the umask settings in setup.sh).
    for dir in storage storage/app storage/app/public storage/framework storage/framework/cache \
        storage/framework/cache/data storage/framework/sessions storage/framework/views storage/logs; do
        run install -d -m 2775 -o "$DEPLOY_USER" -g www-data "$site_dir/shared/$dir"
    done

    if ((WITH_DB)); then
        step "Database ($slug)"
        create_database "$slug"
    fi

    step "Environment file"
    if probe test -e "$site_dir/shared/.env"; then
        ok "shared/.env exists; not touching it"
        if ((DB_CREATED)); then
            write_file "$site_dir/shared/.env.db-credentials" 0600 "$DEPLOY_USER:$DEPLOY_USER" <<CREDS
# New database credentials for $DOMAIN. Copy them into shared/.env, then delete this file.
DB_DATABASE=$slug
DB_USERNAME=$slug
DB_PASSWORD=$DB_PASSWORD
CREDS
            note "Database credentials are in $site_dir/shared/.env.db-credentials (mode 0600). Merge them into shared/.env and delete the file."
        fi
    else
        write_env_file "$site_dir/shared/.env" "$slug"
        if ((WITH_DB && !DB_CREATED)) && ! is_dry_run; then
            note "The database user existed already: fill in DB_PASSWORD in $site_dir/shared/.env."
        fi
        note "Review $site_dir/shared/.env (APP_NAME, mail settings, ...). APP_KEY was created."
    fi

    step "Deploy settings"
    if probe test -e "$site_dir/deploy.conf"; then
        ok "deploy.conf exists; not touching it"
        [[ -n "$REPO" ]] && warn "--repo ignored because $site_dir/deploy.conf exists; edit it there"
    else
        content=$(render_template "$TEMPLATE_DIR/deploy.conf.tpl" \
            "DOMAIN=$DOMAIN" "REPO=$REPO" "BRANCH=$BRANCH" "PHP_VERSION=$PHP_VERSION")
        write_file "$site_dir/deploy.conf" 0644 "$DEPLOY_USER:$DEPLOY_USER" <<<"$content"
        [[ -n "$REPO" ]] || note "Set REPO in $site_dir/deploy.conf before the first deploy."
    fi

    if ((WITH_POOL)); then
        step "PHP-FPM pool"
        socket="/run/php/php${PHP_VERSION}-fpm-${slug}.sock"
        pool_file="/etc/php/$PHP_VERSION/fpm/pool.d/$slug.conf"
        content=$(render_template "$TEMPLATE_DIR/php-fpm-pool.conf.tpl" \
            "DOMAIN=$DOMAIN" "POOL=$slug" "POOL_USER=$DEPLOY_USER" "SOCKET=$socket" "SITE_DIR=$site_dir")
        write_file "$pool_file" 0644 root:root <<<"$content"
        if [[ "$FILE_CHANGED" == 1 ]]; then
            if ! is_dry_run && ! "php-fpm$PHP_VERSION" -t 2>/dev/null; then
                rm -f "$pool_file"
                die "php-fpm$PHP_VERSION -t failed; removed $pool_file"
            fi
            run systemctl reload "php${PHP_VERSION}-fpm"
        fi
    fi

    step "Nginx"
    nginx_file="/etc/nginx/sites-available/$DOMAIN.conf"
    if probe test -e "$nginx_file" && ((FORCE == 0)); then
        ok "$nginx_file exists; not touching it (use --force to regenerate)"
    else
        content=$(render_template "$TEMPLATE_DIR/nginx-site.conf.tpl" \
            "DOMAIN=$DOMAIN" "SERVER_NAMES=$names" "SITE_DIR=$site_dir" "PHP_SOCKET=$socket")
        write_file "$nginx_file" 0644 root:root <<<"$content"
    fi
    run ln -sfn "$nginx_file" "/etc/nginx/sites-enabled/$DOMAIN.conf"
    if is_dry_run; then
        info "[dry-run] nginx -t (on failure the site is disabled again)"
    elif ! nginx -t 2>/dev/null; then
        nginx -t || true
        rm -f "/etc/nginx/sites-enabled/$DOMAIN.conf"
        die "nginx configuration test failed; the site was disabled again"
    fi
    run systemctl reload nginx

    if ((WITH_QUEUE)); then
        step "Queue workers"
        if ! is_dry_run && [[ ! -d /etc/supervisor/conf.d ]]; then
            die "Supervisor is not installed (INSTALL_SUPERVISOR=yes in setup.conf)"
        fi
        program="${slug}-worker"
        content=$(render_template "$TEMPLATE_DIR/supervisor-worker.conf.tpl" "DOMAIN=$DOMAIN" \
            "PROGRAM=$program" "SITE_DIR=$site_dir" "PHP_BIN=$php_bin" "DEPLOY_USER=$DEPLOY_USER" "WORKERS=$WORKERS")
        write_file "/etc/supervisor/conf.d/$program.conf" 0644 root:root <<<"$content"
        run supervisorctl reread
        run supervisorctl update
    fi

    if ((WITH_SCHEDULER)); then
        step "Scheduler"
        # cron ignores files in /etc/cron.d whose names contain a dot.
        cron_file="/etc/cron.d/laravel-scheduler-$slug"
        content=$(render_template "$TEMPLATE_DIR/cron-scheduler.tpl" \
            "DOMAIN=$DOMAIN" "SITE_DIR=$site_dir" "PHP_BIN=$php_bin" "DEPLOY_USER=$DEPLOY_USER")
        write_file "$cron_file" 0644 root:root <<<"$content"
    fi

    # deploy.sh reloads this PHP version's FPM; allow that without a password.
    step "Deploy permissions"
    ensure_fpm_reload_sudoers "$DEPLOY_USER" "$PHP_VERSION"

    if ((WITH_SSL)); then
        step "Let's Encrypt"
        local certbot_args=(certbot --nginx --non-interactive --agree-tos --email "$EMAIL" --redirect -d "$DOMAIN")
        for dir in "${ALIASES[@]}"; do
            certbot_args+=(-d "$dir")
        done
        if ! run "${certbot_args[@]}"; then
            warn "certbot failed; the site works over HTTP. Check that DNS for $names points to this server, then run: sudo ${certbot_args[*]}"
        fi
    fi

    step "Done"
    is_dry_run && info "Dry run finished. Nothing was changed."
    local n
    for n in "${SUMMARY_NOTES[@]}"; do
        info "- $n"
    done
    info "Next: as $DEPLOY_USER, run: laravel-deploy $DOMAIN"
}

SUMMARY_NOTES=()
note() { SUMMARY_NOTES+=("$1"); }

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
