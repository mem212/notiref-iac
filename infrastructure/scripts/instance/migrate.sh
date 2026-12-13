#!/usr/bin/env bash
# Safe Laravel migration run: verified backup first, then "migrate --force" as the app user.
#
#   sudo /opt/notiref/bin/migrate.sh <production|development> [release-dir]   (default: current)
#
# NOTE: notiref-api does not use Laravel migrations - the schema belongs to notiref-db and the
# application role cannot create tables in schema "notiref". This script is for applications
# that do; change the schema through notiref-db otherwise.
source "$(dirname "$0")/lib.sh"
require_root
env_resolve "${1:-}"
rel=${2:-$(readlink -f "$APP_DIR/current")}
[[ -f "$rel/artisan" ]] || die "no Laravel release at $rel"

log "$ENV_NAME: backup before migrating"
"$NOTIREF_HOME/bin/backup-db.sh" "$ENV_NAME" || die "backup failed - migration not run"

as_app() { runuser -u "$APP_USER" -- env HOME="$APP_HOME" "$@"; }
as_app php "$rel/artisan" migrate:status --no-interaction || true
as_app php "$rel/artisan" migrate --force --no-interaction
log "$ENV_NAME: migrations applied"
