# shellcheck shell=bash
# Minimal assertion helpers shared by the test files.

TESTS_RUN=0
TESTS_FAILED=0
# shellcheck disable=SC2034 # used by the test files that source this one
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export NO_COLOR=1

pass() {
    TESTS_RUN=$((TESTS_RUN + 1))
    printf 'ok   %s\n' "$1"
}

fail() {
    TESTS_RUN=$((TESTS_RUN + 1))
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf 'FAIL %s\n' "$1"
    if [[ -n "${2:-}" ]]; then
        printf '%s\n' "$2" | sed 's/^/       /'
    fi
}

# assert_eq EXPECTED ACTUAL NAME
assert_eq() {
    if [[ "$1" == "$2" ]]; then
        pass "$3"
    else
        fail "$3" "expected: [$1]"$'\n'"actual:   [$2]"
    fi
}

# assert_ok NAME CMD...: CMD must succeed.
assert_ok() {
    local name=$1
    shift
    if "$@"; then pass "$name"; else fail "$name" "command failed: $*"; fi
}

# assert_fails NAME CMD...: CMD must fail.
assert_fails() {
    local name=$1
    shift
    if "$@"; then fail "$name" "command succeeded: $*"; else pass "$name"; fi
}

# assert_contains HAYSTACK NEEDLE NAME
assert_contains() {
    if [[ "$1" == *"$2"* ]]; then
        pass "$3"
    else
        fail "$3" "missing: [$2]"
    fi
}

# assert_not_contains HAYSTACK NEEDLE NAME
assert_not_contains() {
    if [[ "$1" != *"$2"* ]]; then
        pass "$3"
    else
        fail "$3" "unexpected: [$2]"
    fi
}

finish() {
    printf -- '-- %d checks, %d failed\n' "$TESTS_RUN" "$TESTS_FAILED"
    ((TESTS_FAILED == 0))
}
