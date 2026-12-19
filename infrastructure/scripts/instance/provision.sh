#!/usr/bin/env bash
# Configures the whole host. Idempotent: run it as often as you like (first boot, every
# deploy-stack.sh, after editing a config file). It never deletes data, never touches the
# applications' .env files (written by the web app's deployment), and never replaces an
# existing database or password it did not create.
#
#   sudo /opt/notiref/bin/provision.sh
source "$(dirname "$0")/lib.sh"
# apt must not restart running services (needrestart): a deploy never cuts the live sites.
# The nightly unattended upgrades still restart what needs it.
export NEEDRESTART_SUSPEND=1 DEBIAN_FRONTEND=noninteractive
require_root

exec 9>/run/lock/notiref-provision.lock
# On a new instance the boot script (UserData) and deploy-stack.sh both start a run: wait for the
# other one, then run again (every step is idempotent, so the second run is quick).
if ! flock -n 9; then
  log "another provisioning run is in progress (first boot?) - waiting for it to finish"
  flock -w 3000 9 || die "another provisioning run is still in progress after 50 minutes"
fi

install -d -m 0750 -o root -g adm /var/log/notiref
log "== provisioning start (bundle $(cat "$NOTIREF_HOME/BUNDLE_VERSION" 2>/dev/null || echo unknown))"

ensure_awscli() {
  for _ in $(seq 1 30); do
    command -v aws >/dev/null && return 0
    snap install aws-cli --classic >/dev/null 2>&1 || sleep 10
  done
  command -v aws >/dev/null || die "AWS CLI unavailable"
}

apt_install() {
  apt-get -o DPkg::Lock::Timeout=900 install -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
    --no-install-recommends "$@" >/dev/null
}

