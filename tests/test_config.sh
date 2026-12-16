#!/usr/bin/env bash
# Config parsing and validation: setup.conf is parsed (never sourced), only
# known keys are accepted and every value is validated.
set -uo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# run_setup_validation FILE: load and validate FILE the way setup.sh does,
# in a separate process. Prints errors, exits non-zero on failure.
run_setup_validation() {
    bash -c '
        source "$1/setup.sh"
        set_defaults
        load_config "$2" "${SETUP_KEYS[@]}"
        validate_config
        printf "valid DEPLOY_USER=%s PHP_VERSION=%s TIMEZONE=%s EXT=[%s]\n" \
            "$DEPLOY_USER" "$PHP_VERSION" "$TIMEZONE" "$PHP_EXTENSIONS"
    ' _ "$REPO_ROOT" "$1" 2>&1
}

# with_setting KEY=VALUE...: a copy of the fixture with lines replaced/added.
with_setting() {
    local file="$TMP/conf.$RANDOM" kv
    cp "$REPO_ROOT/tests/fixtures/setup.conf" "$file"
    for kv in "$@"; do
        grep -v "^${kv%%=*}=" "$file" >"$file.new"
        printf '%s\n' "$kv" >>"$file.new"
        mv "$file.new" "$file"
    done
    printf '%s' "$file"
}

# --- the shipped example and the fixture ------------------------------------

out=$(run_setup_validation "$REPO_ROOT/setup.conf.example")
assert_contains "$out" "valid DEPLOY_USER=deploy PHP_VERSION=8.4 TIMEZONE=Asia/Karachi" "setup.conf.example is valid as shipped"
out=$(run_setup_validation "$REPO_ROOT/tests/fixtures/setup.conf")
assert_contains "$out" "EXT=[cli fpm common mysql mbstring xml curl zip bcmath intl gd readline redis sqlite3 opcache]" \
    "quoted values with spaces are kept whole"

# every key in setup.sh has a default and is documented in the example
keys=$(bash -c 'source "$1/setup.sh"; printf "%s\n" "${SETUP_KEYS[@]}"' _ "$REPO_ROOT")
for key in $keys; do
    if grep -q "^$key=" "$REPO_ROOT/setup.conf.example"; then
        pass "setup.conf.example documents $key"
    else
        fail "setup.conf.example documents $key"
    fi
done
example_keys=$(grep -oE '^[A-Z][A-Z0-9_]*=' "$REPO_ROOT/setup.conf.example" | tr -d '=' | sort)
assert_eq "$(sort <<<"$keys")" "$example_keys" "setup.conf.example has no keys that setup.sh does not know"

# --- parser behaviour ---------------------------------------------------------

load() {
    bash -c 'source "$1/lib/common.sh"; load_config "$2" A B C; printf "A=[%s] B=[%s] C=[%s]\n" "${A-unset}" "${B-unset}" "${C-unset}"' \
        _ "$REPO_ROOT" "$1" 2>&1
}

printf '# comment\n\n  A="x y"\nB=bare # trailing comment\nC='"'"'single'"'"'\n' >"$TMP/ok.conf"
assert_eq "A=[x y] B=[bare] C=[single]" "$(load "$TMP/ok.conf")" "comments, blanks, double/single quotes and inline comments"

printf 'A="windows"\r\nB=line\r\n' >"$TMP/crlf.conf"
assert_eq "A=[windows] B=[line] C=[unset]" "$(load "$TMP/crlf.conf")" "CRLF line endings are tolerated"

printf 'A=1\nTYPO_KEY=2\n' >"$TMP/unknown.conf"
assert_contains "$(load "$TMP/unknown.conf")" "unknown.conf:2: unknown setting TYPO_KEY" "unknown keys are rejected with file and line"

printf 'A=1\nthis is not a setting\n' >"$TMP/garbage.conf"
assert_contains "$(load "$TMP/garbage.conf")" "garbage.conf:2: expected KEY=value" "malformed lines are rejected"

printf 'export A=1\n' >"$TMP/export.conf"
assert_contains "$(load "$TMP/export.conf")" "expected KEY=value" "shell syntax such as export is rejected"

printf 'A=two words\n' >"$TMP/space.conf"
assert_contains "$(load "$TMP/space.conf")" "invalid value for A" "unquoted values with spaces are rejected"

printf 'A="unterminated\n' >"$TMP/quote.conf"
assert_contains "$(load "$TMP/quote.conf")" "invalid value for A" "unterminated quotes are rejected"

# shellcheck disable=SC2016 # a literal $HOME is what this test feeds in
printf 'A="$HOME/.ssh/id.pub"\n' >"$TMP/var.conf"
assert_contains "$(load "$TMP/var.conf")" "invalid value for A" "variables are rejected, not silently kept literal"

