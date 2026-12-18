# shellcheck shell=bash
# Shared helpers for setup.sh, new-site.sh and deploy.sh.
#
# Every command that changes the system goes through `run`, `write_file`,
# `ensure_line` or `write_sudoers`, so `--dry-run` can print the plan instead
# of executing it. Read-only checks go through `probe`, which reports
# "not present yet" in dry-run mode so the plan is the same on any machine.

DRY_RUN="${DRY_RUN:-0}"
VERBOSE="${VERBOSE:-0}"
FILE_CHANGED=0

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    C_BOLD=$'\e[1m' C_RED=$'\e[31m' C_GREEN=$'\e[32m' C_YELLOW=$'\e[33m' C_RESET=$'\e[0m'
else
    C_BOLD='' C_RED='' C_GREEN='' C_YELLOW='' C_RESET=''
fi

# ----------------------------------------------------------------- output

step() { printf '\n%s==> %s%s\n' "$C_BOLD" "$*" "$C_RESET"; }
info() { printf '    %s\n' "$*"; }
ok() { printf '    %sok%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn() { printf '%swarning:%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
die() {
    printf '%serror:%s %s\n' "$C_RED" "$C_RESET" "$*" >&2
    exit 1
}

is_dry_run() { [[ "$DRY_RUN" == 1 ]]; }

# quote_cmd ARGS...: render a command line for display, single-quoting any
# argument that contains characters outside a safe set.
quote_cmd() {
    local quoted=() arg q="'\\''"
    for arg in "$@"; do
        if [[ "$arg" =~ ^[A-Za-z0-9_./:=@%+,-]+$ ]]; then
            quoted+=("$arg")
        else
            quoted+=("'${arg//\'/$q}'")
        fi
    done
    printf '%s' "${quoted[*]}"
}

# run CMD ARGS...: execute, or print in dry-run mode.
run() {
    if is_dry_run; then
        printf '    [dry-run] %s\n' "$(quote_cmd "$@")"
        return 0
    fi
    "$@"
}

# probe CMD ARGS...: read-only check. Always "false" in dry-run mode so the
# plan shows every action the script would make sure of.
probe() {
    is_dry_run && return 1
    "$@"
}

# ------------------------------------------------------------------ files

# write_file PATH MODE OWNER < content
# Writes atomically and only when the content differs. Sets FILE_CHANGED=1
# when the file was created or changed, 0 otherwise.
# shellcheck disable=SC2034 # FILE_CHANGED is read by the callers in lib/steps and new-site.sh
write_file() {
    local path=$1 mode=$2 owner=$3 content tmp
    content="$(cat; printf x)"
    content="${content%x}"
    if is_dry_run; then
        printf '    [dry-run] write %s (%s %s)\n' "$path" "$mode" "$owner"
        if [[ "$VERBOSE" == 1 ]]; then
            printf '%s' "$content" | sed 's/^/        | /'
        fi
        FILE_CHANGED=1
        return 0
    fi
    mkdir -p "$(dirname "$path")"
    if [[ -f "$path" ]] && [[ "$(cat "$path"; printf x)" == "${content}x" ]]; then
        chmod "$mode" "$path"
        chown "$owner" "$path"
        FILE_CHANGED=0
        return 0
    fi
    # The temporary name contains a dot, so sudo, cron and include globs
    # (*.conf) ignore it until the final rename.
    tmp="$(mktemp "${path}.tmp.XXXXXX")"
    printf '%s' "$content" >"$tmp"
    chmod "$mode" "$tmp"
    chown "$owner" "$tmp"
    mv -f "$tmp" "$path"
    FILE_CHANGED=1
}

# ensure_line FILE LINE: append LINE unless the file already has it exactly.
ensure_line() {
    local file=$1 line=$2
    if ! is_dry_run && [[ -f "$file" ]] && grep -qxF -- "$line" "$file"; then
        return 0
    fi
    if is_dry_run; then
        printf '    [dry-run] ensure line in %s: %s\n' "$file" "$line"
        return 0
    fi
    printf '%s\n' "$line" >>"$file"
}

# write_sudoers PATH < content: like write_file, but the file is checked with
# `visudo -c` before it is installed. A broken sudoers file can lock you out.
write_sudoers() {
    local path=$1 content tmp
    content="$(cat)"
    if is_dry_run; then
        printf '    [dry-run] write %s (0440 root:root, checked with visudo -c)\n' "$path"
        return 0
    fi
    if [[ -f "$path" ]] && [[ "$(cat "$path")" == "$content" ]]; then
        return 0
    fi
    tmp="$(mktemp "${path}.tmp.XXXXXX")"
    printf '%s\n' "$content" >"$tmp"
    chmod 0440 "$tmp"
    if ! visudo -cqf "$tmp"; then
        rm -f "$tmp"
        die "refusing to install invalid sudoers file $path"
    fi
    mv -f "$tmp" "$path"
}

# render_template FILE KEY=VALUE...: replace {{KEY}} placeholders. Fails if a
# placeholder is left over.
render_template() {
    local file=$1 text kv key value
    shift
    [[ -r "$file" ]] || die "template not found: $file"
    text="$(cat "$file"; printf x)"
    text="${text%x}"
    for kv in "$@"; do
        key=${kv%%=*}
        value=${kv#*=}
        text=${text//"{{$key}}"/"$value"}
    done
    if [[ "$text" =~ \{\{[A-Z0-9_]+\}\} ]]; then
        die "template $file: no value for ${BASH_REMATCH[0]}"
    fi
    printf '%s' "$text"
}

# ----------------------------------------------------------------- config

# strip_value RAW: turn the right-hand side of KEY=VALUE into the value.
# Accepts "double quoted", 'single quoted' or bare values. Bare values may be
# followed by a " # comment". Nothing is expanded: `$` is rejected so a
# value like $HOME/key.pub fails loudly instead of being taken literally.
strip_value() {
    local raw=$1 value
    local re_double='^"([^"]*)"([[:space:]]+#.*)?$'
    local re_single="^'([^']*)'([[:space:]]+#.*)?\$"
    local re_bare='^([^[:space:]"#'"'"']*)([[:space:]]+#.*)?$'
    raw="${raw%"${raw##*[![:space:]]}"}"
    if [[ "$raw" =~ $re_double ]]; then
        value=${BASH_REMATCH[1]}
    elif [[ "$raw" =~ $re_single ]]; then
        value=${BASH_REMATCH[1]}
    elif [[ "$raw" =~ $re_bare ]]; then
        value=${BASH_REMATCH[1]}
    else
        return 1
    fi
    [[ "$value" == *'$'* || "$value" == *'`'* ]] && return 1
    printf '%s' "$value"
}

# load_config FILE KEY...: read KEY=VALUE lines from FILE into variables.
# Only the listed keys are accepted (catches typos). The file is parsed, never
# sourced, so it cannot run commands.
load_config() {
    local file=$1 line key value n=0
    shift
    local -A allowed=()
    for key in "$@"; do allowed[$key]=1; done
    [[ -f "$file" && -r "$file" ]] || die "config file not found or not readable: $file"
    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$((n + 1))
        line=${line%$'\r'}
        [[ "$line" =~ ^[[:space:]]*(#.*)?$ ]] && continue
        if [[ "$line" =~ ^[[:space:]]*([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
            key=${BASH_REMATCH[1]}
            value=${BASH_REMATCH[2]}
        else
            die "$file:$n: expected KEY=value, got: $line"
        fi
        [[ -n "${allowed[$key]:-}" ]] || die "$file:$n: unknown setting $key"
        value=$(strip_value "$value") ||
            die "$file:$n: invalid value for $key (quote values with spaces; \$ and backticks are not allowed)"
        printf -v "$key" '%s' "$value"
    done <"$file"
}

# ------------------------------------------------------------- validators

is_yes_no() { [[ "$1" == yes || "$1" == no ]]; }
valid_username() { [[ "$1" =~ ^[a-z_][a-z0-9_-]{0,31}$ && "$1" != root ]]; }
valid_timezone() { [[ "$1" =~ ^[A-Za-z]+(/[A-Za-z0-9_+-]+){0,2}$ ]]; }
valid_swap_size() { [[ "$1" =~ ^(0|[1-9][0-9]{0,5}[MG])$ ]]; }
valid_php_version() { [[ "$1" =~ ^8\.[2-9]$ ]]; }
valid_node_major() { [[ "$1" =~ ^[1-9][0-9]$ ]]; }
valid_nvm_version() { [[ "$1" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
valid_hhmm() { [[ "$1" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]]; }
valid_abs_path() { [[ "$1" =~ ^/[A-Za-z0-9._/-]*$ && "$1" != *..* ]]; }
valid_email() { [[ "$1" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; }

valid_port() {
    [[ "$1" =~ ^[0-9]{1,5}$ ]] && ((10#$1 >= 1 && 10#$1 <= 65535))
}

valid_domain() {
    local re='^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$'
    [[ ${#1} -le 253 && "$1" =~ $re ]]
}

valid_word_list() {
    local word
    [[ -n "$1" ]] || return 1
    for word in $1; do
        [[ "$word" =~ ^[a-z0-9]+$ ]] || return 1
    done
}

# valid_ssh_pubkey LINE: an OpenSSH public key line (type, base64, comment).
valid_ssh_pubkey() {
    local re='^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+/]{32,}={0,3}( [^[:cntrl:]]*)?$'
    [[ "$1" =~ $re ]]
}

# --------------------------------------------------------------- helpers

# swap_size_mb SIZE: "2G" -> 2048, "512M" -> 512.
swap_size_mb() {
    local size=$1
    case "$size" in
        *G) printf '%s' "$((${size%G} * 1024))" ;;
        *M) printf '%s' "${size%M}" ;;
        *) return 1 ;;
    esac
}

# site_slug DOMAIN: safe identifier for database, pool and file names.
# "shop.example.com" -> "shop_example_com" (max 32 chars, MySQL user limit).
# Longer names keep their first 25 characters plus "_" and 6 hex characters
# of the domain's SHA-256, so two long domains that share a prefix (for
# example the .com and .net of the same name) never get the same database,
# pool, worker or cron names.
site_slug() {
    local slug hash
    slug=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9\n' '_')
    if ((${#slug} > 32)); then
        hash=$(printf '%s' "$1" | sha256sum | cut -c1-6)
        slug=${slug:0:25}
        slug="${slug%_}_$hash"
    fi
    printf '%s' "$slug"
}

# random_secret BYTES: hex string from the kernel CSPRNG.
random_secret() {
    od -An -N"${1:-24}" -tx1 /dev/urandom | tr -d ' \n'
}

pkg_installed() {
    [[ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null)" == "install ok installed" ]]
}

user_exists() { id -u "$1" >/dev/null 2>&1; }

# user_home USER: home directory (assumes /home/USER in dry-run mode).
user_home() {
    if is_dry_run || ! user_exists "$1"; then
        printf '/home/%s' "$1"
        return 0
    fi
    getent passwd "$1" | cut -d: -f6
}

# ensure_fpm_reload_sudoers USER PHP_VERSION: lets USER run exactly
# `systemctl reload phpX.Y-fpm` without a password (used by deploy.sh).
ensure_fpm_reload_sudoers() {
    local user=$1 version=$2
    write_sudoers "/etc/sudoers.d/91-laravel-php${version//./}-fpm-reload" <<EOF
# Managed by ubuntu-laravel-server-setup: lets $user reload PHP-FPM after a deploy.
$user ALL=(root) NOPASSWD: /usr/bin/systemctl reload php${version}-fpm, /usr/bin/systemctl reload php${version}-fpm.service
EOF
}

require_root() {
    is_dry_run && return 0
    [[ "${EUID:-$(id -u)}" -eq 0 ]] || die "run this as root (for example: sudo $0 ...)"
}
