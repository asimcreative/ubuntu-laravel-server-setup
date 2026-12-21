#!/usr/bin/env bash
# Dry-run snapshot tests: the plan printed by --dry-run must match the
# committed snapshot exactly. Review the diff, then accept intended changes with
#   UPDATE_SNAPSHOTS=1 bash tests/test_dry_run.sh
set -uo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

SNAPSHOTS="$REPO_ROOT/tests/snapshots"
FIXTURES="$REPO_ROOT/tests/fixtures"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# snapshot NAME ACTUAL_OUTPUT
snapshot() {
    local name=$1 actual=$2 file="$SNAPSHOTS/$1.txt"
    if [[ "${UPDATE_SNAPSHOTS:-0}" == 1 ]]; then
        mkdir -p "$SNAPSHOTS"
        printf '%s\n' "$actual" >"$file"
        pass "snapshot $name (updated)"
        return 0
    fi
    if [[ ! -f "$file" ]]; then
        fail "snapshot $name" "missing $file (run with UPDATE_SNAPSHOTS=1)"
        return 0
    fi
    if [[ "$(cat "$file")" == "$actual" ]]; then
        pass "snapshot $name"
    else
        fail "snapshot $name" "$(diff -u "$file" <(printf '%s\n' "$actual") | head -n 40)"
    fi
}

# --- setup.sh -----------------------------------------------------------------

setup_out=$(ULSS_OS_RELEASE="$FIXTURES/os-release-noble" bash "$REPO_ROOT/setup.sh" \
    --config "$FIXTURES/setup.conf" --dry-run 2>&1)
status=$?
assert_eq 0 "$status" "setup.sh --dry-run exits 0 without root"
snapshot setup-dry-run "$setup_out"
assert_not_contains "$setup_out" "error:" "setup.sh --dry-run reports no errors"

# The order matters for safety: users and keys before the firewall, and SSH
# hardening last, after everything else succeeded.
order=$(grep -E '^==> ' <<<"$setup_out" | sed 's/^==> //' | tr '\n' '|')
assert_contains "$order" "Deploy user (deploy)|Firewall (UFW)|" "deploy user is created before the firewall is enabled"
assert_contains "$order" "SSH hardening|Done|" "SSH hardening is the last step"
assert_contains "$setup_out" "ufw allow 22/tcp comment SSH"$'\n'"    [dry-run] ufw allow 80/tcp" "SSH is allowed before anything else"
ufw_enable_line=$(grep -n 'ufw --force enable' <<<"$setup_out" | cut -d: -f1)
ufw_ssh_line=$(grep -n 'ufw allow 22/tcp' <<<"$setup_out" | cut -d: -f1)
assert_ok "ufw is enabled only after SSH is allowed" test "$ufw_ssh_line" -lt "$ufw_enable_line"
assert_contains "$setup_out" "only if every check passes:" "dry-run explains that SSH hardening is guarded"

debian_out=$(ULSS_OS_RELEASE="$FIXTURES/os-release-debian" bash "$REPO_ROOT/setup.sh" \
    --config "$FIXTURES/setup.conf" --dry-run --only timezone 2>&1)
assert_contains "$debian_out" "not Ubuntu 24.04; showing the plan anyway" "dry-run on another OS warns but still shows the plan"
snapshot setup-dry-run-only-timezone "$debian_out"

verbose_out=$(ULSS_OS_RELEASE="$FIXTURES/os-release-noble" bash "$REPO_ROOT/setup.sh" \
    --config "$FIXTURES/setup.conf" --dry-run --verbose --only ssh_hardening 2>&1)
assert_contains "$verbose_out" "| PasswordAuthentication no" "--verbose shows the sshd settings that would be written"
assert_contains "$verbose_out" "| PermitRootLogin no" "--verbose shows PermitRootLogin"

sed 's/^PHP_UPLOAD_MAX=.*/PHP_UPLOAD_MAX="256M"/' "$FIXTURES/setup.conf" >"$TMP/uploads.conf"
upload_out=$(ULSS_OS_RELEASE="$FIXTURES/os-release-noble" bash "$REPO_ROOT/setup.sh" \
    --config "$TMP/uploads.conf" --dry-run --verbose --only nginx,php 2>&1)
assert_contains "$upload_out" "| upload_max_filesize = 256M" "PHP_UPLOAD_MAX sets the PHP upload limit"
assert_contains "$upload_out" "| client_max_body_size 256m;" "PHP_UPLOAD_MAX sets the Nginx request limit"

bad_step=$(bash "$REPO_ROOT/setup.sh" --config "$FIXTURES/setup.conf" --dry-run --only nonsense 2>&1)
assert_contains "$bad_step" "unknown step: nonsense" "--only rejects unknown steps"

