; Managed by laravel-new-site: dedicated PHP-FPM pool for {{DOMAIN}}.
[{{POOL}}]
user = {{POOL_USER}}
group = www-data

listen = {{SOCKET}}
listen.owner = www-data
listen.group = www-data
listen.mode = 0660

pm = dynamic
pm.max_children = 10
pm.start_servers = 2
pm.min_spare_servers = 1
pm.max_spare_servers = 4
pm.max_requests = 500

php_admin_value[error_log] = {{SITE_DIR}}/shared/storage/logs/php-fpm.log
php_admin_flag[log_errors] = on
