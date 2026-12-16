# shellcheck shell=bash
# MySQL or MariaDB (with the equivalent of mysql_secure_installation) and Redis.

# db_packages ENGINE: "server-package service-name conflicting-package".
db_packages() {
    case "$1" in
        mysql) printf '%s' "mysql-server mysql mariadb-server" ;;
        mariadb) printf '%s' "mariadb-server mariadb mysql-server" ;;
        *) return 1 ;;
    esac
}

# mysql_root SQL...: run SQL as the database root user over the local socket.
# On Ubuntu, root authenticates with the OS account (auth_socket /
# unix_socket), so no password is stored or passed anywhere. SQL goes through
# stdin, never the command line.
mysql_root() {
    if is_dry_run; then
        info "[dry-run] mysql (as root via socket): $1"
        return 0
    fi
    printf '%s\n' "$@" | mysql --protocol=socket --user=root --batch
}

# drop_empty_test_database: remove the sample `test` database that some
# MySQL/MariaDB packages create, but only while it is still empty (no tables,
# views, routines or events). A `test` database that holds anything is kept,
# so running setup.sh again never deletes data.
drop_empty_test_database() {
    local state exists objects
    if is_dry_run; then
        info "[dry-run] mysql: drop the database 'test' only if it exists and is empty"
        return 0
    fi
    state=$(printf '%s\n' "SELECT (SELECT COUNT(*) FROM information_schema.schemata WHERE schema_name='test'), (SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='test') + (SELECT COUNT(*) FROM information_schema.routines WHERE routine_schema='test') + (SELECT COUNT(*) FROM information_schema.events WHERE event_schema='test');" |
        mysql --protocol=socket --user=root --batch --skip-column-names)
    read -r exists objects <<<"$state"
    [[ "${exists:-0}" == 1 ]] || return 0
    if [[ "${objects:-}" == 0 ]]; then
        mysql_root "DROP DATABASE test;"
        info "dropped the empty sample database 'test'"
    else
        warn "kept the database 'test': it is not empty (${objects:-?} objects)"
    fi
}

# Same result as answering "yes" to every mysql_secure_installation question
# that applies to Ubuntu's packages (root already uses socket auth), except
# that a `test` database with anything in it is kept. Written with DROP USER
# so it works on MySQL and MariaDB alike. Safe to run again.
secure_database() {
    local remote_roots
    mysql_root \
        "DROP USER IF EXISTS ''@'localhost';" \
        "DROP USER IF EXISTS ''@'$(hostname)';" \
        "DELETE FROM mysql.db WHERE User='' AND (Db='test' OR Db='test\\_%');"
    drop_empty_test_database
    if is_dry_run; then
        info "[dry-run] mysql: drop any root account that is not limited to localhost"
    else
        remote_roots=$(printf '%s\n' "SELECT CONCAT('DROP USER ', QUOTE(User), '@', QUOTE(Host), ';') FROM mysql.user WHERE User='root' AND Host NOT IN ('localhost', '127.0.0.1', '::1');" |
            mysql --protocol=socket --user=root --batch --skip-column-names)
        if [[ -n "$remote_roots" ]]; then
            mysql_root "$remote_roots"
        fi
    fi
    mysql_root "FLUSH PRIVILEGES;"
}

step_database() {
    step "Database ($DB_ENGINE)"
    if [[ "$DB_ENGINE" == none ]]; then
        info "DB_ENGINE=none, skipping"
        return 0
    fi
    local pkg service conflict conf_file
    read -r pkg service conflict <<<"$(db_packages "$DB_ENGINE")"

    if probe pkg_installed "$conflict"; then
        die "$conflict is installed but DB_ENGINE=$DB_ENGINE; remove it first or change DB_ENGINE"
    fi
    apt_install "$pkg"

    # Listen on localhost only. Ubuntu already defaults to this; the file
    # makes it explicit and survives package config changes.
    if [[ "$DB_ENGINE" == mysql ]]; then
        conf_file=/etc/mysql/mysql.conf.d/zz-laravel-server.cnf
        write_file "$conf_file" 0644 root:root <<'CNF'
# Managed by ubuntu-laravel-server-setup
[mysqld]
bind-address = 127.0.0.1
mysqlx-bind-address = 127.0.0.1
character-set-server = utf8mb4
collation-server = utf8mb4_unicode_ci
CNF
    else
        conf_file=/etc/mysql/mariadb.conf.d/99-laravel-server.cnf
        write_file "$conf_file" 0644 root:root <<'CNF'
# Managed by ubuntu-laravel-server-setup
[mysqld]
bind-address = 127.0.0.1
character-set-server = utf8mb4
collation-server = utf8mb4_unicode_ci
CNF
    fi
    local changed=$FILE_CHANGED

    run systemctl enable --now "$service"
    if [[ "$changed" == 1 ]]; then
        run systemctl restart "$service"
    fi
    secure_database
    note "Create a database and user per site with: laravel-new-site <domain> --db"
}

step_redis() {
    step "Redis"
    if [[ "$INSTALL_REDIS" != yes ]]; then
        info "INSTALL_REDIS=no, skipping"
        return 0
    fi
    # Ubuntu's redis.conf binds to 127.0.0.1 and ::1 with protected-mode on.
    apt_install redis-server
    run systemctl enable --now redis-server
}
