#!/usr/bin/env bash
# Disabling root login / password authentication must be impossible unless
# every lockout check passes. The real step_ssh_hardening runs here with the
# system commands it uses replaced by stubs.
# The stubbed checks run in a single-quoted `bash -c` script that expands its own variables.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# scenario NAME USER KEYS SUDO LOGIN [EFFECTIVE]: run the hardening step with
# each check stubbed to pass (0) or fail (1). EFFECTIVE is what `sshd -T`
# reports after the change ("ok" or "overridden"). Prints the status, the
# files written and the commands run.
scenario() {
    local name=$1
    bash -c '
        source "$1/setup.sh"
        set +e
        set_defaults
        DEPLOY_USER=deploy
        CONFIG_FILE=/root/setup.conf
        SSHD_DROPIN="$2/sshd-dropin.conf"
        rm -f "$SSHD_DROPIN"
        log="$2/commands.log"
        : >"$log"
        # Positional parameters are not visible inside functions: copy them.
        R_USER=$3 R_KEYS=$4 R_SUDO=$5 R_LOGIN=$6 R_EFFECTIVE=$7

        check_deploy_user_exists() { [[ $R_USER == 0 ]] || GUARD_REASON="user missing"; return "$R_USER"; }
        check_authorized_keys()   { [[ $R_KEYS == 0 ]] || GUARD_REASON="keys invalid"; return "$R_KEYS"; }
        check_deploy_sudo()       { [[ $R_SUDO == 0 ]] || GUARD_REASON="sudo not ready"; return "$R_SUDO"; }
        check_key_login_seen()    { [[ $R_LOGIN == 0 ]] || GUARD_REASON="no key login"; return "$R_LOGIN"; }

        write_file() { echo "WRITE $1" >>"$log"; cat >"$1"; FILE_CHANGED=1; }
        sshd() {
            echo "sshd $*" >>"$log"
            if [[ "$1" == "-T" ]]; then
                if [[ "$R_EFFECTIVE" == overridden ]]; then
                    printf "%s\n" "permitrootlogin yes" "passwordauthentication yes" "kbdinteractiveauthentication no"
                else
                    printf "%s\n" "permitrootlogin no" "passwordauthentication no" "kbdinteractiveauthentication no"
                fi
            fi
            return 0
        }
        systemctl() { echo "systemctl $*" >>"$log"; return 0; }

        (
            step_ssh_hardening >/dev/null 2>"$2/stderr"
            echo "status=$SSH_HARDENING_STATUS"
        )
        echo "exit=$?"
        echo "dropin=$([[ -f $SSHD_DROPIN ]] && echo present || echo absent)"
        cat "$log"
    ' _ "$REPO_ROOT" "$TMP" "$2" "$3" "$4" "$5" "${6:-ok}"
}

