#!/usr/bin/env bash
# Validates the PHP-FPM configuration, then reloads it gracefully (clears OPcache).
#   sudo /opt/notiref/bin/php-fpm-reload.sh [--restart]
source "$(dirname "$0")/lib.sh"
require_root
if [[ "${1:-}" == --restart ]]; then
  "php-fpm${PHP_VERSION}" -t || die "PHP-FPM configuration is invalid - not restarted"
  systemctl restart "$PHP_FPM_SERVICE"
  log "PHP-FPM restarted"
else
  reload_php_fpm
  log "PHP-FPM reloaded"
fi
