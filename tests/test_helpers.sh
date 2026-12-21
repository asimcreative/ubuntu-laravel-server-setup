#!/usr/bin/env bash
# Unit tests for helper functions in lib/common.sh, the setup steps and deploy.sh.
# Single-quoted scripts passed to `bash -c` expand $1 in the child shell, on purpose.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"
# shellcheck source=lib/common.sh
source "$REPO_ROOT/lib/common.sh"
# shellcheck source=lib/steps/40-web.sh
source "$REPO_ROOT/lib/steps/40-web.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# --- validators -------------------------------------------------------------

for v in deploy web_1 a-b _x; do assert_ok "valid_username $v" valid_username "$v"; done
for v in root Deploy 1abc "a b" "" "$(printf 'a%.0s' {1..33})"; do
    assert_fails "valid_username rejects '$v'" valid_username "$v"
done

for v in Asia/Karachi UTC America/Argentina/Buenos_Aires Etc/GMT+5; do assert_ok "valid_timezone $v" valid_timezone "$v"; done
for v in "../etc/passwd" "Asia/Karachi;rm" "" "Asia//X"; do assert_fails "valid_timezone rejects '$v'" valid_timezone "$v"; done

for v in 0 512M 2G 16G; do assert_ok "valid_swap_size $v" valid_swap_size "$v"; done
for v in 2 2GB -1G 0G G abc; do assert_fails "valid_swap_size rejects '$v'" valid_swap_size "$v"; done

for v in 8.2 8.3 8.4 8.5; do assert_ok "valid_php_version $v" valid_php_version "$v"; done
for v in 7.4 8.1 8 8.10 9.0 "8.4;x"; do assert_fails "valid_php_version rejects '$v'" valid_php_version "$v"; done

for v in 22 2222 65535 1; do assert_ok "valid_port $v" valid_port "$v"; done
for v in 0 65536 -1 22a ""; do assert_fails "valid_port rejects '$v'" valid_port "$v"; done

for v in example.com shop.example.co.uk a-b.example.pk xn--80ak6aa92e.com; do assert_ok "valid_domain $v" valid_domain "$v"; done
for v in Example.com example "-a.com" "a..com" "a.com/x" "a.com;rm" "*.example.com" "localhost"; do
    assert_fails "valid_domain rejects '$v'" valid_domain "$v"
done

assert_ok "valid_email" valid_email "admin@example.com"
assert_fails "valid_email rejects missing domain" valid_email "admin@"
assert_fails "valid_email rejects spaces" valid_email "a b@example.com"

KEY_ED="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFixtureKeyMaterialForTestsOnly0000000000 you@laptop"
assert_ok "valid_ssh_pubkey ed25519 with comment" valid_ssh_pubkey "$KEY_ED"
assert_ok "valid_ssh_pubkey without comment" valid_ssh_pubkey "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQCexampleexampleexample=="
assert_fails "valid_ssh_pubkey rejects options prefix" valid_ssh_pubkey "command=\"echo hi\" $KEY_ED"
assert_fails "valid_ssh_pubkey rejects private key header" valid_ssh_pubkey "-----BEGIN OPENSSH PRIVATE KEY-----"
assert_fails "valid_ssh_pubkey rejects unknown type" valid_ssh_pubkey "ssh-dss AAAAB3NzaC1kc3MAAACBAexampleexampleexampleexample"
assert_fails "valid_ssh_pubkey rejects short material" valid_ssh_pubkey "ssh-ed25519 AAAA"

assert_ok "valid_word_list" valid_word_list "cli fpm mysql"
assert_fails "valid_word_list rejects shell chars" valid_word_list "cli;rm"
assert_fails "valid_word_list rejects empty" valid_word_list ""
assert_ok "valid_abs_path" valid_abs_path "/var/www"
assert_fails "valid_abs_path rejects relative" valid_abs_path "var/www"
assert_fails "valid_abs_path rejects .." valid_abs_path "/var/../etc"
assert_ok "valid_hhmm 04:00" valid_hhmm "04:00"
assert_fails "valid_hhmm 24:00" valid_hhmm "24:00"

# --- small helpers ------------------------------------------------------------

assert_eq "2048" "$(swap_size_mb 2G)" "swap_size_mb 2G"
assert_eq "512" "$(swap_size_mb 512M)" "swap_size_mb 512M"
assert_eq "shop_example_com" "$(site_slug shop.example.com)" "site_slug replaces dots"
assert_eq "my_site_pk" "$(site_slug my-site.pk)" "site_slug replaces dashes"
slug=$(site_slug "a-very-long-subdomain-name.example-company.com.pk")
assert_eq "32" "${#slug}" "site_slug caps at 32 characters"
assert_eq "a_very_long_subdomain_nam_" "${slug:0:26}" "site_slug keeps the start of a long domain"
slug_com=$(site_slug "staging.mycompany-international.com")
slug_net=$(site_slug "staging.mycompany-international.net")
if [[ "$slug_com" != "$slug_net" ]]; then
    pass "site_slug keeps long domains with a shared prefix apart"
