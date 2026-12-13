#!/usr/bin/env bash
# Loads the notiref-db schema (and optional seed files) into an EMPTY environment database.
# The DDL gives every object to "notiref_role"; here that role name is replaced by the
# environment's own user, so production and development objects have different owners.
#
#   sudo /opt/notiref/bin/db-load-schema.sh <production|development> <ddl.sql> [seed.sql ...]
#   sudo /opt/notiref/bin/db-load-schema.sh <production|development> --is-empty   prints EMPTY or NOT_EMPTY
#   (files may be local paths or s3://<backup bucket>/deploy/schema/... URIs)
source "$(dirname "$0")/lib.sh"
require_root
env_resolve "${1:-}"; shift || true
[[ $# -ge 1 ]] || die "usage: db-load-schema.sh <env> <ddl.sql> [seed.sql ...] | --is-empty"

work=$(mktemp -d); chmod 0755 "$work"
trap 'rm -rf "$work"' EXIT

existing=$(runuser -u postgres -- psql -X -At -d "$DB_NAME" \
  -c "SELECT count(*) FROM pg_tables WHERE schemaname = 'notiref'")
if [[ "$1" == --is-empty ]]; then
  if [[ "$existing" == 0 ]]; then echo EMPTY; else echo NOT_EMPTY; fi
  exit 0
fi
[[ "$existing" == 0 ]] || die "$DB_NAME already has $existing tables in schema notiref - refusing to load over them"

i=0
for src in "$@"; do
  i=$((i + 1)); f="$work/$i.sql"
  if [[ "$src" == s3://* ]]; then aws s3 cp --only-show-errors "$src" "$f"; else cp "$src" "$f"; fi
  sed -i -E "s/\"notiref_role\"/\"$DB_USER\"/g; s/\bnotiref_role\b/$DB_USER/g" "$f"
  chmod 0644 "$f"
  log "loading $(basename "$src") into $DB_NAME"
  runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 --single-transaction -d "$DB_NAME" -f "$f" >/dev/null
done
log "schema loaded into $DB_NAME (owner $DB_USER)"
