# Managed by laravel-new-site for {{DOMAIN}}.
# Certbot adds the HTTPS server block to this file; re-running
# laravel-new-site leaves an existing file alone (use --force to regenerate).

server {
    listen 80;
    listen [::]:80;
    server_name {{SERVER_NAMES}};

    root {{SITE_DIR}}/current/public;
    index index.php;
    charset utf-8;

    access_log /var/log/nginx/{{DOMAIN}}.access.log;
    error_log /var/log/nginx/{{DOMAIN}}.error.log;

    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-Content-Type-Options "nosniff" always;
    add_header Referrer-Policy "strict-origin-when-cross-origin" always;

    location / {
        try_files $uri $uri/ /index.php?$query_string;
    }

    location = /favicon.ico { access_log off; log_not_found off; }
    location = /robots.txt  { access_log off; log_not_found off; }

    error_page 404 /index.php;

    # Only the front controller is executed. $realpath_root resolves the
    # `current` symlink, so each request uses one release consistently.
    location ~ ^/index\.php(/|$) {
        fastcgi_pass unix:{{PHP_SOCKET}};
        fastcgi_param SCRIPT_FILENAME $realpath_root$fastcgi_script_name;
        include fastcgi_params;
        fastcgi_hide_header X-Powered-By;
        fastcgi_buffer_size 32k;
        fastcgi_buffers 16 16k;
    }

    # Other .php files are neither executed nor served as text.
    location ~ \.php$ {
        return 404;
    }

    # Hashed Vite assets can be cached for a year.
    location /build/ {
        add_header X-Frame-Options "SAMEORIGIN" always;
        add_header X-Content-Type-Options "nosniff" always;
        add_header Referrer-Policy "strict-origin-when-cross-origin" always;
        add_header Cache-Control "public, max-age=31536000, immutable" always;
        access_log off;
        try_files $uri =404;
    }

    location ~ /\.(?!well-known).* {
        deny all;
    }
}