steps=$(bash "$REPO_ROOT/setup.sh" --list-steps)
assert_eq "ssh_hardening" "$(tail -n1 <<<"$steps")" "--list-steps ends with ssh_hardening"

real_run=$(bash "$REPO_ROOT/setup.sh" --config "$FIXTURES/setup.conf" 2>&1)
if [[ "$(id -u)" != 0 ]]; then
    assert_contains "$real_run" "run this as root" "a real run without root is refused"
fi

# --- new-site.sh ----------------------------------------------------------------

site_out=$(bash "$REPO_ROOT/new-site.sh" shop.example.com --alias www.shop.example.com --db --queue --workers 2 \
    --scheduler --pool --ssl --repo git@github.com:acme/shop.git --config "$FIXTURES/server.conf" --dry-run 2>&1)
assert_eq 0 "$?" "new-site.sh --dry-run exits 0"
snapshot new-site-dry-run "$site_out"
assert_contains "$site_out" "/etc/cron.d/laravel-scheduler-shop_example_com " "cron file name has no dots (cron would ignore it)"
assert_not_contains "$site_out" "IDENTIFIED BY '"$'\n' "database password is never printed"
assert_contains "$site_out" "IDENTIFIED BY '<random>'" "dry-run shows a placeholder instead of a password"

site_bad=$(bash "$REPO_ROOT/new-site.sh" 'evil.com;reboot' --config "$FIXTURES/server.conf" --dry-run 2>&1)
assert_contains "$site_bad" "not a valid lowercase domain name" "new-site.sh rejects an unsafe domain"
site_ssl=$(bash "$REPO_ROOT/new-site.sh" a.example.com --ssl --config "$TMP/none.conf" --dry-run 2>&1)
assert_contains "$site_ssl" "--ssl needs --email" "new-site.sh --ssl requires an e-mail address"

# --- deploy.sh ------------------------------------------------------------------

site="$TMP/site"
mkdir -p "$site/shared/storage" "$site/releases"/{20261101000000,20261105000000,20261110000000,20261120000000,20261201000000,20261210000000}
touch "$site/shared/.env"
cat >"$site/deploy.conf" <<'CONF'
REPO="git@github.com:acme/shop.git"
BRANCH="main"
PHP_VERSION="8.4"
KEEP_RELEASES="3"
RUN_MIGRATIONS="no"
BUILD_ASSETS="auto"
KEEP_NODE_MODULES="no"
HEALTH_URL="https://shop.example.com/up"
CONF

normalize() { sed -e "s|$site|<site>|g" -e 's/[0-9]\{14\}/<release>/g'; }

deploy_out=$(LARAVEL_SERVER_CONF="$TMP/none.conf" bash "$REPO_ROOT/deploy.sh" --path "$site" --migrate --dry-run 2>&1)
assert_eq 0 "$?" "deploy.sh --dry-run exits 0"
snapshot deploy-dry-run "$(normalize <<<"$deploy_out")"
switch_line=$(grep -n 'mv -Tf' <<<"$deploy_out" | cut -d: -f1)
for cmd in "git clone" "composer install" "artisan migrate --force" "artisan optimize"; do
    line=$(grep -n -- "$cmd" <<<"$deploy_out" | head -n1 | cut -d: -f1)
    assert_ok "'$cmd' runs before the switch" test "${line:-999}" -lt "$switch_line"
done
pruned=$(grep -c 'rm -rf -- .*/releases/' <<<"$deploy_out")
assert_eq 3 "$pruned" "three oldest releases would be pruned with KEEP_RELEASES=3"
assert_ok "nothing was created by the dry run" test "$(find "$site/releases" -mindepth 1 -maxdepth 1 | wc -l)" -eq 6

no_repo="$TMP/site2"
mkdir -p "$no_repo"
printf 'REPO=""\n' >"$no_repo/deploy.conf"
out=$(LARAVEL_SERVER_CONF="$TMP/none.conf" bash "$REPO_ROOT/deploy.sh" --path "$no_repo" --dry-run 2>&1)
assert_contains "$out" "REPO is empty" "deploy.sh refuses to run without a repository"

out=$(LARAVEL_SERVER_CONF="$TMP/none.conf" bash "$REPO_ROOT/deploy.sh" --path "$site" --branch '--upload-pack=x' --dry-run 2>&1)
assert_contains "$out" "invalid branch name" "deploy.sh rejects option-like branch names"

out=$(LARAVEL_SERVER_CONF="$TMP/none.conf" bash "$REPO_ROOT/deploy.sh" --path "$site" --list 2>&1)
assert_eq "6" "$(wc -l <<<"$out" | tr -d ' ')" "deploy.sh --list shows every release"

finish
