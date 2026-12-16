; Managed by laravel-new-site: queue workers for {{DOMAIN}}.
; Until the first deploy creates current/artisan the wrapper waits, so the
; program does not end up in Supervisor's FATAL state.
[program:{{PROGRAM}}]
process_name=%(program_name)s_%(process_num)02d
command=/bin/sh -c 'until [ -f {{SITE_DIR}}/current/artisan ]; do sleep 10; done; exec {{PHP_BIN}} {{SITE_DIR}}/current/artisan queue:work --sleep=3 --tries=3 --max-time=3600'
directory={{SITE_DIR}}
user={{DEPLOY_USER}}
umask=002
numprocs={{WORKERS}}
autostart=true
autorestart=true
stopasgroup=true
killasgroup=true
stopwaitsecs=3600
redirect_stderr=true
stdout_logfile={{SITE_DIR}}/shared/storage/logs/worker.log
stdout_logfile_maxbytes=10MB
stdout_logfile_backups=5
