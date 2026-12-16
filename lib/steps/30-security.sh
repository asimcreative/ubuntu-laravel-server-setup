# shellcheck shell=bash
# Firewall (UFW), fail2ban and unattended security upgrades.

# sshd_ports: ports in the effective sshd configuration, one per line.
sshd_ports() {
    sshd -T 2>/dev/null | awk '$1 == "port" { print $2 }'
}

step_firewall() {
    step "Firewall (UFW)"
    if [[ "$ENABLE_UFW" != yes ]]; then
        info "ENABLE_UFW=no, skipping"
        return 0
    fi

    # Opening the wrong port and then enabling the firewall would cut off SSH.
    if ! is_dry_run; then
        local ports
        ports=$(sshd_ports || true)
        if [[ -n "$ports" ]] && ! grep -qx -- "$SSH_PORT" <<<"$ports"; then
            die "sshd listens on port(s) $(tr '\n' ' ' <<<"$ports")but SSH_PORT=$SSH_PORT; fix SSH_PORT before enabling the firewall"
        fi
    fi

    apt_install ufw
    # Allow rules first, enable last, so the SSH session survives.
    run ufw allow "$SSH_PORT/tcp" comment SSH
    run ufw allow 80/tcp comment HTTP
    run ufw allow 443/tcp comment HTTPS
    run ufw default deny incoming
    run ufw default allow outgoing
    if probe ufw_active; then
        ok "ufw is active"
    else
        run ufw --force enable
    fi
}

ufw_active() { [[ "$(ufw status 2>/dev/null)" == *"Status: active"* ]]; }

step_fail2ban() {
    step "fail2ban"
    if [[ "$ENABLE_FAIL2BAN" != yes ]]; then
        info "ENABLE_FAIL2BAN=no, skipping"
        return 0
    fi
    # python3-systemd lets fail2ban read the journal; minimal 24.04 images
    # have no /var/log/auth.log for it to read otherwise.
    apt_install fail2ban python3-systemd
    write_file /etc/fail2ban/jail.d/laravel-server.local 0644 root:root <<CONF
# Managed by ubuntu-laravel-server-setup
[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5
# Repeat offenders are banned for longer each time (up to a week).
bantime.increment = true
bantime.maxtime = 1w

[sshd]
enabled = true
port = $SSH_PORT
backend = systemd
CONF
    run systemctl enable fail2ban
    if [[ "$FILE_CHANGED" == 1 ]]; then
        run systemctl restart fail2ban
    else
        ok "fail2ban configuration unchanged"
    fi
}

step_unattended_upgrades() {
    step "Unattended security upgrades"
    if [[ "$ENABLE_UNATTENDED_UPGRADES" != yes ]]; then
        info "ENABLE_UNATTENDED_UPGRADES=no, skipping"
        return 0
    fi
    local reboot=false
    [[ "$AUTO_REBOOT" == yes ]] && reboot=true

    apt_install unattended-upgrades
    write_file /etc/apt/apt.conf.d/20auto-upgrades 0644 root:root <<'CONF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
CONF
    # Ubuntu's 50unattended-upgrades already limits upgrades to the security
    # pocket; this file (read after it) only sets cleanup and reboot policy.
    write_file /etc/apt/apt.conf.d/52laravel-server-unattended 0644 root:root <<CONF
// Managed by ubuntu-laravel-server-setup
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Automatic-Reboot "$reboot";
Unattended-Upgrade::Automatic-Reboot-Time "$AUTO_REBOOT_TIME";
CONF
    run systemctl enable --now unattended-upgrades
    if [[ "$AUTO_REBOOT" != yes ]]; then
        note "Security updates install automatically, but reboots do not. Check for /var/run/reboot-required now and then."
    fi
}
