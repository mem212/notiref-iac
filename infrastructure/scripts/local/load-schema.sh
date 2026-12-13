#!/usr/bin/env bash
# Loads the notiref-db schema (and seed files) into an EMPTY environment database.
#
#   scripts/local/load-schema.sh <production|development> <ddl.sql> [seed.sql ...]
# Example (development):
#   scripts/local/load-schema.sh development ../notiref-db/ddl/notiref-ddl.sql \
#       ../notiref-db/init-data/dev/notiref_init_data_dev.sql
source "$(dirname "$0")/common.sh"
env=${1:-}; env_upper "$env" >/dev/null; shift || true
[[ $# -ge 1 ]] || die "usage: load-schema.sh <env> <ddl.sql> [seed.sql ...]"
bucket=$(stack_output BackupBucketName)
stamp=$(date -u +%Y%m%d%H%M%S)
uris=()
for f in "$@"; do
  [[ -f "$f" ]] || die "$f not found"
  key=deploy/schema/$env/$stamp/$(basename "$f")
  aws s3 cp --only-show-errors "$f" "s3://$bucket/$key"
  uris+=("s3://$bucket/$key")
done
run_on_instance "/opt/notiref/bin/db-load-schema.sh $env ${uris[*]}"