else
    fail "site_slug keeps long domains with a shared prefix apart" "both became $slug_com"
fi
if [[ "$slug_com" =~ ^[a-z0-9_]{1,32}$ ]]; then
    pass "site_slug of a long domain is a safe MySQL user name"
else
    fail "site_slug of a long domain is a safe MySQL user name" "got $slug_com"
fi
assert_eq "$slug_com" "$(site_slug "staging.mycompany-international.com")" "site_slug is stable for the same domain"
assert_eq "abcdefghijklmnopqrstuvwxyz_com" "$(site_slug abcdefghijklmnopqrstuvwxyz.com)" "site_slug leaves names up to 32 characters unchanged"
assert_ok "random_secret is 48 hex chars" bash -c '[[ "$1" =~ ^[0-9a-f]{48}$ ]]' _ "$(random_secret 24)"
assert_fails "random_secret differs per call" test "$(random_secret 16)" == "$(random_secret 16)"

assert_eq "echo 'it'\''s' 'a b' plain --flag=x" "$(quote_cmd echo "it's" "a b" plain --flag=x)" "quote_cmd quotes only when needed"

# --- run / probe / write_file -------------------------------------------------

DRY_RUN=1
out=$(run touch "$TMP/should-not-exist")
assert_eq "    [dry-run] touch $TMP/should-not-exist" "$out" "run prints in dry-run"
assert_fails "run does not execute in dry-run" test -e "$TMP/should-not-exist"
assert_fails "probe is false in dry-run" probe true
out=$(printf 'secret=1\n' | write_file "$TMP/f.conf" 0600 root:root)
assert_contains "$out" "[dry-run] write $TMP/f.conf (0600 root:root)" "write_file prints in dry-run"
assert_not_contains "$out" "secret=1" "write_file hides content unless --verbose"
assert_fails "write_file does not write in dry-run" test -e "$TMP/f.conf"

DRY_RUN=0
assert_ok "probe runs the check outside dry-run" probe true
owner="$(id -u):$(id -g)"
printf 'a=1\n' | write_file "$TMP/sub/f.conf" 0644 "$owner"
assert_eq "a=1" "$(cat "$TMP/sub/f.conf")" "write_file creates file and parent directory"
write_file "$TMP/sub/f.conf" 0644 "$owner" <<<"a=1"
assert_eq "0" "$FILE_CHANGED" "write_file reports unchanged content"
write_file "$TMP/sub/f.conf" 0644 "$owner" <<<"a=2"
assert_eq "1" "$FILE_CHANGED" "write_file reports changed content"
assert_eq "" "$(find "$TMP/sub" -name '*.tmp.*')" "write_file leaves no temporary files"

printf 'one\n' >"$TMP/lines"
ensure_line "$TMP/lines" "two"
ensure_line "$TMP/lines" "two"
ensure_line "$TMP/lines" "one"
assert_eq $'one\ntwo' "$(cat "$TMP/lines")" "ensure_line appends once"

# --- render_template ----------------------------------------------------------

