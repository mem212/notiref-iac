# __ENV__ app: https://__DOMAIN__  ->  /var/www/__DIR__/current/public  ->  PHP-FPM pool notiref-__DIR__
# Same-origin web app (Laravel + Inertia): no CORS, built assets served by Nginx.
server {
    listen 443 ssl http2;
    listen [::]:443 ssl http2;
    server_name __DOMAIN__;

    root /var/www/__DIR__/current/public;
    index index.php;

    include /etc/nginx/notiref/origin-pull.conf;   # Cloudflare Authenticated Origin Pulls (optional)

    # Defense in depth behind the Security Group: only Cloudflare (or local checks) may connect.
    if ($notiref_from_cloudflare = 0) {
        return 444;
    }

    access_log /var/log/nginx/__DIR__-access.log notiref;
    error_log /var/log/nginx/__DIR__-error.log warn;

    location = / {
        return 302 /admin;
    }

    # Vite build output: file names carry a content hash.
    location /build/ {
        access_log off;
        expires 1y;
        add_header Cache-Control "public, immutable" always;
        try_files $uri =404;
    }

    location / {
        try_files $uri /index.php?$query_string;
    }

    location = /index.php {
        limit_req zone=notiref_api burst=__BURST__ nodelay;
        include /etc/nginx/notiref/fastcgi-notiref.conf;
        fastcgi_pass unix:/run/php/notiref-__DIR__.sock;
    }

    location ~ \.php$ { return 404; }
    location ~ /\.    { return 404; }
}

# Loopback-only endpoint for the health check and deployment smoke test.
server {
    listen 127.0.0.1:8081;
    server_name __DOMAIN__;
    access_log off;

    location = /up {
        root /var/www/__DIR__/current/public;
        include /etc/nginx/notiref/fastcgi-notiref.conf;
        fastcgi_pass unix:/run/php/notiref-__DIR__.sock;
    }
    location / { return 404; }
}
