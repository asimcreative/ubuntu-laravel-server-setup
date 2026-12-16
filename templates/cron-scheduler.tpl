# Managed by laravel-new-site: Laravel scheduler for {{DOMAIN}}.
SHELL=/bin/sh
* * * * * {{DEPLOY_USER}} [ -f {{SITE_DIR}}/current/artisan ] && cd {{SITE_DIR}}/current && umask 002 && {{PHP_BIN}} artisan schedule:run >> /dev/null 2>&1