# ---------------------------------------------------------------- base system
base_system() {
  apt-get -o DPkg::Lock::Timeout=900 update -q >/dev/null
  apt_install ca-certificates curl gnupg jq acl unzip nftables gettext-base logrotate \
    unattended-upgrades update-notifier-common needrestart software-properties-common
  if [[ ! -f /var/lib/notiref/.first-upgrade-done ]]; then
    log "first run: applying all pending updates"
    apt-get -o DPkg::Lock::Timeout=900 -y -q -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold dist-upgrade >/dev/null
    install -d -m 0750 /var/lib/notiref
    touch /var/lib/notiref/.first-upgrade-done
  fi
  # Packages a single-purpose API server does not need (ignored if absent).
  local p purge=()
  for p in telnet ftp rsh-client nfs-common rpcbind modemmanager lxd-installer; do
    dpkg -s "$p" >/dev/null 2>&1 && purge+=("$p")
  done
  if ((${#purge[@]})); then apt-get -o DPkg::Lock::Timeout=900 purge -y -q "${purge[@]}" >/dev/null; log "removed: ${purge[*]}"; fi
}

security_baseline() {
  CHANGED=0
  install_if_changed "$NOTIREF_HOME/security/sysctl-notiref.conf" /etc/sysctl.d/99-notiref.conf
  ((CHANGED)) && sysctl --system >/dev/null

  render_template "$NOTIREF_HOME/systemd/notiref-imds-guard.service" \
    /etc/systemd/system/notiref-imds-guard.service 0644 "PHP_VERSION=$PHP_VERSION"
  systemctl daemon-reload
  systemctl enable notiref-imds-guard.service >/dev/null 2>&1
  systemctl restart notiref-imds-guard.service

  CHANGED=0
  install_if_changed "$NOTIREF_HOME/security/sshd-notiref.conf" /etc/ssh/sshd_config.d/10-notiref.conf
  if ((CHANGED)); then
    install -d -m 0755 /run/sshd   # Ubuntu 24.04 starts sshd on demand (ssh.socket)
    if sshd -t; then systemctl try-reload-or-restart ssh; else warn "sshd configuration invalid - not reloaded"; fi
  fi

  CHANGED=0
  install_if_changed "$NOTIREF_HOME/security/journald-notiref.conf" /etc/systemd/journald.conf.d/notiref.conf
  ((CHANGED)) && systemctl restart systemd-journald

  install_if_changed "$NOTIREF_HOME/security/20auto-upgrades" /etc/apt/apt.conf.d/20auto-upgrades
  render_template "$NOTIREF_HOME/security/52notiref-unattended-upgrades" \
    /etc/apt/apt.conf.d/52notiref-unattended-upgrades 0644 "AUTO_REBOOT_TIME=$AUTO_REBOOT_TIME"
  install_if_changed "$NOTIREF_HOME/security/logrotate-notiref" /etc/logrotate.d/notiref
  systemctl enable --now unattended-upgrades >/dev/null 2>&1 || true

  if ((SWAP_SIZE_MB > 0)) && [[ ! -f /swapfile ]]; then
    fallocate -l "${SWAP_SIZE_MB}M" /swapfile
    chmod 0600 /swapfile
    mkswap /swapfile >/dev/null
    grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >>/etc/fstab
    swapon /swapfile
    log "swap file of ${SWAP_SIZE_MB} MB enabled"
  fi
}

# ---------------------------------------------------------------- PostgreSQL
postgresql() {
  local key=/etc/apt/keyrings/apt.postgresql.org.asc fpr
  install -d -m 0755 /etc/apt/keyrings
  if [[ ! -f $key ]]; then
    curl -fsSL -o "$key.tmp" https://www.postgresql.org/media/keys/ACCC4CF8.asc
    fpr=$(gpg --show-keys --with-colons "$key.tmp" 2>/dev/null | awk -F: '/^fpr/ {print $10; exit}')
    [[ "$fpr" == "B97B0AFCAA1A47F044F244A07FCC7D46ACCC4CF8" ]] || { rm -f "$key.tmp"; die "PGDG key fingerprint mismatch"; }
    mv "$key.tmp" "$key"; chmod 0644 "$key"
  fi
  echo "deb [signed-by=$key] https://apt.postgresql.org/pub/repos/apt $(lsb_release -cs)-pgdg main" \
    >/etc/apt/sources.list.d/pgdg.list
  # We create the cluster ourselves (with our settings), not the package.
  install -d -m 0755 /etc/postgresql-common/createcluster.d
  echo "create_main_cluster = false" >/etc/postgresql-common/createcluster.d/notiref.conf
  apt-get -o DPkg::Lock::Timeout=900 update -q >/dev/null
  apt_install "postgresql-$PG_VERSION" "postgresql-client-$PG_VERSION" "postgresql-$PG_VERSION-pgvector"

  chown postgres:postgres /var/lib/postgresql
  if [[ ! -d "/etc/postgresql/$PG_VERSION/main" ]]; then
    log "creating PostgreSQL $PG_VERSION cluster 'main'"
    pg_createcluster "$PG_VERSION" main >/dev/null
  fi

  CHANGED=0
  render_template "$NOTIREF_HOME/postgresql/notiref.conf.tpl" "/etc/postgresql/$PG_VERSION/main/conf.d/notiref.conf" 0644 \
    "PG_VERSION=$PG_VERSION" "PG_MAX_CONNECTIONS=$PG_MAX_CONNECTIONS" "PG_SHARED_BUFFERS=$PG_SHARED_BUFFERS" \
    "PG_EFFECTIVE_CACHE_SIZE=$PG_EFFECTIVE_CACHE_SIZE" "PG_WORK_MEM=$PG_WORK_MEM" \
    "PG_MAINTENANCE_WORK_MEM=$PG_MAINTENANCE_WORK_MEM" "PG_LOG_MIN_DURATION_MS=$PG_LOG_MIN_DURATION_MS"
  install_if_changed "$NOTIREF_HOME/postgresql/pg_hba.conf" "/etc/postgresql/$PG_VERSION/main/pg_hba.conf" 0640 postgres:postgres
  install_if_changed "$NOTIREF_HOME/postgresql/logrotate-postgresql" /etc/logrotate.d/postgresql-common
  chown postgres:postgres "/etc/postgresql/$PG_VERSION/main/conf.d/notiref.conf"

  systemctl enable postgresql >/dev/null 2>&1
  if ((CHANGED)); then
    log "restarting PostgreSQL (configuration changed)"
    systemctl restart "postgresql@$PG_VERSION-main"
  else
    systemctl start "postgresql@$PG_VERSION-main"
  fi
  # Restart automatically if it ever dies.
  install -d -m 0755 "/etc/systemd/system/postgresql@.service.d"
  printf '[Service]\nRestart=on-failure\nRestartSec=5s\n' >"/etc/systemd/system/postgresql@.service.d/notiref.conf"
  systemctl daemon-reload
}

# ---------------------------------------------------------------- PHP + Composer
php_fpm() {
  if ! grep -rqs "ondrej/php" /etc/apt/sources.list.d/; then
    add-apt-repository -y -n ppa:ondrej/php >/dev/null
    apt-get -o DPkg::Lock::Timeout=900 update -q >/dev/null
  fi
  local v=$PHP_VERSION
  apt_install "php$v-fpm" "php$v-cli" "php$v-pgsql" "php$v-mbstring" "php$v-xml" "php$v-curl" \
    "php$v-zip" "php$v-intl" "php$v-bcmath" "php$v-opcache"

  CHANGED=0
  [[ -f "/etc/php/$v/fpm/pool.d/www.conf" ]] && mv "/etc/php/$v/fpm/pool.d/www.conf" "/etc/php/$v/fpm/pool.d/www.conf.disabled" && CHANGED=1
  install_if_changed "$NOTIREF_HOME/php/notiref.ini" "/etc/php/$v/fpm/conf.d/99-notiref.ini"
  install_if_changed "$NOTIREF_HOME/php/notiref.ini" "/etc/php/$v/cli/conf.d/99-notiref.ini"
  printf '[global]\n; let running requests finish on a reload\nprocess_control_timeout = 10s\n' >"/tmp/notiref-fpm-global.conf"
  install_if_changed /tmp/notiref-fpm-global.conf "/etc/php/$v/fpm/pool.d/00-notiref-global.conf"
  rm -f /tmp/notiref-fpm-global.conf
  local e
  for e in production development admin admin-dev; do
    env_resolve "$e"
    local max pm
    case $e in
      production) max=$FPM_PRODUCTION_MAX_CHILDREN pm=dynamic ;;
      development) max=$FPM_DEVELOPMENT_MAX_CHILDREN pm=ondemand ;;
      admin) max=${FPM_ADMIN_MAX_CHILDREN:-2} pm=ondemand ;;
      admin-dev) max=${FPM_ADMIN_DEV_MAX_CHILDREN:-1} pm=ondemand ;;
    esac
    render_template "$NOTIREF_HOME/php/pool.conf.tpl" "/etc/php/$v/fpm/pool.d/notiref-$ENV_DIR.conf" 0644 \
      "ENV=$ENV_UPPER" "DIR=$ENV_DIR" "USER=$APP_USER" "PM=$pm" "MAX_CHILDREN=$max" "MEMORY_LIMIT=$PHP_MEMORY_LIMIT"
  done
  systemctl enable "$PHP_FPM_SERVICE" >/dev/null 2>&1
  "php-fpm$v" -t >/dev/null 2>&1 || die "PHP-FPM configuration test failed"
  # Graceful reload (running requests may finish, up to process_control_timeout): adding or
  # changing a pool never cuts the other sites.
  if ! systemctl is-active --quiet "$PHP_FPM_SERVICE"; then systemctl start "$PHP_FPM_SERVICE"
  elif ((CHANGED)); then systemctl reload "$PHP_FPM_SERVICE"; fi
}

