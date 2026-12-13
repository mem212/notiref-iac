#!/usr/bin/env bash
# Switches an environment back to an earlier release (default: the one before the current).
#
#   sudo /opt/notiref/bin/rollback-app.sh <production|development> [release-timestamp]
#   sudo /opt/notiref/bin/rollback-app.sh <env> --list
# Database changes are NOT rolled back: restore a backup with restore-db.sh if needed.
source "$(dirname "$0")/lib.sh"
require_root
env_resolve "${1:-}"

current=$(basename "$(readlink -f "$APP_DIR/current" 2>/dev/null)" 2>/dev/null || true)
mapfile -t releases < <(find "$APP_DIR/releases" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -r)

if [[ "${2:-}" == --list ]]; then
  for r in "${releases[@]}"; do [[ "$r" == "$current" ]] && echo "$r  (current)" || echo "$r"; done
  exit 0
fi

target=${2:-}
if [[ -z "$target" ]]; then
  for r in "${releases[@]}"; do
    if [[ "$r" < "$current" ]]; then target=$r; break; fi
  done
fi
[[ -n "$target" && -d "$APP_DIR/releases/$target" ]] || die "no release to roll back to (see --list)"

exec 8>"/run/lock/notiref-deploy-$ENV_DIR.lock"
flock -n 8 || die "a deployment of $ENV_NAME is running"

ln -sfn "$APP_DIR/releases/$target" "$APP_DIR/current.new"
mv -Tf "$APP_DIR/current.new" "$APP_DIR/current"
reload_php_fpm
sleep 1
app_healthy "$ENV_NAME" || die "$ENV_NAME is not healthy on release $target"
log "$ENV_NAME rolled back from $current to $target"