for case in "user:1 0 0 0:user missing" "keys:0 1 0 0:keys invalid" "sudo:0 0 1 0:sudo not ready" "login:0 0 0 1:no key login"; do
    label=${case%%:*}
    rest=${case#*:}
    checks=${rest%%:*}
    # shellcheck disable=SC2086
    out=$(scenario "$label" $checks)
    assert_contains "$out" "status=postponed" "failing $label check postpones hardening"
    assert_not_contains "$out" "WRITE" "failing $label check writes no sshd config"
    assert_not_contains "$out" "systemctl reload ssh" "failing $label check does not reload ssh"
    assert_contains "$out" "dropin=absent" "failing $label check leaves sshd_config.d untouched"
done

out=$(scenario all-pass 0 0 0 0)
assert_contains "$out" "status=applied" "all checks pass: hardening is applied"
assert_contains "$out" "WRITE $TMP/sshd-dropin.conf" "all checks pass: the drop-in is written"
assert_contains "$out" "sshd -t" "the new config is tested with sshd -t"
assert_contains "$out" "sshd -T" "the effective config is verified with sshd -T"
dropin=$(cat "$TMP/sshd-dropin.conf" 2>/dev/null)
assert_contains "$dropin" "PasswordAuthentication no" "drop-in disables password authentication"
assert_contains "$dropin" "KbdInteractiveAuthentication no" "drop-in disables keyboard-interactive authentication"
assert_contains "$dropin" "PermitRootLogin no" "drop-in disables root login"
assert_contains "$dropin" "PubkeyAuthentication yes" "drop-in keeps key authentication on"

out=$(scenario overridden 0 0 0 0 overridden)
assert_contains "$out" "exit=1" "an overriding sshd setting aborts the step"
assert_contains "$(cat "$TMP/stderr")" "effective sshd settings do not match" "the override is explained"

# --- the real checks ----------------------------------------------------------

check() {
    # check FUNCTION [ENV...]: run one real check function with stubs.
    local fn=$1
    shift
    env "$@" bash -c '
        source "$1/setup.sh"
        set +e
        set_defaults
        DEPLOY_USER=${T_USER:-deploy}
        DEPLOY_SUDO=${T_SUDO:-password}
        SKIP_SSH_LOGIN_CHECK=${T_SKIP:-no}
        user_home() { printf "%s" "$T_HOME"; }
        # The journal stub returns T_JOURNAL only if the caller asked for the
        # process that logged it (T_COMM, sshd by default) with _COMM=.
        journalctl() {
            local arg
            for arg in "$@"; do
                [[ "$arg" == "_COMM=${T_COMM:-sshd}" ]] && printf "%s\n" "${T_JOURNAL:-}"
            done
            return 0
        }
        id() { if [[ "$1" == "-nG" ]]; then printf "%s\n" "${T_GROUPS:-deploy}"; else command id "$@"; fi; }
        passwd() { printf "%s %s 2026-12-16 0 99999 7 -1\n" "$2" "${T_PASSWD:-L}"; }
        if '"$fn"'; then echo PASS; else echo "FAIL: $GUARD_REASON"; fi
    ' _ "$REPO_ROOT"
}

out=$(check check_key_login_seen T_JOURNAL="Accepted publickey for deploy from 203.0.113.7 port 50122 ssh2: ED25519 SHA256:abc")
assert_eq "PASS" "$out" "key login check passes when sshd logged a key login for the user"
out=$(check check_key_login_seen T_COMM=sshd-session T_JOURNAL="Accepted publickey for deploy from 203.0.113.7 port 50122 ssh2: ED25519 SHA256:abc")
assert_eq "PASS" "$out" "key login check finds the login that OpenSSH 9.8+ logs as sshd-session"
out=$(check check_key_login_seen T_JOURNAL="Accepted password for deploy from 203.0.113.7 port 50122 ssh2")
assert_contains "$out" "FAIL: no successful key login" "a password login does not count as proof"
out=$(check check_key_login_seen T_JOURNAL="Accepted publickey for deployer from 203.0.113.7 port 1 ssh2")
assert_contains "$out" "FAIL" "a key login for another user does not count"
out=$(check check_key_login_seen T_SKIP=yes)
assert_eq "PASS" "$(tail -n1 <<<"$out")" "SKIP_SSH_LOGIN_CHECK=yes skips only the log check"

out=$(check check_deploy_sudo T_GROUPS="deploy sudo www-data" T_PASSWD=P)
assert_eq "PASS" "$out" "sudo check passes with sudo group and a password"
out=$(check check_deploy_sudo T_GROUPS="deploy sudo" T_PASSWD=L)
assert_contains "$out" "has no password" "sudo check fails when the user has no password"
out=$(check check_deploy_sudo T_GROUPS="deploy www-data" T_PASSWD=P)
assert_contains "$out" "not in the sudo group" "sudo check fails outside the sudo group"

home="$TMP/home"
mkdir -p "$home/.ssh"
chmod 755 "$home"
chmod 700 "$home/.ssh"
out=$(check check_authorized_keys T_HOME="$home")
assert_contains "$out" "missing or empty" "key check fails without authorized_keys"

owner=$(stat -c %U "$home/.ssh")
printf 'not a key\n' >"$home/.ssh/authorized_keys"
chmod 600 "$home/.ssh/authorized_keys"
out=$(check check_authorized_keys T_HOME="$home" T_USER="$owner")
assert_contains "$out" "no valid public key" "key check fails when authorized_keys has no valid key"

if command -v ssh-keygen >/dev/null 2>&1; then
    ssh-keygen -q -t ed25519 -N '' -C test -f "$TMP/id_test" >/dev/null
    cat "$TMP/id_test.pub" >"$home/.ssh/authorized_keys"
    out=$(check check_authorized_keys T_HOME="$home" T_USER="$owner")
    assert_eq "PASS" "$out" "key check passes with a real key and safe permissions"
    out=$(check check_authorized_keys T_HOME="$home" T_USER="someone-else")
    assert_contains "$out" "not owned by someone-else" "key check fails when the file belongs to another user"
    chmod 666 "$home/.ssh/authorized_keys"
    if [[ "$(stat -c %a "$home/.ssh/authorized_keys")" == 666 ]]; then
        out=$(check check_authorized_keys T_HOME="$home" T_USER="$owner")
        assert_contains "$out" "group- or world-writable" "key check fails on a world-writable authorized_keys"
    else
        printf 'skip world-writable check (filesystem ignores chmod)\n'
    fi
else
    printf 'skip real key checks (ssh-keygen not installed)\n'
fi

# --- static guarantees ----------------------------------------------------------

# The only place that writes "PasswordAuthentication no" is the guarded step.
hits=$(grep -rln 'PasswordAuthentication no' "$REPO_ROOT"/setup.sh "$REPO_ROOT"/lib "$REPO_ROOT"/new-site.sh "$REPO_ROOT"/deploy.sh "$REPO_ROOT"/templates)
assert_eq "$REPO_ROOT/lib/steps/90-ssh.sh" "$hits" "sshd settings are only written by lib/steps/90-ssh.sh"
assert_contains "$(grep '^SSHD_DROPIN=' "$REPO_ROOT/lib/steps/90-ssh.sh")" '"/etc/ssh/sshd_config.d/00-' \
    "the drop-in is a 00- file in sshd_config.d (read before cloud-init's)"

body=$(sed -n '/^step_ssh_hardening()/,/^}/p' "$REPO_ROOT/lib/steps/90-ssh.sh")
guard_line=$(grep -n 'ssh_lockout_guard' <<<"$body" | head -n1 | cut -d: -f1)
real_write=$(grep -n 'write_file' <<<"$body" | tail -n1 | cut -d: -f1)
assert_ok "outside dry-run, the guard runs before the drop-in is written" test "$guard_line" -lt "$real_write"
assert_contains "$(sed -n '/^ssh_lockout_guard()/,/^}/p' "$REPO_ROOT/lib/steps/90-ssh.sh")" \
    "check_deploy_user_exists &&" "the guard requires every check (joined with &&)"

finish