marker="$TMP/command-ran"
# shellcheck disable=SC2016 # literal $(...) and backticks are what this test feeds in
printf 'A="$(touch %s)"\nB=`touch %s`\n' "$marker" "$marker" >"$TMP/inject.conf"
out=$(load "$TMP/inject.conf")
assert_contains "$out" "invalid value for A" "command substitution is rejected"
assert_fails "nothing in the config file is executed" test -e "$marker"

assert_contains "$(load "$TMP/missing.conf")" "config file not found" "a missing file is reported"

# --- validation -----------------------------------------------------------------

check_rejected() {
    local name=$1 expect=$2
    shift 2
    local out
    out=$(run_setup_validation "$(with_setting "$@")")
    if [[ "$out" == *"$expect"* && "$out" != *"valid DEPLOY_USER"* ]]; then
        pass "rejects $name"
    else
        fail "rejects $name" "$out"
    fi
}

check_rejected "root as deploy user" "DEPLOY_USER must be" 'DEPLOY_USER="root"'
check_rejected "uppercase deploy user" "DEPLOY_USER must be" 'DEPLOY_USER="Deploy"'
check_rejected "a private key pasted as public key" "DEPLOY_SSH_PUBKEY is not" 'DEPLOY_SSH_PUBKEY="-----BEGIN OPENSSH PRIVATE KEY-----"'
check_rejected "relative key file" "DEPLOY_SSH_PUBKEY_FILE must be" 'DEPLOY_SSH_PUBKEY_FILE="keys.pub"'
check_rejected "unknown sudo mode" "DEPLOY_SUDO must be" 'DEPLOY_SUDO="always"'
check_rejected "port 0" "SSH_PORT must be" 'SSH_PORT="0"'
check_rejected "true instead of yes" "DISABLE_PASSWORD_AUTH must be yes or no" 'DISABLE_PASSWORD_AUTH="true"'
check_rejected "bad timezone" "TIMEZONE must look like" 'TIMEZONE="../../etc/shadow"'
check_rejected "bad swap size" "SWAP_SIZE must be" 'SWAP_SIZE="2GB"'
check_rejected "swappiness over 100" "SWAPPINESS must be" 'SWAPPINESS="200"'
check_rejected "PHP 7.4" "PHP_VERSION must be" 'PHP_VERSION="7.4"'
check_rejected "PHP 8.4 without the PPA" "PHP_USE_PPA=no only works" 'PHP_USE_PPA="no"'
check_rejected "extension list without fpm" "PHP_EXTENSIONS must include fpm" 'PHP_EXTENSIONS="cli mysql"'
check_rejected "shell characters in extensions" "PHP_EXTENSIONS must be" 'PHP_EXTENSIONS="cli;reboot fpm"'
check_rejected "postgres as DB engine" "DB_ENGINE must be" 'DB_ENGINE="postgres"'
check_rejected "unknown node method" "NODE_METHOD must be" 'NODE_METHOD="snap"'
check_rejected "bad e-mail" "CERTBOT_EMAIL is not" 'CERTBOT_EMAIL="admin"'
check_rejected "relative web root" "WEB_ROOT must be" 'WEB_ROOT="www"'
check_rejected "bad reboot time" "AUTO_REBOOT_TIME must be" 'AUTO_REBOOT_TIME="4am"'

out=$(run_setup_validation "$(with_setting 'DEPLOY_USER="Bad"' 'DB_ENGINE="oracle"' 'SWAP_SIZE="x"')")
assert_contains "$out" "DEPLOY_USER must be" "all errors are reported at once (1/3)"
assert_contains "$out" "DB_ENGINE must be" "all errors are reported at once (2/3)"
assert_contains "$out" "SWAP_SIZE must be" "all errors are reported at once (3/3)"

out=$(run_setup_validation "$(with_setting 'PHP_USE_PPA="no"' 'PHP_VERSION="8.3"' 'DB_ENGINE="mariadb"' 'NODE_METHOD="nvm"' 'SWAP_SIZE="0"')")
assert_contains "$out" "valid DEPLOY_USER=deploy PHP_VERSION=8.3" "distribution PHP 8.3, MariaDB, nvm and no swap is a valid combination"

# --- the site tools read server.conf with the same parser --------------------

printf 'DEPLOY_USER="deploy"\nPHP_VERSION="8.4"\nROOT_PASSWORD="x"\n' >"$TMP/server.conf"
out=$(bash "$REPO_ROOT/new-site.sh" example.com --config "$TMP/server.conf" --dry-run 2>&1)
assert_contains "$out" "unknown setting ROOT_PASSWORD" "new-site.sh rejects unknown keys in server.conf"

finish
