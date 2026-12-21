#!/usr/bin/env bash
# Zero-downtime deploys for sites created with laravel-new-site.
#
# Layout:  <site>/releases/<YYYYmmddHHMMSS>/   one directory per deploy
#          <site>/shared/.env, shared/storage/  kept across releases
#          <site>/current -> releases/<name>    switched atomically
#
# Everything that can fail (clone, composer, npm, migrations, caches) runs
# before the switch. If any of it fails, the half-built release is removed
# and the live site is untouched.
#
#   laravel-deploy example.com [--migrate] [--branch NAME] [--keep N]
#   laravel-deploy example.com --rollback
#   laravel-deploy example.com --list
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
SERVER_CONF="${LARAVEL_SERVER_CONF:-/etc/laravel-server/server.conf}"
COMPOSER_BIN="${COMPOSER_BIN:-/usr/local/bin/composer}"
DEPLOY_KEYS=(REPO BRANCH PHP_VERSION KEEP_RELEASES RUN_MIGRATIONS BUILD_ASSETS KEEP_NODE_MODULES HEALTH_URL)

# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

usage() {
    cat <<'EOF'
Usage: laravel-deploy <domain> [options]      (run as the deploy user, not root)

Options:
  --branch NAME     deploy this branch or tag instead of BRANCH in deploy.conf
  --migrate         run `php artisan migrate --force` before switching
  --no-migrate      do not migrate, even if RUN_MIGRATIONS=yes
  --keep N          keep N releases (default: KEEP_RELEASES in deploy.conf)
  --no-assets       skip the npm build
  --rollback        switch back to the previous release
  --list            list releases and show the current one
  --path DIR        site directory (default: WEB_ROOT/<domain>)
  -n, --dry-run     print the plan without changing anything
  -h, --help        show this help
EOF
}

# ------------------------------------------------------------- releases

RELEASE_RE='^[0-9]{14}$'

# list_releases SITE_DIR: release names, oldest first.
list_releases() {
    local dir name
    for dir in "$1"/releases/*/; do
        name=${dir%/}
        name=${name##*/}
        if [[ "$name" =~ $RELEASE_RE ]]; then
            printf '%s\n' "$name"
        fi
    done
    return 0
}

# Marker file in a release that was live and then rolled back.
ROLLED_BACK_MARK=".rolled-back"

is_rolled_back() { [[ -e "$1/releases/$2/$ROLLED_BACK_MARK" ]]; }

