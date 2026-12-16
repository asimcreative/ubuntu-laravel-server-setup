# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses
[Semantic Versioning](https://semver.org/).

## [1.0.0] - 2026-12-16

### Added

- `setup.sh`: idempotent provisioning for Ubuntu 24.04 LTS, configured by a
  parsed (never sourced) `setup.conf`, with `--dry-run`, `--verbose`, `--only`
  and `--list-steps`.
- Deploy user with SSH keys, sudo in `password` or `nopasswd` mode.
- SSH hardening (no root login, no password authentication) guarded by
  lockout checks: valid authorized_keys with safe permissions, working sudo,
  and a successful key login in the SSH log; verified with `sshd -t` / `sshd -T`.
- UFW (SSH, 80, 443) with an sshd port sanity check, fail2ban, unattended
  security upgrades, timezone, swap file.
- Nginx with a default deny server, PHP-FPM from the ondrej/php PPA or Ubuntu,
  Composer via the SHA-384 verified installer, MySQL or MariaDB with secure
  defaults, Redis, Node.js via NodeSource or nvm, Supervisor, Certbot snap,
  logrotate.
- `laravel-new-site`: directories, Nginx server block, optional PHP-FPM pool,
  database and user, `.env` with a random `APP_KEY`, queue workers,
  scheduler, Let's Encrypt.
- `laravel-deploy`: zero-downtime releases with shared storage, opt-in
  migrations, `artisan optimize`, queue restart, PHP-FPM reload, health check
  with automatic rollback, `--rollback`, `--list`, release pruning.
- Test suite (`tests/run.sh`): syntax checks, optional shellcheck, config
  parsing tests, helper unit tests, dry-run snapshots and SSH guard tests.
