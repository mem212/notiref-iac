#!/usr/bin/env bash
# Prints the status of Nginx, PHP-FPM, PostgreSQL and (once deployed) both APIs and the admin app.
#
#   sudo /opt/notiref/bin/health-check.sh
source "$(dirname "$0")/lib.sh"
require_root

rc=0
show() { printf '%-16s %s\n' "$1" "$2"; }
check() {
  if "${@:2}" >/dev/null 2>&1; then show "$1" OK; else show "$1" FAIL; rc=1; fi
}

check nginx systemctl is-active --quiet nginx
check php-fpm systemctl is-active --quiet "$PHP_FPM_SERVICE"
check postgresql runuser -u postgres -- pg_isready -q -h 127.0.0.1 -p 5432
for e in production development admin admin-dev; do
  env_resolve "$e"
  name=api-$e; [[ $e == admin* ]] && name="$e"
  if [[ -L "$APP_DIR/current" ]]; then check "$name" app_healthy "$e"; else show "$name" "not deployed yet"; fi
done
exit $rc