# releases_to_prune SITE_DIR KEEP CURRENT: releases to delete, keeping the
# newest KEEP and never the current one. When KEEP is 2 or more, the release
# --rollback would use also stays, even if newer ones were all rolled back.
releases_to_prune() {
    local site=$1 keep=$2 current=$3 all=() i previous=""
    mapfile -t all < <(list_releases "$site")
    if ((keep > 1)); then
        previous=$(previous_release "$site" "$current") || previous=""
    fi
    for ((i = 0; i < ${#all[@]} - keep; i++)); do
        [[ "${all[i]}" == "$current" || "${all[i]}" == "$previous" ]] && continue
        printf '%s\n' "${all[i]}"
    done
    return 0
}

# previous_release SITE_DIR CURRENT: the newest release older than CURRENT
# that was not rolled back.
previous_release() {
    local site=$1 current=$2 name prev="" found=0
    while IFS= read -r name; do
        if [[ "$name" == "$current" ]]; then
            found=1
            break
        fi
        is_rolled_back "$site" "$name" || prev=$name
    done < <(list_releases "$site")
    [[ "$found" == 1 && -n "$prev" ]] || return 1
    printf '%s\n' "$prev"
}

# current_release SITE_DIR: name of the release `current` points to.
current_release() {
    local target
    target=$(readlink "$1/current" 2>/dev/null) || return 1
    target=${target%/}
    printf '%s\n' "${target##*/}"
}

new_release_name() { date -u +%Y%m%d%H%M%S; }

# ---------------------------------------------------------------- steps

SITE_DIR=""
RELEASE=""
RELEASE_DIR=""
SWITCHED=0

# Remove a half-built release if the deploy stops before the switch.
cleanup_failed_release() {
    local status=$?
    if ((status != 0)) && [[ -n "$RELEASE_DIR" && "$SWITCHED" == 0 ]] && ! is_dry_run; then
        warn "deploy failed; removing $RELEASE_DIR (the live release was not changed)"
        rm -rf -- "$RELEASE_DIR"
    fi
}

artisan() {
    run "$PHP_BIN" "$RELEASE_DIR/artisan" "$@" --no-interaction
}

# switch_to NAME: atomically point `current` at releases/NAME.
switch_to() {
    run ln -sfn "releases/$1" "$SITE_DIR/current.new"
    run mv -Tf "$SITE_DIR/current.new" "$SITE_DIR/current"
}

reload_php_fpm() {
    # Allowed without a password by /etc/sudoers.d/91-laravel-php*-fpm-reload.
    run sudo -n /usr/bin/systemctl reload "php${PHP_VERSION}-fpm" ||
        warn "could not reload php${PHP_VERSION}-fpm (sudo rule missing?); OPcache may serve old code until it is reloaded"
}

restart_queue() {
    run "$PHP_BIN" "$SITE_DIR/current/artisan" queue:restart --no-interaction ||
        warn "php artisan queue:restart failed"
}

# load_node: make npm available, loading nvm for this user if needed.
load_node() {
    command -v npm >/dev/null 2>&1 && return 0
    if [[ -s "${NVM_DIR:-$HOME/.nvm}/nvm.sh" ]]; then
        # shellcheck source=/dev/null
        . "${NVM_DIR:-$HOME/.nvm}/nvm.sh"
    fi
    command -v npm >/dev/null 2>&1
}

build_assets() {
    if [[ "$BUILD_ASSETS" == no ]]; then
        info "BUILD_ASSETS=no, skipping"
        return 0
    fi
    if ! is_dry_run && [[ ! -f "$RELEASE_DIR/package.json" ]]; then
        [[ "$BUILD_ASSETS" == yes ]] && die "BUILD_ASSETS=yes but the release has no package.json"
        info "no package.json, skipping"
        return 0
    fi
    if ! is_dry_run && ! load_node; then
        [[ "$BUILD_ASSETS" == yes ]] && die "npm not found (install Node.js with setup.sh)"
        warn "npm not found; skipping the asset build"
        return 0
    fi
    if is_dry_run || [[ -f "$RELEASE_DIR/package-lock.json" ]]; then
        run npm --prefix "$RELEASE_DIR" ci --no-audit --no-fund
    else
        run npm --prefix "$RELEASE_DIR" install --no-audit --no-fund
    fi
    run npm --prefix "$RELEASE_DIR" run build
    if [[ "$KEEP_NODE_MODULES" != yes ]]; then
        run rm -rf "$RELEASE_DIR/node_modules"
    fi
}

do_deploy() {
    local commit name
    RELEASE=$(new_release_name)
    RELEASE_DIR="$SITE_DIR/releases/$RELEASE"
    if ! is_dry_run && [[ -e "$RELEASE_DIR" ]]; then
        die "$RELEASE_DIR already exists; wait a second and try again"
    fi

    step "Release $RELEASE ($BRANCH)"
    run git clone --quiet --depth 1 --single-branch --branch "$BRANCH" -- "$REPO" "$RELEASE_DIR"
    if ! is_dry_run; then
        commit=$(git -C "$RELEASE_DIR" rev-parse --short HEAD)
        info "commit $commit"
    fi

    step "Shared files"
    if ! is_dry_run && [[ ! -f "$SITE_DIR/shared/.env" ]]; then
        die "$SITE_DIR/shared/.env is missing (laravel-new-site creates it)"
    fi
    run rm -rf "$RELEASE_DIR/storage"
    run ln -s "$SITE_DIR/shared/storage" "$RELEASE_DIR/storage"
    run ln -sfn "$SITE_DIR/shared/.env" "$RELEASE_DIR/.env"

    step "Composer"
    run "$PHP_BIN" "$COMPOSER_BIN" install --working-dir="$RELEASE_DIR" \
        --no-dev --prefer-dist --no-interaction --no-progress --optimize-autoloader

    step "Front-end assets"
    build_assets

    step "Laravel"
    # PHP-FPM (www-data) may need to write here as well.
    run chgrp -R www-data "$RELEASE_DIR/bootstrap/cache"
    run chmod -R g+w "$RELEASE_DIR/bootstrap/cache"
    artisan storage:link
    if [[ "$RUN_MIGRATIONS" == yes ]]; then
        artisan migrate --force
    else
        info "migrations not run (use --migrate or RUN_MIGRATIONS=yes)"
    fi
    artisan optimize

    step "Switch"
    local previous=""
    previous=$(current_release "$SITE_DIR" || true)
    switch_to "$RELEASE"
    SWITCHED=1
    ok "current -> releases/$RELEASE"
    reload_php_fpm
    restart_queue

    if [[ -n "$HEALTH_URL" ]] && is_dry_run; then
        run curl -fsS --max-time 20 -o /dev/null "$HEALTH_URL"
        info "[dry-run] on failure: switch back to the previous release and exit with an error"
    elif [[ -n "$HEALTH_URL" ]]; then
        if curl -fsS --max-time 20 -o /dev/null "$HEALTH_URL"; then
            ok "health check passed: $HEALTH_URL"
        elif [[ -n "$previous" ]]; then
            warn "health check failed: $HEALTH_URL; rolling back to $previous"
            switch_to "$previous"
            mark_rolled_back "$RELEASE"
            reload_php_fpm
            restart_queue
            die "deploy of $RELEASE rolled back (release kept for inspection in releases/$RELEASE)"
        else
            die "health check failed: $HEALTH_URL (no previous release to roll back to)"
        fi
    fi

    step "Cleanup"
    local pruned=0
    while IFS= read -r name; do
        run rm -rf -- "$SITE_DIR/releases/$name"
        pruned=$((pruned + 1))
    done < <(releases_to_prune "$SITE_DIR" "$KEEP_RELEASES" "$RELEASE")
    ((pruned > 0)) || info "nothing to prune (keeping $KEEP_RELEASES releases)"

    step "Deployed $RELEASE"
}

# mark_rolled_back RELEASE: later rollbacks skip this release.
mark_rolled_back() {
    run touch "$SITE_DIR/releases/$1/$ROLLED_BACK_MARK" ||
        warn "could not mark releases/$1; a later --rollback may return to it"
}

do_rollback() {
    local current previous
    step "Rollback"
    current=$(current_release "$SITE_DIR") || die "no current release in $SITE_DIR"
    previous=$(previous_release "$SITE_DIR" "$current") || die "no earlier release to roll back to (current is $current)"
    switch_to "$previous"
    ok "current -> releases/$previous (was $current)"
    mark_rolled_back "$current"
    reload_php_fpm
    restart_queue
    warn "database migrations are not reverted automatically"
}

do_list() {
    local current name
    current=$(current_release "$SITE_DIR" || true)
    while IFS= read -r name; do
        if [[ "$name" == "$current" ]]; then
            printf '%s  <- current\n' "$name"
        elif is_rolled_back "$SITE_DIR" "$name"; then
            printf '%s  (rolled back)\n' "$name"
        else
            printf '%s\n' "$name"
        fi
    done < <(list_releases "$SITE_DIR")
}

# ----------------------------------------------------------------- main

DOMAIN=""
MODE="deploy"
OPT_BRANCH=""
OPT_MIGRATE=""
OPT_KEEP=""
OPT_NO_ASSETS=0
OPT_PATH=""

parse_args() {
    while (($# > 0)); do
        case "$1" in
            --branch) OPT_BRANCH=${2:?--branch needs a name} && shift 2 ;;
            --migrate) OPT_MIGRATE=yes && shift ;;
            --no-migrate) OPT_MIGRATE=no && shift ;;
            --keep) OPT_KEEP=${2:?--keep needs a number} && shift 2 ;;
            --no-assets) OPT_NO_ASSETS=1 && shift ;;
            --rollback) MODE=rollback && shift ;;
            --list) MODE=list && shift ;;
            --path) OPT_PATH=${2:?--path needs a directory} && shift 2 ;;
            -n | --dry-run) DRY_RUN=1 && shift ;;
            -h | --help) usage && exit 0 ;;
            -*) die "unknown option: $1 (see --help)" ;;
            *)
                [[ -z "$DOMAIN" ]] || die "only one site per run"
                DOMAIN=$1
                shift
                ;;
        esac
    done
}

