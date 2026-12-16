#!/usr/bin/env bash
# Run every check: syntax, shellcheck (when installed), unit tests and
# dry-run snapshots. Works without root and outside Ubuntu.
#
#   bash tests/run.sh                      # all checks
#   UPDATE_SNAPSHOTS=1 bash tests/run.sh   # rewrite the dry-run snapshots
set -uo pipefail

cd "$(dirname "$0")/.." || exit 1
export NO_COLOR=1
failed=0

section() { printf '\n== %s\n' "$1"; }

SCRIPTS=(setup.sh new-site.sh deploy.sh lib/common.sh lib/steps/*.sh tests/*.sh)

section "bash -n"
for f in "${SCRIPTS[@]}"; do
    if bash -n "$f"; then
        printf 'ok   %s\n' "$f"
    else
        printf 'FAIL %s\n' "$f"
        failed=$((failed + 1))
    fi
done

section "shellcheck"
if command -v shellcheck >/dev/null 2>&1; then
    if shellcheck -x --severity=style "${SCRIPTS[@]}"; then
        printf 'ok   shellcheck (%d files)\n' "${#SCRIPTS[@]}"
    else
        failed=$((failed + 1))
    fi
else
    printf 'skip shellcheck is not installed (apt install shellcheck)\n'
fi

for t in tests/test_*.sh; do
    section "$t"
    bash "$t" || failed=$((failed + 1))
done

printf '\n'
if ((failed > 0)); then
    printf '%d test group(s) failed\n' "$failed"
    exit 1
fi
printf 'all test groups passed\n'
