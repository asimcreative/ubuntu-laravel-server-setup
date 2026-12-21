#!/usr/bin/env bash
# Provision a fresh Ubuntu 24.04 LTS server for Laravel applications.
#
#   sudo ./setup.sh --config setup.conf            # apply
#   ./setup.sh --config setup.conf --dry-run       # print the plan only
#
# Safe to run again: every step checks the current state first.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
SETUP_VERSION="1.0.2"
# shellcheck disable=SC2034 # read by lib/steps/00-preflight.sh
OS_RELEASE_FILE="${ULSS_OS_RELEASE:-/etc/os-release}"
LOG_FILE="/var/log/laravel-server-setup.log"

# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
for step_file in "$SCRIPT_DIR"/lib/steps/*.sh; do
    # shellcheck source=/dev/null
    source "$step_file"
done
unset step_file

SETUP_KEYS=(
    DEPLOY_USER DEPLOY_SSH_PUBKEY DEPLOY_SSH_PUBKEY_FILE DEPLOY_SUDO
    SSH_PORT DISABLE_ROOT_LOGIN DISABLE_PASSWORD_AUTH SKIP_SSH_LOGIN_CHECK
    TIMEZONE SWAP_SIZE SWAPPINESS UPGRADE_PACKAGES
    ENABLE_UFW ENABLE_FAIL2BAN ENABLE_UNATTENDED_UPGRADES AUTO_REBOOT AUTO_REBOOT_TIME
    PHP_VERSION PHP_USE_PPA PHP_EXTENSIONS PHP_MEMORY_LIMIT PHP_UPLOAD_MAX PHP_OPCACHE_CHECK_TIMESTAMPS
    DB_ENGINE INSTALL_REDIS NODE_METHOD NODE_MAJOR NVM_VERSION
    INSTALL_SUPERVISOR INSTALL_CERTBOT CERTBOT_EMAIL
    WEB_ROOT LOG_RETENTION_DAYS ALLOW_UNSUPPORTED_OS
)

# Steps in the order they run. `--only` picks a subset (preflight always runs).
STEPS=(
    preflight packages timezone swap deploy_user firewall fail2ban unattended_upgrades
    nginx php composer database redis node supervisor certbot logrotate install_tools
    ssh_hardening
)

# The settings are read by lib/steps/*.sh. Those files are sourced in a loop,
# which static analysis cannot follow.
# shellcheck disable=SC2034
set_defaults() {
    DEPLOY_USER="deploy"
    DEPLOY_SSH_PUBKEY=""
    DEPLOY_SSH_PUBKEY_FILE=""
    DEPLOY_SUDO="password"
    SSH_PORT="22"
    DISABLE_ROOT_LOGIN="yes"
    DISABLE_PASSWORD_AUTH="yes"
    SKIP_SSH_LOGIN_CHECK="no"
    TIMEZONE="Asia/Karachi"
    SWAP_SIZE="2G"
    SWAPPINESS="10"
    UPGRADE_PACKAGES="yes"
    ENABLE_UFW="yes"
    ENABLE_FAIL2BAN="yes"
    ENABLE_UNATTENDED_UPGRADES="yes"
    AUTO_REBOOT="no"
    AUTO_REBOOT_TIME="04:00"
    PHP_VERSION="8.4"
    PHP_USE_PPA="yes"
    PHP_EXTENSIONS="cli fpm common mysql mbstring xml curl zip bcmath intl gd readline redis sqlite3 opcache"
    PHP_MEMORY_LIMIT="256M"
    PHP_UPLOAD_MAX="64M"
    PHP_OPCACHE_CHECK_TIMESTAMPS="no"
    DB_ENGINE="mysql"
    INSTALL_REDIS="yes"
    NODE_METHOD="nodesource"
    NODE_MAJOR="24"
    NVM_VERSION="v0.40.3"
    INSTALL_SUPERVISOR="yes"
    INSTALL_CERTBOT="yes"
    CERTBOT_EMAIL=""
    WEB_ROOT="/var/www"
    LOG_RETENTION_DAYS="14"
    ALLOW_UNSUPPORTED_OS="no"
}

# validate_config: check every setting, report all problems at once.
validate_config() {
    local errors=() key key_line

    valid_username "$DEPLOY_USER" || errors+=("DEPLOY_USER must be a lowercase Linux user name (not root)")
    if [[ -n "$DEPLOY_SSH_PUBKEY" ]] && ! valid_ssh_pubkey "$DEPLOY_SSH_PUBKEY"; then
        errors+=("DEPLOY_SSH_PUBKEY is not an OpenSSH public key line")
    fi
    if [[ -n "$DEPLOY_SSH_PUBKEY_FILE" ]] && ! valid_abs_path "$DEPLOY_SSH_PUBKEY_FILE"; then
        errors+=("DEPLOY_SSH_PUBKEY_FILE must be an absolute path")
    fi
    [[ "$DEPLOY_SUDO" == password || "$DEPLOY_SUDO" == nopasswd ]] ||
        errors+=("DEPLOY_SUDO must be password or nopasswd")
    valid_port "$SSH_PORT" || errors+=("SSH_PORT must be 1-65535")

    for key in DISABLE_ROOT_LOGIN DISABLE_PASSWORD_AUTH SKIP_SSH_LOGIN_CHECK UPGRADE_PACKAGES \
        ENABLE_UFW ENABLE_FAIL2BAN ENABLE_UNATTENDED_UPGRADES AUTO_REBOOT PHP_USE_PPA \
        PHP_OPCACHE_CHECK_TIMESTAMPS INSTALL_REDIS INSTALL_SUPERVISOR INSTALL_CERTBOT ALLOW_UNSUPPORTED_OS; do
        is_yes_no "${!key}" || errors+=("$key must be yes or no")
    done

    valid_timezone "$TIMEZONE" || errors+=("TIMEZONE must look like Region/City, e.g. Asia/Karachi or UTC")
    valid_swap_size "$SWAP_SIZE" || errors+=("SWAP_SIZE must be 0 or a size like 512M or 2G")
    if ! [[ "$SWAPPINESS" =~ ^[0-9]{1,3}$ ]] || ((10#$SWAPPINESS > 100)); then
        errors+=("SWAPPINESS must be 0-100")
    fi
    valid_hhmm "$AUTO_REBOOT_TIME" || errors+=("AUTO_REBOOT_TIME must be HH:MM (24h)")

    valid_php_version "$PHP_VERSION" || errors+=("PHP_VERSION must be 8.2 or newer, e.g. 8.4")
    if [[ "$PHP_USE_PPA" == no && "$PHP_VERSION" != "8.3" ]]; then
        errors+=("PHP_USE_PPA=no only works with PHP_VERSION=8.3 (the version Ubuntu 24.04 ships)")
    fi
    valid_word_list "$PHP_EXTENSIONS" || errors+=("PHP_EXTENSIONS must be a space-separated list of package suffixes")
    [[ " $PHP_EXTENSIONS " == *" fpm "* ]] || errors+=("PHP_EXTENSIONS must include fpm")
    [[ "$PHP_MEMORY_LIMIT" =~ ^[1-9][0-9]*[MG]$ ]] || errors+=("PHP_MEMORY_LIMIT must look like 256M or 1G")
    [[ "$PHP_UPLOAD_MAX" =~ ^[1-9][0-9]*[MG]$ ]] || errors+=("PHP_UPLOAD_MAX must look like 64M")

    [[ "$DB_ENGINE" =~ ^(mysql|mariadb|none)$ ]] || errors+=("DB_ENGINE must be mysql, mariadb or none")
    [[ "$NODE_METHOD" =~ ^(nodesource|nvm|none)$ ]] || errors+=("NODE_METHOD must be nodesource, nvm or none")
    valid_node_major "$NODE_MAJOR" || errors+=("NODE_MAJOR must be a major version such as 24")
    valid_nvm_version "$NVM_VERSION" || errors+=("NVM_VERSION must look like v0.40.3")
    if [[ -n "$CERTBOT_EMAIL" ]] && ! valid_email "$CERTBOT_EMAIL"; then
        errors+=("CERTBOT_EMAIL is not a valid e-mail address")
    fi

    valid_abs_path "$WEB_ROOT" || errors+=("WEB_ROOT must be an absolute path")
    if ! [[ "$LOG_RETENTION_DAYS" =~ ^[0-9]{1,3}$ ]] || ((10#$LOG_RETENTION_DAYS < 1)); then
        errors+=("LOG_RETENTION_DAYS must be 1-999")
    fi

    if ((${#errors[@]} > 0)); then
        for key_line in "${errors[@]}"; do
            printf '%serror:%s %s\n' "$C_RED" "$C_RESET" "$key_line" >&2
        done
        exit 1
    fi
}

usage() {
    cat <<EOF
ubuntu-laravel-server-setup $SETUP_VERSION

Usage: sudo ./setup.sh [options]

Options:
  -c, --config FILE   settings file (default: setup.conf next to this script)
  -n, --dry-run       print the plan without changing anything (no root needed)
  -v, --verbose       with --dry-run, also print the content of files
      --only STEPS    run only these steps (comma-separated); preflight always runs
      --list-steps    print the step names and exit
  -h, --help          show this help
EOF
}

CONFIG_FILE=""
ONLY_STEPS=""

parse_args() {
    while (($# > 0)); do
        case "$1" in
            -c | --config)
                [[ $# -ge 2 ]] || die "$1 needs a file"
                CONFIG_FILE=$2
                shift 2
                ;;
            -n | --dry-run) DRY_RUN=1 && shift ;;
            -v | --verbose) VERBOSE=1 && shift ;;
            --only)
                [[ $# -ge 2 ]] || die "--only needs a list of steps"
                ONLY_STEPS=$2
                shift 2
                ;;
            --list-steps)
                printf '%s\n' "${STEPS[@]}"
                exit 0
                ;;
            -h | --help)
                usage
                exit 0
                ;;
            *) die "unknown option: $1 (see --help)" ;;
        esac
    done
}

# select_steps: fill SELECTED_STEPS with STEPS filtered by --only, keeping
# the canonical order.
SELECTED_STEPS=()
select_steps() {
    local s wanted
    SELECTED_STEPS=()
    if [[ -z "$ONLY_STEPS" ]]; then
        SELECTED_STEPS=("${STEPS[@]}")
        return 0
    fi
    for wanted in ${ONLY_STEPS//,/ }; do
        [[ " ${STEPS[*]} " == *" $wanted "* ]] || die "unknown step: $wanted (see --list-steps)"
    done
    for s in "${STEPS[@]}"; do
        if [[ "$s" == preflight || ",$ONLY_STEPS," == *",$s,"* ]]; then
            SELECTED_STEPS+=("$s")
        fi
    done
}

main() {
    parse_args "$@"
    set_defaults
    if [[ -z "$CONFIG_FILE" ]]; then
        CONFIG_FILE="$SCRIPT_DIR/setup.conf"
        [[ -f "$CONFIG_FILE" ]] || die "no setup.conf found; copy setup.conf.example to setup.conf or pass --config FILE"
    fi
    load_config "$CONFIG_FILE" "${SETUP_KEYS[@]}"
    validate_config
    select_steps
    require_root

    # Never stop for prompts from apt, dpkg or needrestart.
    export DEBIAN_FRONTEND=noninteractive NEEDRESTART_MODE=a

    if ! is_dry_run; then
        exec > >(tee -a "$LOG_FILE") 2>&1
        printf '\n----- %s setup.sh %s -----\n' "$(date -u '+%Y-%m-%d %H:%M:%S UTC')" "$SETUP_VERSION"
    fi

    local s
    if is_dry_run; then
        printf 'Dry run: nothing will be changed. Steps: %s\n' "${SELECTED_STEPS[*]}"
    fi
    for s in "${SELECTED_STEPS[@]}"; do
        "step_$s"
    done
    print_summary
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
