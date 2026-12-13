#!/usr/bin/env bash
# Nightly PostgreSQL backup to S3 (timer notiref-backup). E-mails the admin if it fails.
# S3 keeps the dumps for BackupRetentionDays (lifecycle rule), then deletes them.
#
#   sudo /opt/notiref/bin/backup-db.sh <production|development|all>
# Objects: s3://<bucket>/backups/<env>/<db>-<timestamp>.dump (SHA-256 in the object metadata)
source "$(dirname "$0")/lib.sh"
require_root

work=/var/lib/postgresql/notiref-backup
install -d -m 0700 -o postgres -g postgres "$work"
trap 'rm -f "$work"/*.dump' EXIT

backup_env() {
  env_resolve "$1"
  local dump key sha
  dump=$work/$DB_NAME-$(date -u +%Y%m%dT%H%M%SZ).dump
  key=backups/$ENV_NAME/$(basename "$dump")
  # Runs inside "if": errexit is off here, so every step checks its own result.
  runuser -u postgres -- pg_dump -Fc -Z 6 -d "$DB_NAME" -f "$dump" || return 1
  runuser -u postgres -- pg_restore --list "$dump" >/dev/null || { log "dump unreadable"; return 1; }
  sha=$(sha256sum "$dump" | cut -d' ' -f1) || return 1
  aws s3 cp --only-show-errors "$dump" "s3://$BACKUP_BUCKET/$key" --metadata "sha256=$sha" || return 1
  log "$ENV_NAME backup: s3://$BACKUP_BUCKET/$key ($(du -h "$dump" | cut -f1))"
  rm -f "$dump"
}

run() {
  backup_env "$1" && return 0
  notify "$1 backup FAILED" "The $1 database backup failed. See /var/log/notiref/notiref.log on the server."
  return 1
}

rc=0
case "${1:-}" in
  all) run production || rc=1; run development || rc=1 ;;
  production | development) run "$1" || rc=1 ;;
  *) die "usage: backup-db.sh <production|development|all>" ;;
esac
exit $rc
