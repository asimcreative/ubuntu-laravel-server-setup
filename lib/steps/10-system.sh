# shellcheck shell=bash
# Base packages, timezone and swap.

APT_UPDATED=0

apt_update() {
    run apt-get update -q
    APT_UPDATED=1
}

# apt_install PACKAGE...: install the packages that are not installed yet.
apt_install() {
    local missing=() pkg
    for pkg in "$@"; do
        probe pkg_installed "$pkg" || missing+=("$pkg")
    done
    if ((${#missing[@]} == 0)); then
        ok "already installed: $*"
        return 0
    fi
    [[ "$APT_UPDATED" == 1 ]] || apt_update
    run apt-get install -y -q "${missing[@]}"
}

step_packages() {
    step "Base packages"
    apt_update
    if [[ "$UPGRADE_PACKAGES" == yes ]]; then
        # Keep locally modified config files when a package ships a new one.
        run apt-get upgrade -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold
    fi
    apt_install acl ca-certificates cron curl git gnupg logrotate software-properties-common unzip
}

step_timezone() {
    step "Timezone ($TIMEZONE)"
    if ! is_dry_run && [[ ! -f "/usr/share/zoneinfo/$TIMEZONE" ]]; then
        die "unknown timezone: $TIMEZONE (see: timedatectl list-timezones)"
    fi
    local current
    current=$(probe timedatectl show --property=Timezone --value 2>/dev/null || true)
    if [[ "$current" == "$TIMEZONE" ]]; then
        ok "timezone is $TIMEZONE"
    else
        run timedatectl set-timezone "$TIMEZONE"
    fi
}

swap_active() { [[ -n "$(swapon --show --noheadings 2>/dev/null)" ]]; }
swapfile_active() { swapon --show=NAME --noheadings 2>/dev/null | grep -qx /swapfile; }

step_swap() {
    step "Swap"
    if [[ "$SWAP_SIZE" == 0 ]]; then
        info "SWAP_SIZE=0, no swap file"
        return 0
    fi

    if probe swapfile_active; then
        ok "/swapfile is active"
        ensure_line /etc/fstab "/swapfile none swap sw 0 0"
    elif probe swap_active; then
        ok "swap is already active (not /swapfile); leaving it alone"
    else
        if ! probe test -f /swapfile; then
            # fallocate is instant; dd is the fallback for filesystems where
            # fallocate'd files cannot be used as swap.
            run fallocate -l "$SWAP_SIZE" /swapfile ||
                run dd if=/dev/zero of=/swapfile bs=1M count="$(swap_size_mb "$SWAP_SIZE")" status=none
        fi
        run chmod 600 /swapfile
        run mkswap /swapfile
        run swapon /swapfile
        ensure_line /etc/fstab "/swapfile none swap sw 0 0"
    fi

    write_file /etc/sysctl.d/99-laravel-server.conf 0644 root:root <<CONF
# Managed by ubuntu-laravel-server-setup
vm.swappiness = $SWAPPINESS
vm.vfs_cache_pressure = 50
CONF
    if [[ "$FILE_CHANGED" == 1 ]]; then
        run sysctl -q -p /etc/sysctl.d/99-laravel-server.conf
    fi
}
