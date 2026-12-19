#!/usr/bin/env bash
# Shared helpers for the NotiRef host scripts (installed in /opt/notiref/bin). Source it, do not run it.
# shellcheck disable=SC2034  # variables set here are used by the scripts that source this file

set -euo pipefail
umask 027

NOTIREF_HOME=/opt/notiref
export PATH=/snap/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export DEBIAN_FRONTEND=noninteractive
# SSM Run Command and systemd start scripts without HOME; Composer, gpg and others need it.
export HOME=${HOME:-/root}

# The AWS CLI is a snap: AppArmor (snap-confine) refuses to hand it a file opened by the shell,
# so "aws ... >file" silently writes 0 bytes. Pass its output through a pipe, which is allowed.
aws() { command aws "$@" | cat; }

# shellcheck source=../../config/notiref.conf
source "$NOTIREF_HOME/config/notiref.conf"
if [[ -f /etc/notiref/stack.env ]]; then
  # shellcheck disable=SC1091
  source /etc/notiref/stack.env
fi
AWS_REGION=${AWS_REGION:-$(cat /etc/notiref/region 2>/dev/null || echo us-east-1)}
export AWS_REGION AWS_DEFAULT_REGION=$AWS_REGION
SSM_PARAMETER_PREFIX=${SSM_PARAMETER_PREFIX:-/NOTIREF}
PHP_FPM_SERVICE="php${PHP_VERSION}-fpm"
NOTIREF_LOG=/var/log/notiref/notiref.log

log() {
  local line
  line="$(date -u +%FT%TZ) [$(basename "$0")] $*"
  echo "$line" >&2
  if [[ -d /var/log/notiref ]]; then echo "$line" >>"$NOTIREF_LOG"; fi
}
warn() { log "WARNING: $*"; }
die() { log "ERROR: $*"; exit 1; }

require_root() { [[ $EUID -eq 0 ]] || die "run as root (sudo)"; }

# Sets ENV_NAME, ENV_UPPER, ENV_DIR, APP_DIR, APP_USER, DB_NAME, DB_USER, DOMAIN for an environment.
env_resolve() {
  case "${1:-}" in
    production | prod)
      ENV_NAME=production ENV_UPPER=PRODUCTION ENV_DIR=prod
      DB_NAME=notiref DB_USER=notiref_user DOMAIN=${PRODUCTION_API_DOMAIN:-}
      ;;
    development | dev)
      ENV_NAME=development ENV_UPPER=DEVELOPMENT ENV_DIR=dev
      DB_NAME=notiref_dev DB_USER=notiref_user_dev DOMAIN=${DEVELOPMENT_API_DOMAIN:-}
      ;;
    admin)
      # Admin app (notiref-admin): its own site, pool and Linux user; uses the production database.
      ENV_NAME=admin ENV_UPPER=ADMIN ENV_DIR=admin
      DB_NAME=notiref DB_USER=notiref_user DOMAIN=${ADMIN_DOMAIN:-}
      ;;
    admin-dev)
      # Admin app, development: uses the development database.
      ENV_NAME=admin-dev ENV_UPPER=ADMIN_DEV ENV_DIR=admin-dev
      DB_NAME=notiref_dev DB_USER=notiref_user_dev DOMAIN=${ADMIN_DEV_DOMAIN:-}
      ;;
    *) die "environment must be 'production', 'development', 'admin' or 'admin-dev' (got '${1:-}')" ;;
  esac
  APP_DIR=/var/www/$ENV_DIR
  APP_USER=notiref-$ENV_DIR
  APP_HOME=/var/lib/notiref/home/$APP_USER
}

# Prints a parameter value (decrypted). Returns 1 if it does not exist. Never logs the value.
ssm_get() {
  aws ssm get-parameter --name "$1" --with-decryption --query Parameter.Value --output text 2>/dev/null
}

