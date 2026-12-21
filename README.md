# ubuntu-laravel-server-setup: Laravel server setup script for Ubuntu 24.04 VPS

ubuntu-laravel-server-setup is a free, open-source Bash script for Laravel developers that turns a fresh Ubuntu 24.04 LTS VPS into a production Laravel host with one command: Nginx, PHP-FPM, MySQL or MariaDB, Redis, Node.js, Supervisor, Certbot, a firewall and hardened SSH. It is built by [Muhammad Asim Saleem](https://www.asimsaleem.dev).

```bash
git clone https://github.com/asimcreative/ubuntu-laravel-server-setup.git && cd ubuntu-laravel-server-setup
```

[![CI](https://github.com/asimcreative/ubuntu-laravel-server-setup/actions/workflows/ci.yml/badge.svg)](https://github.com/asimcreative/ubuntu-laravel-server-setup/actions/workflows/ci.yml)

You get a sudo deploy user with key-only SSH, a firewall, fail2ban, automatic security updates, swap, Nginx, PHP-FPM, Composer, MySQL or MariaDB, Redis, Node.js, Supervisor and Certbot. Two small tools come with it: `laravel-new-site` creates a site and `laravel-deploy` ships it with zero downtime.

The script is plain Bash with no agents and no control panel, and it is safe to run again. Use `--dry-run` first to see exactly what it would do.

```
sudo ./setup.sh --config setup.conf           # provision the server
sudo laravel-new-site example.com --db --queue --scheduler --ssl
sudo -iu deploy laravel-deploy example.com    # zero-downtime deploy
```

## Features

- **Idempotent.** Every step checks the current state first. Config files are only rewritten when their content changes, and services are only restarted when something changed.
- **`--dry-run`** prints the full plan without root and without touching anything. Add `--verbose` to see the content of every file it would write.
- **SSH hardening that cannot lock you out.** Root login and password authentication are disabled only after the script has verified that the deploy user exists, has a valid `authorized_keys` file with permissions sshd accepts, can use sudo, and has actually logged in with a key (a successful login in the SSH log). The new settings are then tested with `sshd -t` and confirmed with `sshd -T` before sshd is reloaded.
- **Firewall:** UFW allows only SSH, 80 and 443. It checks that `SSH_PORT` matches the port sshd really listens on before enabling.
- **Security baseline:** fail2ban for SSH (journal backend, with longer bans for repeat offenders), unattended security upgrades, `server_tokens off`, and a default Nginx server that drops requests for unknown host names.
- **PHP 8.x** from the [ondrej/php PPA](https://launchpad.net/~ondrej/+archive/ubuntu/php) (third-party, see [Security notes](#security-notes)), or Ubuntu's own PHP 8.3, with common Laravel extensions and tuned OPcache.
- **Composer** installed through the official installer, verified against its published SHA-384 signature.
- **MySQL 8.0 or MariaDB** from Ubuntu, with the non-interactive equivalent of `mysql_secure_installation`. The sample `test` database is dropped only while it is empty, so a re-run never deletes a `test` database you have put data in. It listens on localhost only, and root uses socket authentication, so no root password exists to leak.
- **Node.js LTS** from NodeSource's signed apt repository (default), or nvm for the deploy user.
- **Supervisor** queue workers, a cron entry for the scheduler, Certbot (snap) with automatic renewal, and logrotate for Laravel logs.
- **`laravel-new-site`** sets up everything a site needs: directories, an Nginx server block, an optional PHP-FPM pool, a database and user with a random password written to `.env` (never printed), queue workers, the scheduler and Let's Encrypt.
- **`laravel-deploy`** does zero-downtime releases (`releases/`, `shared/`, an atomic `current` symlink). It keeps the last N releases, runs migrations only when you opt in, caches config, routes, views and events, restarts queues, reloads PHP-FPM, can run a health check with automatic rollback, and offers `--rollback`.

## Sample output

`--dry-run` prints the full plan without root and changes nothing. This is a real dry run with the test config in `tests/fixtures/setup.conf` (PHP 8.4, MySQL, timezone Asia/Karachi), the same output the snapshot tests compare against. Steps between the ones shown (swap, fail2ban, unattended upgrades, Nginx, PHP, Composer, database, Redis, Node.js, Supervisor, Certbot, log rotation and the site tools) are cut here and marked `...`; the complete plan is in [`tests/snapshots/setup-dry-run.txt`](tests/snapshots/setup-dry-run.txt):

```text
$ ./setup.sh --config setup.conf --dry-run
Dry run: nothing will be changed. Steps: preflight packages timezone swap deploy_user firewall fail2ban unattended_upgrades nginx php composer database redis node supervisor certbot logrotate install_tools ssh_hardening

==> Preflight checks
    ok Ubuntu 24.04 LTS
    a real run needs root

==> Base packages
    [dry-run] apt-get update -q
    [dry-run] apt-get upgrade -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold
    [dry-run] apt-get install -y -q acl ca-certificates cron curl git gnupg logrotate software-properties-common unzip

==> Timezone (Asia/Karachi)
    [dry-run] timedatectl set-timezone Asia/Karachi

...

==> Deploy user (deploy)
    [dry-run] useradd --create-home --shell /bin/bash --user-group deploy
    [dry-run] usermod -aG sudo,www-data deploy
    [dry-run] install -d -m 0700 -o deploy -g deploy /home/deploy/.ssh
    [dry-run] install -m 0600 -o deploy -g deploy /dev/null /home/deploy/.ssh/authorized_keys
    [dry-run] add key to /home/deploy/.ssh/authorized_keys: ssh-ed25519 ...00000000 (you@laptop)
    [dry-run] chmod 0600 /home/deploy/.ssh/authorized_keys
    [dry-run] chown deploy:deploy /home/deploy/.ssh/authorized_keys
    [dry-run] ask for a sudo password for deploy (passwd deploy) if it has none

==> Firewall (UFW)
    [dry-run] apt-get install -y -q ufw
    [dry-run] ufw allow 22/tcp comment SSH
    [dry-run] ufw allow 80/tcp comment HTTP
    [dry-run] ufw allow 443/tcp comment HTTPS
    [dry-run] ufw default deny incoming
    [dry-run] ufw default allow outgoing
    [dry-run] ufw --force enable

...

==> SSH hardening
    [dry-run] check first: deploy exists, has a valid authorized_keys file with safe permissions,
    [dry-run]   can use sudo, and a successful key login as deploy is in the SSH log
    [dry-run] only if every check passes:
    [dry-run] write /etc/ssh/sshd_config.d/00-laravel-server-hardening.conf (0644 root:root)
    [dry-run] sshd -t, confirm the effective values with sshd -T, reload ssh
    [dry-run] otherwise: leave sshd unchanged and explain how to finish

==> Done
    Dry run finished. Nothing was changed.
    - Security updates install automatically, but reboots do not. Check for /var/run/reboot-required now and then.
    - Create a database and user per site with: laravel-new-site <domain> --db
    - New site: sudo laravel-new-site example.com --alias www.example.com --db --queue --scheduler --ssl
```

## Requirements

- A fresh **Ubuntu 24.04 LTS** server (x86_64 or arm64) with root or sudo access. At least 1 GB RAM is recommended.
- An SSH key pair on your computer (`ssh-keygen -t ed25519`).
- For SSL: a domain whose DNS A/AAAA records point at the server.

## Quick start

```bash
# 1. On the server, as root (or with sudo)
git clone https://github.com/asimcreative/ubuntu-laravel-server-setup.git
cd ubuntu-laravel-server-setup
cp setup.conf.example setup.conf
nano setup.conf          # at least: DEPLOY_SSH_PUBKEY (or _FILE), TIMEZONE, PHP_VERSION, CERTBOT_EMAIL

# 2. Preview, then apply
./setup.sh --config setup.conf --dry-run
sudo ./setup.sh --config setup.conf
```

On the first run you are asked to choose a password for the deploy user. sudo uses it; SSH logins use the key. SSH hardening is then **postponed on purpose**, because there is no proof yet that the key works:

```bash
# 3. Keep the root session open. From your computer, in a NEW terminal:
ssh deploy@your-server-ip

# 4. Now finish the hardening (as deploy, with sudo):
sudo ~/ubuntu-laravel-server-setup/setup.sh --config ~/ubuntu-laravel-server-setup/setup.conf --only ssh_hardening
```

Use the path where you cloned the repository. If you cloned it as root under `/root`, copy it somewhere the deploy user can read, or run step 4 from your still-open root session.

Your first site:

```bash
sudo laravel-new-site example.com --alias www.example.com \
    --repo git@github.com:you/example.git --db --queue --scheduler --ssl

sudo -iu deploy
ssh-keygen -t ed25519              # once: add ~/.ssh/id_ed25519.pub as a deploy key on GitHub/GitLab
ssh -T git@github.com              # once: verify and accept the host key
laravel-deploy example.com --migrate
```

## Configuration (`setup.conf`)

The file is **parsed, not executed**: `KEY=value` per line, quotes allowed, `$VARIABLES` and `$(commands)` are rejected, and unknown keys are errors.

| Key | Default | Description |
|---|---|---|
| `DEPLOY_USER` | `deploy` | Non-root user that owns the sites and deploys. Added to `sudo` and `www-data` |
| `DEPLOY_SSH_PUBKEY` | | One public key line for the deploy user |
| `DEPLOY_SSH_PUBKEY_FILE` | | File on the server with keys, e.g. `/root/.ssh/authorized_keys`. Lines with options (`command=...`) are skipped |
| `DEPLOY_SUDO` | `password` | `password`: sudo asks for the user's password. `nopasswd`: it never asks |
| `SSH_PORT` | `22` | The port sshd already uses. Opened in UFW and checked against `sshd -T` |
| `DISABLE_ROOT_LOGIN` | `yes` | `PermitRootLogin no`, applied only after the safety checks pass |
| `DISABLE_PASSWORD_AUTH` | `yes` | `PasswordAuthentication no` and `KbdInteractiveAuthentication no`, same checks |
| `SKIP_SSH_LOGIN_CHECK` | `no` | Skip only the "key login seen in the SSH log" check |
| `TIMEZONE` | `Asia/Karachi` | Any `timedatectl list-timezones` value |
| `SWAP_SIZE` | `2G` | `/swapfile` size, `0` for none. Skipped if swap is already active |
| `SWAPPINESS` | `10` | `vm.swappiness` |
| `UPGRADE_PACKAGES` | `yes` | Run `apt-get upgrade` (keeps locally modified config files) |
| `ENABLE_UFW` | `yes` | Firewall: allow SSH, 80, 443; deny other incoming traffic |
| `ENABLE_FAIL2BAN` | `yes` | fail2ban `sshd` jail |
| `ENABLE_UNATTENDED_UPGRADES` | `yes` | Daily security updates |
| `AUTO_REBOOT` / `AUTO_REBOOT_TIME` | `no` / `04:00` | Reboot automatically when an update requires it |
| `PHP_VERSION` | `8.4` | PHP version (8.2 or newer) |
| `PHP_USE_PPA` | `yes` | Use the ondrej/php PPA. `no` requires `PHP_VERSION=8.3` |
| `PHP_EXTENSIONS` | `cli fpm common mysql mbstring xml curl zip bcmath intl gd readline redis sqlite3 opcache` | Package suffixes (`php8.4-<ext>`). Drop `opcache` for PHP 8.5+ |
| `PHP_MEMORY_LIMIT` / `PHP_UPLOAD_MAX` | `256M` / `64M` | PHP-FPM limits. `PHP_UPLOAD_MAX` also sets Nginx's `client_max_body_size` |
| `PHP_OPCACHE_CHECK_TIMESTAMPS` | `no` | `no` is fastest. `laravel-deploy` reloads PHP-FPM, so new code is picked up |
| `DB_ENGINE` | `mysql` | `mysql`, `mariadb` or `none` |
| `INSTALL_REDIS` | `yes` | Redis bound to localhost |
| `NODE_METHOD` | `nodesource` | `nodesource`, `nvm` or `none` |
| `NODE_MAJOR` | `24` | Node.js major version (use an LTS line) |
| `NVM_VERSION` | `v0.40.3` | nvm release tag (only for `NODE_METHOD=nvm`) |
| `INSTALL_SUPERVISOR` | `yes` | Needed for `laravel-new-site --queue` |
| `INSTALL_CERTBOT` | `yes` | Certbot snap |
| `CERTBOT_EMAIL` | | Default e-mail for Let's Encrypt |
| `WEB_ROOT` | `/var/www` | Sites live in `WEB_ROOT/<domain>` |
| `LOG_RETENTION_DAYS` | `14` | Days of `laravel.log` / `worker.log` kept by logrotate |
| `ALLOW_UNSUPPORTED_OS` | `no` | Run on something other than Ubuntu 24.04 (untested) |

### Node.js: NodeSource or nvm?

- **NodeSource** (default) installs a system-wide `node` from a signed apt repository. It updates with `apt upgrade` and works for cron, Supervisor and every user. Choose it unless you need several Node versions.
- **nvm** installs Node for the deploy user only. It is handy when different apps need different Node versions; `laravel-deploy` loads nvm automatically. The trade-off is that the installer is a script downloaded from GitHub (pinned to `NVM_VERSION`) rather than a signed package.

## Steps

`./setup.sh --list-steps` prints them in order. `--only a,b` runs a subset (preflight always runs):

`preflight` `packages` `timezone` `swap` `deploy_user` `firewall` `fail2ban` `unattended_upgrades` `nginx` `php` `composer` `database` `redis` `node` `supervisor` `certbot` `logrotate` `install_tools` `ssh_hardening`

Everything is logged to `/var/log/laravel-server-setup.log`.

## Common tasks

### Create a site

```bash
sudo laravel-new-site example.com [--alias www.example.com] [--php 8.4] [--repo URL] [--branch main]
                                  [--pool] [--db] [--queue] [--workers 2] [--scheduler]
                                  [--ssl] [--email you@example.com] [--force] [--dry-run]
```

What it creates:

```
/var/www/example.com/
├── current -> releases/20261216093000   (after the first deploy)
├── releases/
├── shared/
│   ├── .env                              (0640, random APP_KEY and DB credentials)
│   └── storage/                          (group www-data, setgid)
└── deploy.conf                           (REPO, BRANCH, KEEP_RELEASES, ...)
/etc/nginx/sites-available/example.com.conf
/etc/php/8.4/fpm/pool.d/example_com.conf          (--pool)
/etc/supervisor/conf.d/example_com-worker.conf    (--queue)
/etc/cron.d/laravel-scheduler-example_com         (--scheduler)
```

`example_com` is the site's name with dots and dashes turned into underscores; it is also the database name and user. Names longer than 32 characters (the MySQL user name limit) keep their first 25 characters plus `_` and 6 characters of a hash of the domain, so two long domains never share a database, pool or worker.

Existing `.env`, `deploy.conf` and Nginx files are never overwritten. Use `--force` to regenerate the Nginx file, then re-run certbot.

### Deploy

```bash
sudo -iu deploy
laravel-deploy example.com                 # deploy BRANCH from deploy.conf
laravel-deploy example.com --migrate       # also run migrations (or RUN_MIGRATIONS=yes)
laravel-deploy example.com --branch v2.3.0 # a tag or another branch
laravel-deploy example.com --list          # releases, current marked
laravel-deploy example.com --rollback      # previous good release (migrations are not reverted)
laravel-deploy example.com --dry-run
```

A deploy runs: `git clone --depth 1`, link `shared/.env` and `shared/storage`, `composer install --no-dev --optimize-autoloader`, `npm ci && npm run build` (when `package.json` exists), `artisan storage:link`, optional `migrate --force`, `artisan optimize`, an atomic switch of `current`, a PHP-FPM reload, `queue:restart`, the optional `HEALTH_URL` check (automatic rollback on failure), and finally pruning of old releases. If anything fails before the switch, the new release directory is deleted and the live site keeps running.

A release that was rolled back, by the health check or with `--rollback`, stays in `releases/` for inspection and is shown as `(rolled back)` by `--list`. Later rollbacks skip it, and pruning keeps the release a rollback would use (unless you keep only one release).

### Other tasks

| Task | Command |
|---|---|
| Re-apply all settings after editing `setup.conf` | `sudo ./setup.sh --config setup.conf` |
| Only re-run one part | `sudo ./setup.sh --config setup.conf --only php,nginx` |
| Queue worker status / restart | `sudo supervisorctl status` / `sudo supervisorctl restart example_com-worker:*` |
| Firewall rules | `sudo ufw status verbose` |
| Banned IPs | `sudo fail2ban-client status sshd` |
| Certificate renewal test | `sudo certbot renew --dry-run` |
| Laravel logs | `tail -f /var/www/example.com/shared/storage/logs/laravel.log` |

## How permissions work

- Code in `releases/` belongs to the deploy user.
- `shared/storage` and each release's `bootstrap/cache` are group `www-data`, and the directories are setgid.
- PHP-FPM runs with `UMask=0002` (systemd drop-in). Deploys, cron and Supervisor also use umask 002, so files that PHP-FPM creates are writable by the deploy user and the other way round. The deploy user is in the `www-data` group.
- With `--pool`, the site's PHP-FPM pool runs as the deploy user instead of `www-data`, which keeps it separate from other sites' processes.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `SSH hardening postponed: no successful key login as deploy` | Expected on the first run. Log in as the deploy user with your key in a new terminal, then run `--only ssh_hardening` |
| `SSH hardening postponed: deploy has no password` | `sudo passwd deploy` (or set `DEPLOY_SUDO=nopasswd`), then re-run `--only ssh_hardening` |
| `sshd listens on port(s) 2222 but SSH_PORT=22` | Set `SSH_PORT` to the port you really use. The script refuses to enable a firewall that would cut you off |
| `the effective sshd settings do not match` | A `Match` block or another file in `/etc/ssh/sshd_config` sets these options. Check `sudo sshd -T \| grep -i -e password -e permitroot`. The drop-in was removed again |
| Locked out anyway | Use your provider's web console, then `rm /etc/ssh/sshd_config.d/00-laravel-server-hardening.conf && systemctl reload ssh` |
| `add-apt-repository` hangs or fails | Launchpad unreachable: check outbound HTTPS and DNS, then re-run with `--only php` |
| `nginx configuration test failed` | The script rolled back its change. Run `sudo nginx -t` for the details |
| certbot fails | DNS does not point at the server yet, or port 80 is blocked. The site works over HTTP; re-run the printed certbot command later |
| `Permission denied` writing `storage/logs/laravel.log` | The file was created by root (for example by `sudo php artisan`). Run artisan as the deploy user. Fix with `sudo chown -R deploy:www-data shared/storage && sudo chmod -R g+w shared/storage` |
| `could not reload php8.4-fpm` during deploy | The sudoers rule is missing. Re-run `setup.sh --only php` or `laravel-new-site` for that PHP version |
| `Host key verification failed` on deploy | As the deploy user, run `ssh -T git@github.com` once and verify the fingerprint against your Git host's documentation |
| Deploy says `another deploy of this site is running` | A deploy is still running, or crashed while holding `.deploy.lock`. The lock is released when the process exits |

## Security notes

- **Third-party PPA.** `ppa:ondrej/php` is maintained by Ondřej Surý, a long-time Debian PHP maintainer. It is widely used but not an official Ubuntu archive: you trust its maintainer with root on your server. Set `PHP_USE_PPA=no` and `PHP_VERSION=8.3` to use only Ubuntu packages. Unattended upgrades cover the Ubuntu security pocket only, so update PPA packages with `apt upgrade`.
- **Other external sources:** NodeSource (signed apt repository), the Composer installer (SHA-384 verified against `composer.github.io/installer.sig`), the Certbot snap, and the nvm install script (only with `NODE_METHOD=nvm`, pinned tag, not signature-checked).
- **No secrets in output or on command lines.** Database passwords and `APP_KEY` are created on the server from `/dev/urandom` and written to `shared/.env` (mode 0640). They are never printed and are sent to MySQL on stdin. Database root has no password: it uses socket authentication, so only the OS root user can use it.
- **Config files cannot run code.** `setup.conf`, `server.conf` and `deploy.conf` are parsed with a strict reader.
- **sudoers changes are validated** with `visudo -c` before they are installed. The deploy user's passwordless rights are limited to `systemctl reload phpX.Y-fpm`, unless you choose `DEPLOY_SUDO=nopasswd`.
- **SSH:** the drop-in is named `00-…` because sshd uses the first value it reads, so cloud-init's `50-cloud-init.conf` cannot turn passwords back on. Changing the SSH port is deliberately not automated.
- **Review before running.** You are giving a script root on a server. Read it, and run `--dry-run` first.

## Testing

```bash
bash tests/run.sh
```

The suite runs without root and works on any OS with Bash 4.4+ (Linux, macOS with a newer Bash, Git Bash). It covers:

- `bash -n` on every script, plus `shellcheck` when installed
- the config parser and validation rules
- the helper functions: validators, template rendering, atomic writes, SHA-384 verification and release pruning
- **snapshot tests** of the `--dry-run` output of `setup.sh`, `laravel-new-site` and `laravel-deploy`
- the SSH lockout guard: the real hardening step runs with stubbed system commands and must never write the sshd drop-in unless every check passes
- the database hardening: a `test` database is dropped only while it is empty, so re-runs keep your data

These tests do not provision a real server: system commands are stubbed or shown as a `--dry-run` plan.

CI also provisions a real machine: on GitHub's `ubuntu-24.04` runner (after removing the MySQL server and Composer the runner image ships with), it runs `setup.sh` as root with a test config (PHP 8.4 from the PPA, MySQL, Redis, Node.js 24 from NodeSource, Supervisor, Certbot, UFW, fail2ban). It then checks that nginx, php8.4-fpm, mysql, redis-server, supervisor, fail2ban and unattended-upgrades are active, that `nginx -t` and `php-fpm8.4 -t` pass, that MySQL root uses socket authentication, that UFW is active and that the default server drops unknown hosts. It runs `setup.sh` a second time and creates a site with `laravel-new-site --db --queue --scheduler`.

What CI does not cover: the runner is not a fresh VPS (it is a prepared VM image), SSH hardening stays postponed there because no key login as the deploy user ever happens, and MariaDB, `NODE_METHOD=nvm`, `laravel-new-site --ssl` and `laravel-deploy` are not run against a real machine. Try a new version on a throwaway VPS before using it on a server you care about.

After an intended change to the plan, update the snapshots with `UPDATE_SNAPSHOTS=1 bash tests/run.sh` and review the diff.

## FAQ

### Is this Laravel server setup script free?

Yes. It is open source under the MIT licence, with no control panel, agent or subscription; it is plain Bash that you can read before running.

### Which Ubuntu versions does it support?

Ubuntu 24.04 LTS on x86_64 or arm64. Other systems stop at the preflight check unless you set `ALLOW_UNSUPPORTED_OS=yes`, and `--dry-run` still shows the plan on them with a warning.

### Can it lock me out of SSH?

It is built not to. Root login and password authentication are disabled only after the deploy user has logged in with a key, and the new sshd settings are tested with `sshd -t` and `sshd -T` before sshd is reloaded; otherwise sshd is left unchanged.

### Which PHP versions can I use?

PHP 8.2 or newer from the ondrej/php PPA (8.4 by default), or Ubuntu's own PHP 8.3 with `PHP_USE_PPA=no`.

### Is it safe to run the script again?

Yes. Every step checks the current state first, config files are only rewritten when their content changes and services are only restarted when something changed.

### Can I host several Laravel sites on one server?

Yes. Run `laravel-new-site` once per domain; each site gets its own Nginx server block and, optionally, its own database and user, PHP-FPM pool, queue workers, scheduler entry and Let's Encrypt certificate.

## License

[MIT](LICENSE) © 2026 Muhammad Asim Saleem. More projects at [asimsaleem.dev](https://www.asimsaleem.dev).