composer_install() {
  # Root only installs/updates the Composer binary; applications are built as their own users.
  export COMPOSER_HOME=/root/.config/composer COMPOSER_ALLOW_SUPERUSER=1
  if command -v composer >/dev/null; then
    composer self-update --stable --no-interaction --quiet 2>/dev/null || warn "composer self-update failed"
    return 0
  fi
  local tmp expected actual
  tmp=$(mktemp -d)
  expected=$(curl -fsSL https://composer.github.io/installer.sig)
  curl -fsSL -o "$tmp/composer-setup.php" https://getcomposer.org/installer
  actual=$(php -r "echo hash_file('sha384', '$tmp/composer-setup.php');")
  [[ -n "$expected" && "$expected" == "$actual" ]] || { rm -rf "$tmp"; die "Composer installer signature mismatch"; }
  php "$tmp/composer-setup.php" --quiet --install-dir=/usr/local/bin --filename=composer
  rm -rf "$tmp"
  log "Composer installed ($(composer --version 2>/dev/null | head -1))"
}

# ---------------------------------------------------------------- users and directories
app_layout() {
  install -d -m 0755 /var/www /var/lib/notiref /var/lib/notiref/home
  install -d -m 0711 /var/lib/notiref/tmp
  local e d
  for e in production development admin admin-dev; do
    env_resolve "$e"
    id "$APP_USER" >/dev/null 2>&1 ||
      useradd --system --user-group --home-dir "$APP_HOME" --create-home --shell /usr/sbin/nologin "$APP_USER"
    install -d -m 0700 -o "$APP_USER" -g "$APP_USER" "$APP_HOME" "/var/lib/notiref/tmp/$ENV_DIR"
    # Root owns the code; only this environment's group can read it. The other environment cannot enter.
    install -d -m 0750 -o root -g "$APP_USER" "$APP_DIR" "$APP_DIR/releases" "$APP_DIR/shared"
    for d in storage storage/app storage/app/private storage/app/public storage/framework \
      storage/framework/cache storage/framework/cache/data storage/framework/sessions \
      storage/framework/views storage/logs; do
      install -d -m 0750 -o "$APP_USER" -g "$APP_USER" "$APP_DIR/shared/$d"
    done
    # Nginx may only traverse to public/ (ACLs), never read .env or storage.
    setfacl -m u:www-data:x "$APP_DIR" "$APP_DIR/releases"
  done
}

# ---------------------------------------------------------------- TLS + Nginx
tls_certificate() {
  install -d -m 0700 /etc/nginx/ssl
  local cert key tmp
  if cert=$(ssm_get "$SSM_PARAMETER_PREFIX/SSL/ORIGIN_CERT") && key=$(ssm_get "$SSM_PARAMETER_PREFIX/SSL/ORIGIN_KEY"); then
    tmp=$(mktemp -d)
    (umask 077; printf '%s\n' "$cert" >"$tmp/cert.pem"; printf '%s\n' "$key" >"$tmp/key.pem")
    unset cert key
    openssl x509 -noout -in "$tmp/cert.pem" 2>/dev/null || { rm -rf "$tmp"; die "ORIGIN_CERT is not a valid PEM certificate"; }
    if [[ "$(openssl x509 -noout -pubkey -in "$tmp/cert.pem" | sha256sum)" != "$(openssl pkey -pubout -in "$tmp/key.pem" 2>/dev/null | sha256sum)" ]]; then
      rm -rf "$tmp"; die "ORIGIN_KEY does not match ORIGIN_CERT"
    fi
    install_if_changed "$tmp/cert.pem" /etc/nginx/ssl/notiref-origin.pem 0600
    install_if_changed "$tmp/key.pem" /etc/nginx/ssl/notiref-origin.key 0600
    rm -rf "$tmp"
  elif [[ ! -f /etc/nginx/ssl/notiref-origin.pem ]]; then
    warn "no Cloudflare Origin certificate in Parameter Store yet: using a temporary self-signed one (Cloudflare will answer 526 until it is installed)"
    (umask 077; openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj "/CN=notiref-temporary" \
      -keyout /etc/nginx/ssl/notiref-origin.key -out /etc/nginx/ssl/notiref-origin.pem 2>/dev/null)
  fi

  if [[ "$CLOUDFLARE_AOP" == on ]]; then
    curl -fsSL -o /etc/nginx/ssl/cloudflare-origin-pull-ca.pem.tmp \
      https://developers.cloudflare.com/ssl/static/authenticated_origin_pull_ca.pem
    openssl x509 -noout -in /etc/nginx/ssl/cloudflare-origin-pull-ca.pem.tmp || die "invalid Cloudflare origin-pull CA"
    mv /etc/nginx/ssl/cloudflare-origin-pull-ca.pem.tmp /etc/nginx/ssl/cloudflare-origin-pull-ca.pem
    chmod 0644 /etc/nginx/ssl/cloudflare-origin-pull-ca.pem
  fi
}

nginx_config() {
  apt_install nginx
  local stage backup e cidr
  stage=$(mktemp -d)
  # Cloudflare's official ranges, fetched on every run (the previous list is kept if the fetch fails).
  local ranges
  ranges=$(curl -fsS --max-time 20 https://www.cloudflare.com/ips-v4 https://www.cloudflare.com/ips-v6 |
    grep -E '^[0-9a-f.:]+/[0-9]+$' || true)
  if (($(echo "$ranges" | grep -c /) < 10)); then
    [[ -f /etc/nginx/notiref/cloudflare.conf ]] || die "cannot download the Cloudflare IP ranges"
    warn "cannot download the Cloudflare IP ranges - keeping the current list"
    cp /etc/nginx/notiref/cloudflare.conf "$stage/cloudflare.conf"
  else
  # shellcheck disable=SC2016  # literal Nginx variables
  {
    echo "# Cloudflare ranges (https://www.cloudflare.com/ips/), refreshed by provision.sh."
    for cidr in $ranges; do echo "set_real_ip_from $cidr;"; done
    echo 'geo $realip_remote_addr $notiref_from_cloudflare {'
    echo '    default 0;'
    echo '    127.0.0.1 1;'
    echo '    ::1 1;'
    for cidr in $ranges; do echo "    $cidr 1;"; done
    echo '}'
  } >"$stage/cloudflare.conf"
  fi
  echo "limit_req_zone \$binary_remote_addr zone=notiref_api:10m rate=${NGINX_RATE_PER_SECOND}r/s;" >"$stage/rate-limit.conf"
  if [[ "$CLOUDFLARE_AOP" == on ]]; then
    printf 'ssl_client_certificate /etc/nginx/ssl/cloudflare-origin-pull-ca.pem;\nssl_verify_client on;\n' >"$stage/origin-pull.conf"
  else
    echo "# Cloudflare Authenticated Origin Pulls disabled (CLOUDFLARE_AOP=off)" >"$stage/origin-pull.conf"
  fi

  backup=$(mktemp -d)
  cp -a /etc/nginx/. "$backup/"
  CHANGED=0
  install_if_changed "$NOTIREF_HOME/nginx/nginx.conf" /etc/nginx/nginx.conf
  install_if_changed "$NOTIREF_HOME/nginx/fastcgi-notiref.conf" /etc/nginx/notiref/fastcgi-notiref.conf
  install_if_changed "$NOTIREF_HOME/nginx/cors-prod.conf" /etc/nginx/notiref/cors-prod.conf
  install_if_changed "$NOTIREF_HOME/nginx/cors-dev.conf" /etc/nginx/notiref/cors-dev.conf
  install_if_changed "$NOTIREF_HOME/nginx/cors-production-origins.conf" /etc/nginx/notiref/cors-production-origins.conf
  install_if_changed "$NOTIREF_HOME/nginx/default.conf" /etc/nginx/notiref/sites/00-default.conf
  install_if_changed "$stage/cloudflare.conf" /etc/nginx/notiref/cloudflare.conf
  install_if_changed "$stage/rate-limit.conf" /etc/nginx/notiref/rate-limit.conf
  install_if_changed "$stage/origin-pull.conf" /etc/nginx/notiref/origin-pull.conf
  local tpl
  for e in production development admin admin-dev; do
    env_resolve "$e"
    [[ -n "$DOMAIN" ]] || die "no domain for $e in the stack settings"
    tpl=site.conf.tpl; [[ $e == admin* ]] && tpl=admin-site.conf.tpl
    render_template "$NOTIREF_HOME/nginx/$tpl" "/etc/nginx/notiref/sites/$ENV_DIR.conf" 0644 \
      "ENV=$ENV_UPPER" "DIR=$ENV_DIR" "DOMAIN=$DOMAIN" "BURST=$NGINX_RATE_BURST"
  done
  rm -f /etc/nginx/sites-enabled/default
  rm -rf "$stage"

  if ! nginx -t >/dev/null 2>&1; then
    nginx -t || true
    rm -rf /etc/nginx && mkdir /etc/nginx && cp -a "$backup/." /etc/nginx/
    rm -rf "$backup"
    die "Nginx configuration test failed - previous configuration restored"
  fi
  rm -rf "$backup"
  systemctl enable nginx >/dev/null 2>&1
  if systemctl is-active --quiet nginx; then systemctl reload nginx; else systemctl start nginx; fi
}

# ---------------------------------------------------------------- timers
timers() {
  install_if_changed "$NOTIREF_HOME/systemd/notiref-backup.service" /etc/systemd/system/notiref-backup.service
  render_template "$NOTIREF_HOME/systemd/notiref-backup.timer" /etc/systemd/system/notiref-backup.timer 0644 \
    "BACKUP_SCHEDULE=$BACKUP_SCHEDULE"
  systemctl daemon-reload
  systemctl enable --now notiref-backup.timer >/dev/null 2>&1
}

# ---------------------------------------------------------------- run
ensure_awscli
load_stack_config
base_system
security_baseline
postgresql
app_layout
php_fpm
composer_install
tls_certificate
nginx_config
"$NOTIREF_HOME/bin/postgres-init.sh" || die "database initialisation failed (see the error above)"
timers
log "== provisioning done"