load_settings() {
    WEB_ROOT="/var/www"
    DEPLOY_USER=""
    PHP_VERSION="8.4"
    # server.conf may also hold DB_ENGINE and CERTBOT_EMAIL (new-site.sh uses
    # them). They are accepted here so the file loads, but deploys ignore them.
    if [[ -f "$SERVER_CONF" ]]; then
        load_config "$SERVER_CONF" DEPLOY_USER PHP_VERSION WEB_ROOT DB_ENGINE CERTBOT_EMAIL
    fi

    if [[ -n "$OPT_PATH" ]]; then
        SITE_DIR=${OPT_PATH%/}
    else
        [[ -n "$DOMAIN" ]] || {
            usage >&2
            exit 1
        }
        valid_domain "$DOMAIN" || die "not a valid domain: $DOMAIN"
        SITE_DIR="$WEB_ROOT/$DOMAIN"
    fi
    [[ -d "$SITE_DIR" ]] || die "$SITE_DIR does not exist (create the site with laravel-new-site)"

    REPO=""
    BRANCH="main"
    KEEP_RELEASES="5"
    RUN_MIGRATIONS="no"
    BUILD_ASSETS="auto"
    KEEP_NODE_MODULES="no"
    HEALTH_URL=""
    load_config "$SITE_DIR/deploy.conf" "${DEPLOY_KEYS[@]}"

    [[ -n "$OPT_BRANCH" ]] && BRANCH=$OPT_BRANCH
    [[ -n "$OPT_MIGRATE" ]] && RUN_MIGRATIONS=$OPT_MIGRATE
    [[ -n "$OPT_KEEP" ]] && KEEP_RELEASES=$OPT_KEEP
    ((OPT_NO_ASSETS)) && BUILD_ASSETS=no
    PHP_BIN="/usr/bin/php$PHP_VERSION"

    valid_php_version "$PHP_VERSION" || die "invalid PHP_VERSION: $PHP_VERSION"
    [[ "$KEEP_RELEASES" =~ ^[1-9][0-9]?$ ]] || die "KEEP_RELEASES must be 1-99"
    is_yes_no "$RUN_MIGRATIONS" || die "RUN_MIGRATIONS must be yes or no"
    is_yes_no "$KEEP_NODE_MODULES" || die "KEEP_NODE_MODULES must be yes or no"
    [[ "$BUILD_ASSETS" =~ ^(auto|yes|no)$ ]] || die "BUILD_ASSETS must be auto, yes or no"
    [[ -z "$HEALTH_URL" || "$HEALTH_URL" =~ ^https?://[^[:space:]]+$ ]] || die "HEALTH_URL must be an http(s) URL"
    if [[ "$MODE" == deploy ]]; then
        [[ -n "$REPO" ]] || die "REPO is empty in $SITE_DIR/deploy.conf"
        [[ "$REPO" != -* ]] || die "invalid REPO: $REPO"
        [[ "$BRANCH" =~ ^[A-Za-z0-9._/-]+$ && "$BRANCH" != -* ]] || die "invalid branch name: $BRANCH"
    fi
}

main() {
    parse_args "$@"
    load_settings

    if [[ "$MODE" == list ]]; then
        do_list
        return 0
    fi

    if ! is_dry_run; then
        [[ "${EUID:-$(id -u)}" -ne 0 ]] ||
            die "do not deploy as root (files would become root-owned); run: sudo -iu ${DEPLOY_USER:-deploy} laravel-deploy ${DOMAIN:-<domain>}"
        [[ -x "$PHP_BIN" ]] || die "$PHP_BIN not found"
        # One deploy at a time per site.
        exec 9>"$SITE_DIR/.deploy.lock"
        flock -n 9 || die "another deploy of this site is running"
    else
        printf 'Dry run: nothing will be changed. Site: %s\n' "$SITE_DIR"
    fi

    # Files created during the deploy stay writable for the www-data group.
    umask 002
    trap cleanup_failed_release EXIT

    case "$MODE" in
        deploy) do_deploy ;;
        rollback) do_rollback ;;
    esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
