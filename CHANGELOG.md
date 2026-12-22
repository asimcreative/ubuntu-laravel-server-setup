# Changelog

All notable changes to this project are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and the project uses [Semantic Versioning](https://semver.org/).

## Unreleased

### Fixed

- The SSH lockout guard looked for the deploy user's key login only in journal entries from the `sshd` process. OpenSSH 9.8 and newer (Ubuntu 26.04 has 10.2, used with `ALLOW_UNSUPPORTED_OS=yes`) log logins from `sshd-session`, so on a server without `/var/log/auth.log` the login was never found and SSH hardening was always postponed. The journal is now searched for both. Ubuntu 24.04 (OpenSSH 9.6) is not affected.

## [1.0.2] - 2026-12-21

### Fixed

- `laravel-new-site` no longer gives two long domains the same database, database user, PHP-FPM pool, queue worker and cron names. The site name was cut to 32 characters, so `staging.mycompany-international.com` and `staging.mycompany-international.net` both became `staging_mycompany_international`: the second site reused the first site's database user and overwrote its worker and scheduler files. Names longer than 32 characters now keep 25 characters plus `_` and 6 hex characters of the domain's SHA-256. Shorter names are unchanged. A site with a long domain created before this fix keeps its old names; re-running `laravel-new-site` for it would create new ones.
- `PHP_UPLOAD_MAX` now also sets Nginx's `client_max_body_size`. It was fixed at `64m`, so with `PHP_UPLOAD_MAX="256M"` an upload over 64 MB was still refused by Nginx with "413 Request Entity Too Large". Run `setup.sh` again to apply it to an existing server. The default stays 64 MB.
- After a deploy that failed its health check (or a manual `--rollback`) followed by a good deploy, `laravel-deploy --rollback` switched the site to the bad release, because it was the newest older one. Releases that were rolled back are now marked, skipped by later rollbacks and shown by `--list`, and pruning no longer deletes the release a rollback would use.

## [1.0.1] - 2026-12-16

### Fixed

- The test fixture `tests/fixtures/setup.conf` was ignored by `.gitignore` and never committed, so the tests failed on a fresh clone. It is now tracked.
- Re-running `setup.sh` no longer drops a `test` database that holds data. The sample `test` database is dropped only while it is empty, and only the anonymous user's grants on `test` / `test_%` are removed.
- `bash tests/run.sh` now passes its shellcheck group (shellcheck 0.12): a local array in `quote_cmd` no longer shares its name with test variables, `laravel-deploy` no longer sets two settings it never reads, and variables read by other files carry a targeted `disable=SC2034` with the reason.

### Added

- `tests/test_database.sh`: the database hardening runs against a stubbed `mysql` client and must keep a non-empty `test` database.

## [1.0.0] - 2026-12-16

### Added

- `setup.sh`: idempotent provisioning for Ubuntu 24.04 LTS, configured by a parsed (never sourced) `setup.conf`, with `--dry-run`, `--verbose`, `--only` and `--list-steps`.
- Deploy user with SSH keys, sudo in `password` or `nopasswd` mode.
- SSH hardening (no root login, no password authentication) guarded by lockout checks: valid authorized_keys with safe permissions, working sudo, and a successful key login in the SSH log; verified with `sshd -t` / `sshd -T`.
- UFW (SSH, 80, 443) with an sshd port sanity check, fail2ban, unattended security upgrades, timezone, swap file.
- Nginx with a default deny server, PHP-FPM from the ondrej/php PPA or Ubuntu, Composer via the SHA-384 verified installer, MySQL or MariaDB with secure defaults, Redis, Node.js via NodeSource or nvm, Supervisor, Certbot snap, logrotate.
- `laravel-new-site`: directories, Nginx server block, optional PHP-FPM pool, database and user, `.env` with a random `APP_KEY`, queue workers, scheduler, Let's Encrypt.
- `laravel-deploy`: zero-downtime releases with shared storage, opt-in migrations, `artisan optimize`, queue restart, PHP-FPM reload, health check with automatic rollback, `--rollback`, `--list`, release pruning.
- Test suite (`tests/run.sh`): syntax checks, optional shellcheck, config parsing tests, helper unit tests, dry-run snapshots and SSH guard tests.