# Re-reads the stack settings (SSM String parameter written by CloudFormation) into /etc/notiref/stack.env.
load_stack_config() {
  local name json
  name=$(cat /etc/notiref/stack-config-parameter 2>/dev/null || echo "$SSM_PARAMETER_PREFIX/STACK/CONFIG")
  json=$(aws ssm get-parameter --name "$name" --query Parameter.Value --output text) ||
    die "cannot read stack settings $name"
  install -d -m 0755 /etc/notiref
  echo "$json" | jq -r 'to_entries[] | "\(.key)=\(.value | @sh)"' >/etc/notiref/stack.env.new
  chmod 0644 /etc/notiref/stack.env.new
  mv /etc/notiref/stack.env.new /etc/notiref/stack.env
  # shellcheck disable=SC1091
  source /etc/notiref/stack.env
}

# Best-effort e-mail alert through the stack's SNS topic.
notify() {
  local subject=$1 message=$2
  log "ALERT: $subject - $message"
  [[ -n "${ALERT_TOPIC_ARN:-}" ]] || return 0
  aws sns publish --topic-arn "$ALERT_TOPIC_ARN" --subject "NotiRef: ${subject:0:90}" \
    --message "$message (host $(hostname), $(date -u +%FT%TZ))" >/dev/null 2>&1 ||
    warn "could not publish the alert to SNS"
}

# Copies $1 to $2 (mode $3, owner $4) only when the content differs. Sets CHANGED=1 if it did.
CHANGED=0
install_if_changed() {
  local src=$1 dst=$2 mode=${3:-0644} owner=${4:-root:root}
  if [[ -f "$dst" ]] && cmp -s "$src" "$dst"; then
    chmod "$mode" "$dst"; chown "$owner" "$dst"
    return 0
  fi
  install -D -m "$mode" -o "${owner%%:*}" -g "${owner##*:}" "$src" "$dst"
  CHANGED=1
  log "updated $dst"
}

# render_template <src> <dst> <mode> KEY=VALUE...  replaces __KEY__ placeholders, then install_if_changed.
render_template() {
  local src=$1 dst=$2 mode=$3; shift 3
  local tmp; tmp=$(mktemp)
  cp "$src" "$tmp"
  local kv key val
  for kv in "$@"; do
    key=${kv%%=*} val=${kv#*=}
    val=${val//\\/\\\\}; val=${val//&/\\&}; val=${val//|/\\|}
    sed -i "s|__${key}__|${val}|g" "$tmp"
  done
  if grep -q '__[A-Z_]*__' "$tmp"; then
    rm -f "$tmp"; die "unresolved placeholder in $src"
  fi
  install_if_changed "$tmp" "$dst" "$mode"
  rm -f "$tmp"
}

# Runs "php artisan optimize" in the current release of an environment, as the application user.
artisan_optimize() {
  env_resolve "$1"
  local rel; rel=$(readlink -f "$APP_DIR/current" 2>/dev/null || true)
  [[ -n "$rel" && -f "$rel/artisan" ]] || { warn "$ENV_NAME has no release yet"; return 0; }
  chown -R "$APP_USER:$APP_USER" "$rel/bootstrap/cache"
  runuser -u "$APP_USER" -- php "$rel/artisan" optimize --no-interaction >/dev/null
  chown -R "root:$APP_USER" "$rel/bootstrap/cache"
  find "$rel/bootstrap/cache" -type f -exec chmod 0640 {} +
}

reload_php_fpm() {
  "php-fpm${PHP_VERSION}" -t >/dev/null 2>&1 || die "PHP-FPM configuration test failed (php-fpm${PHP_VERSION} -t)"
  systemctl reload "$PHP_FPM_SERVICE"
}

# HTTP 200 from /up through Nginx -> PHP-FPM -> Laravel (loopback-only listener).
app_healthy() {
  env_resolve "$1"
  [[ -n "$DOMAIN" ]] || return 1
  curl -fsS -o /dev/null --max-time 10 -H "Host: $DOMAIN" http://127.0.0.1:8081/up
}