printf 'server_name {{NAMES}};\nroot {{DIR}}/current/public; # {{NAMES}}\n' >"$TMP/t.tpl"
out=$(render_template "$TMP/t.tpl" "NAMES=a.com www.a.com" "DIR=/var/www/a&b")
assert_eq $'server_name a.com www.a.com;\nroot /var/www/a&b/current/public; # a.com www.a.com' "$out" "render_template replaces every placeholder literally (even &)"
out=$( (render_template "$TMP/t.tpl" "NAMES=x") 2>&1)
assert_contains "$out" "no value for {{DIR}}" "render_template fails on a missing value"
for tpl in "$REPO_ROOT"/templates/*.tpl; do
    placeholders=$(grep -o '{{[A-Z_]*}}' "$tpl" | sort -u | tr '\n' ' ')
    assert_ok "template $(basename "$tpl") uses known placeholders only" \
        bash -c '[[ -z "$(tr " " "\n" <<<"$1" | grep -vxE "\{\{(DOMAIN|SERVER_NAMES|SITE_DIR|PHP_SOCKET|POOL|POOL_USER|SOCKET|PROGRAM|PHP_BIN|DEPLOY_USER|WORKERS|REPO|BRANCH|PHP_VERSION)\}\}|")" ]]' _ "$placeholders"
done

# --- Composer installer verification -----------------------------------------

printf 'composer installer\n' >"$TMP/installer.php"
good=$(sha384sum "$TMP/installer.php" | awk '{print $1}')
assert_ok "verify_sha384 accepts the matching digest" verify_sha384 "$TMP/installer.php" "$good"
assert_fails "verify_sha384 rejects a different digest" verify_sha384 "$TMP/installer.php" "${good%?}0"
assert_fails "verify_sha384 rejects an empty signature (failed download)" verify_sha384 "$TMP/installer.php" ""
assert_fails "verify_sha384 rejects an HTML error page as signature" verify_sha384 "$TMP/installer.php" "<html>"

# --- deploy.sh release helpers -----------------------------------------------

(
    # shellcheck source=deploy.sh
    source "$REPO_ROOT/deploy.sh"
    set +e
    site="$TMP/site"
    mkdir -p "$site/releases"/{20261201090000,20261205090000,20261210090000,20261212090000,20261215090000,not-a-release}
    touch "$site/releases/20261216090000" # a file, not a directory

    assert_eq $'20261201090000\n20261205090000\n20261210090000\n20261212090000\n20261215090000' \
        "$(list_releases "$site")" "list_releases: directories with timestamp names, oldest first"
    assert_eq $'20261201090000\n20261205090000' "$(releases_to_prune "$site" 3 20261215090000)" \
        "releases_to_prune keeps the newest N"
    assert_eq "20261205090000" "$(releases_to_prune "$site" 3 20261201090000)" \
        "releases_to_prune never removes the current release (after a rollback)"
    assert_eq "" "$(releases_to_prune "$site" 10 20261215090000)" "releases_to_prune with fewer releases than KEEP"
    assert_eq "20261212090000" "$(previous_release "$site" 20261215090000)" "previous_release of the newest"
    assert_eq "20261201090000" "$(previous_release "$site" 20261205090000)" "previous_release in the middle"
    assert_fails "previous_release of the oldest fails" previous_release "$site" 20261201090000
    assert_fails "previous_release of an unknown release fails" previous_release "$site" 20990101000000
    assert_eq "" "$(list_releases "$TMP/empty")" "list_releases on a missing directory is empty"

    # 20261212090000 failed its health check and 20261210090000 was rolled back by hand.
    SITE_DIR=$site
    mark_rolled_back 20261212090000
    mark_rolled_back 20261210090000
    assert_eq "20261205090000" "$(previous_release "$site" 20261215090000)" "previous_release skips releases that were rolled back"
    assert_eq "20261201090000" "$(releases_to_prune "$site" 3 20261215090000)" \
        "releases_to_prune keeps the release a rollback would use"
    assert_eq $'20261201090000\n20261205090000\n20261210090000\n20261212090000' "$(releases_to_prune "$site" 1 20261215090000)" \
        "releases_to_prune with KEEP 1 keeps only the current release"
    assert_contains "$(do_list)" "20261212090000  (rolled back)" "--list marks releases that were rolled back"
    DRY_RUN=1 mark_rolled_back 20261205090000 >/dev/null
    assert_eq "20261205090000" "$(previous_release "$site" 20261215090000)" "a dry run does not mark a release"
    rm -f "$site"/releases/*/.rolled-back

    assert_ok "new_release_name is a 14-digit UTC timestamp" bash -c '[[ "$1" =~ ^[0-9]{14}$ ]]' _ "$(new_release_name)"

    if ln -s "releases/20261212090000" "$site/current" 2>/dev/null && [[ -L "$site/current" ]]; then
        assert_eq "20261212090000" "$(current_release "$site")" "current_release reads the symlink"

        # shellcheck disable=SC2317,SC2329 # called by do_rollback
        reload_php_fpm() { :; }
        # shellcheck disable=SC2317,SC2329
        restart_queue() { :; }
        ln -sfn "releases/20261212090000" "$site/current"
        (do_rollback) >/dev/null 2>&1
        assert_eq "20261210090000" "$(current_release "$site")" "do_rollback switches to the previous release"
        ln -sfn "releases/20261215090000" "$site/current"
        (do_rollback) >/dev/null 2>&1
        assert_eq "20261210090000" "$(current_release "$site")" "do_rollback does not return to a release rolled back earlier"
    else
        printf 'skip current_release (no symlink support here)\n'
    fi
    # Hand the counters back to the parent shell.
    printf '%s %s\n' "$TESTS_RUN" "$TESTS_FAILED" >"$TMP/counts"
)
read -r TESTS_RUN TESTS_FAILED <"$TMP/counts" || TESTS_FAILED=$((TESTS_FAILED + 1))

finish
