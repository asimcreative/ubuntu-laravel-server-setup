#!/usr/bin/env bash
# secure_database must be safe to run again: the `test` database is dropped
# only while it is empty. The mysql client is replaced by a stub that logs
# the SQL it receives and answers the state query.
set -uo pipefail
# shellcheck source=tests/lib.sh
source "$(dirname "$0")/lib.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# scenario STATE: run secure_database against a server where the state query
# returns STATE ("<test exists> <objects in test>"). Prints the SQL received.
scenario() {
    bash -c '
        source "$1/lib/common.sh"
        source "$1/lib/steps/50-data.sh"
        DRY_RUN=0
        log="$2/sql.log"
        : >"$log"
        R_STATE=$3
        hostname() { echo testhost; }
        mysql() {
            local sql
            sql=$(cat)
            printf "%s\n" "$sql" >>"$log"
            if [[ "$sql" == *information_schema.schemata* ]]; then
                printf "%s\n" "$R_STATE"
            fi
            return 0
        }
        secure_database >/dev/null 2>"$2/stderr"
        echo "exit=$?"
        cat "$log"
        cat "$2/stderr"
    ' _ "$REPO_ROOT" "$TMP" "$1"
}

out=$(scenario "1 0")
assert_contains "$out" "exit=0" "secure_database succeeds with an empty test database"
assert_contains "$out" "DROP DATABASE test;" "an empty test database is dropped"

out=$(scenario "1 3")
assert_contains "$out" "exit=0" "secure_database succeeds with a non-empty test database"
assert_not_contains "$out" "DROP DATABASE" "a test database with tables is kept on a re-run"
assert_contains "$out" "kept the database 'test'" "keeping the test database is reported"

out=$(scenario "0 0")
assert_not_contains "$out" "DROP DATABASE" "nothing is dropped when there is no test database"

assert_not_contains "$out" "DROP DATABASE IF EXISTS test" "test is never dropped unconditionally"
assert_contains "$out" "DELETE FROM mysql.db WHERE User='' AND" "only anonymous grants on test databases are removed"
assert_contains "$out" "DROP USER IF EXISTS ''@'testhost';" "anonymous users are still removed"

finish
