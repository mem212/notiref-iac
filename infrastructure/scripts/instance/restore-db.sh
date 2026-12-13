#!/usr/bin/env bash
# Restores a backup from S3. Non-destructive by default.
#
#   restore-db.sh <env> <latest|s3-key> --check-only        download, verify checksum, test-restore, drop
#   restore-db.sh <env> <latest|s3-key>                     restore into a NEW database <db>_restore_<ts>
#   restore-db.sh <env> <latest|s3-key> --replace --yes     restore, then swap it in as the live database;
#                                                           the old one is kept as <db>_pre_restore_<ts>
# A backup can only be restored into its own environment (production data never goes to dev).
source "$(dirname "$0")/lib.sh"
require_root
env_resolve "${1:-}"
src=${2:-}
mode=${3:-new}
[[ -n "$src" ]] || die "usage: restore-db.sh <env> <latest|backups/<env>/...dump> [--check-only|--replace --yes]"
if [[ "$mode" == --replace && "${4:-}" != --yes ]]; then die "--replace needs --yes"; fi

if [[ "$src" == latest ]]; then
  src=$(aws s3api list-objects-v2 --bucket "$BACKUP_BUCKET" --prefix "backups/$ENV_NAME/" \
    --query "sort_by(Contents[?ends_with(Key, '.dump')], &LastModified)[-1].Key" --output text)
  [[ -n "$src" && "$src" != None ]] || die "no $ENV_NAME backup found"
fi
src=${src#s3://"$BACKUP_BUCKET"/}
[[ "$src" == backups/"$ENV_NAME"/* ]] || die "$src is not a $ENV_NAME backup - cross-environment restores are refused"

pg() { runuser -u postgres -- "$@"; }
work=/var/lib/postgresql/notiref-backup
install -d -m 0700 -o postgres -g postgres "$work"
dump=$work/restore-$(date -u +%s).dump
ts=$(date -u +%Y%m%d%H%M%S)
target=${DB_NAME}_restore_$ts
trap 'rm -f "$dump"' EXIT

log "downloading s3://$BACKUP_BUCKET/$src"
aws s3 cp --only-show-errors "s3://$BACKUP_BUCKET/$src" "$dump"
chown postgres:postgres "$dump"
expected=$(aws s3api head-object --bucket "$BACKUP_BUCKET" --key "$src" --query Metadata.sha256 --output text)
[[ "$(sha256sum "$dump" | cut -d' ' -f1)" == "$expected" ]] || die "checksum mismatch - backup corrupted"
pg pg_restore --list "$dump" >/dev/null || die "dump is not readable"
log "checksum OK ($expected)"

pg createdb -O "$DB_USER" "$target"
if ! pg pg_restore --exit-on-error -d "$target" "$dump"; then
  pg dropdb --if-exists "$target"
  die "restore failed - nothing was changed"
fi
tables=$(pg psql -X -At -d "$target" -c "SELECT count(*) FROM pg_tables WHERE schemaname NOT IN ('pg_catalog','information_schema')")
log "restored into $target ($tables tables)"

case "$mode" in
  --check-only)
    pg dropdb "$target"
    log "verification passed: $src"
    ;;
  new)
    pg psql -X -q -d postgres -c "REVOKE ALL ON DATABASE \"$target\" FROM PUBLIC"
    log "the live database is unchanged. Inspect $target, then either drop it or run with --replace --yes"
    ;;
  --replace)
    old=${DB_NAME}_pre_restore_$ts
    log "swapping $target in as $DB_NAME (the application gets connection errors for a few seconds)"
    pg psql -X -q -v ON_ERROR_STOP=1 -d postgres <<SQL
ALTER DATABASE "$DB_NAME" ALLOW_CONNECTIONS false;
SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$DB_NAME' AND pid <> pg_backend_pid();
ALTER DATABASE "$DB_NAME" RENAME TO "$old";
ALTER DATABASE "$target" RENAME TO "$DB_NAME";
REVOKE ALL ON DATABASE "$DB_NAME" FROM PUBLIC;
GRANT CONNECT, TEMPORARY ON DATABASE "$DB_NAME" TO "$DB_USER";
REVOKE ALL ON DATABASE "$old" FROM PUBLIC;
SQL
    reload_php_fpm
    app_healthy "$ENV_NAME" || warn "$ENV_NAME health check failed after the restore"
    log "restore done. Previous data kept in $old (drop it when satisfied: sudo -u postgres dropdb $old)"
    ;;
  *) die "unknown mode $mode" ;;
esac
