#!/usr/bin/env bash
# Atomic release of the Laravel API for one environment.
#
#   sudo /opt/notiref/bin/deploy-app.sh <production|development> <artifact> [--migrate] [--allow-high] [--revision <id>]
#   With --revision, nothing happens when that revision is already live (safe to re-run).
#
# <artifact>: .tar.gz of the application (local path or s3://<backup bucket>/deploy/releases/...).
#   Built by scripts/local/release.sh from a Git commit. If it already contains vendor/ (a CI
#   artifact), Composer is not run; compiled front-end assets, if any, are simply part of it.
#
# Steps: extract into releases/<timestamp> -> composer install (no dev) -> composer audit
# (rejects critical advisories) -> SBOM -> link shared .env/storage -> artisan optimize ->
# [backup + migrate] -> lock permissions -> switch the "current" symlink atomically ->
# reload PHP-FPM -> smoke test /up -> automatic rollback if the smoke test fails.
source "$(dirname "$0")/lib.sh"
require_root

env_resolve "${1:-}"
artifact=${2:-}
[[ -n "$artifact" ]] || die "usage: deploy-app.sh <env> <artifact.tar.gz|s3://...> [--migrate] [--allow-high]"
shift 2
migrate=0 allow_high=0 revision=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --migrate) migrate=1; shift ;;
    --allow-high) allow_high=1; shift ;;
    --revision) revision=$2; shift 2 ;;
    *) die "unknown option $1" ;;
  esac
done
if [[ -n "$revision" && -f "$APP_DIR/current/REVISION" && "$(cat "$APP_DIR/current/REVISION")" == "$revision" ]]; then
  log "$ENV_NAME: revision $revision is already live - nothing to do"
  exit 0
fi

exec 8>"/run/lock/notiref-deploy-$ENV_DIR.lock"
flock -n 8 || die "a deployment of $ENV_NAME is already running"

[[ -f "$APP_DIR/shared/.env" ]] || die "$APP_DIR/shared/.env missing: the web app deployment (GitHub Actions) must write it first"

ts=$(date -u +%Y%m%d%H%M%S)
rel=$APP_DIR/releases/$ts
as_app() { runuser -u "$APP_USER" -- env HOME="$APP_HOME" COMPOSER_HOME="$APP_HOME/.composer" "$@"; }
fail() {
  log "deployment of $ENV_NAME failed: $*"
  rm -rf "$rel"
  notify "$ENV_NAME deployment failed" "$*"
  exit 1
}

# ---- fetch and extract
tarball=$(mktemp /tmp/notiref-release.XXXXXX)
trap 'rm -f "$tarball"' EXIT
if [[ "$artifact" == s3://* ]]; then
  aws s3 cp --only-show-errors "$artifact" "$tarball"
  expected=$(aws s3api head-object --bucket "$(echo "$artifact" | cut -d/ -f3)" \
    --key "$(echo "$artifact" | cut -d/ -f4-)" --query 'Metadata.sha256' --output text 2>/dev/null || true)
  if [[ -n "$expected" && "$expected" != None ]]; then
    [[ "$(sha256sum "$tarball" | cut -d' ' -f1)" == "$expected" ]] || die "artifact checksum mismatch"
  fi
else
  cp "$artifact" "$tarball"
fi
install -d -m 0750 -o "$APP_USER" -g "$APP_USER" "$rel"
tar -xzf "$tarball" -C "$rel" --no-same-owner --no-same-permissions || fail "cannot extract $artifact"
chown -R "$APP_USER:$APP_USER" "$rel"
[[ -f "$rel/artisan" && -f "$rel/composer.json" ]] || fail "artifact is not a Laravel application"
[[ -f "$rel/composer.lock" ]] || fail "composer.lock missing: dependencies must be pinned"
[[ -z "$revision" ]] || echo "$revision" >"$rel/REVISION"
log "$ENV_NAME: release $ts extracted from $artifact"

# ---- shared .env and storage (never part of a release)
rm -rf "$rel/storage" "$rel/.env"
ln -s "$APP_DIR/shared/storage" "$rel/storage"
ln -s "$APP_DIR/shared/.env" "$rel/.env"

# ---- dependencies
if [[ -d "$rel/vendor" ]]; then
  log "vendor/ present in the artifact: Composer install skipped"
else
  out=$(as_app composer install --working-dir="$rel" --no-dev --prefer-dist --optimize-autoloader \
    --no-interaction --no-progress 2>&1) || fail "composer install failed: $(tail -n 5 <<<"$out")"
fi

# ---- vulnerability gate
audit=$(as_app composer audit --working-dir="$rel" --no-dev --locked --format=json --no-interaction 2>/dev/null || true)
[[ -n "$audit" ]] || fail "composer audit produced no result"
count() { echo "$audit" | jq --arg s "$1" '[.advisories | if type == "object" then .[] else empty end | .[] | select((.severity // "unknown") == $s)] | length'; }
critical=$(count critical); high=$(count high)
abandoned=$(echo "$audit" | jq '(.abandoned // {}) | length')
log "$ENV_NAME composer audit: critical=$critical high=$high abandoned=$abandoned"
for sev in $COMPOSER_AUDIT_FAIL_ON; do
  [[ "$(count "$sev")" == 0 ]] || fail "composer audit found $sev advisories - fix them before deploying"
done
if ((high > 0 && allow_high == 0)); then
  fail "composer audit found $high high-severity advisories: review them, then deploy again with --allow-high"
fi
((abandoned == 0)) || warn "abandoned packages: $(echo "$audit" | jq -r '.abandoned | keys | join(", ")')"

# ---- SBOM (CycloneDX, from composer.lock)
sbom=$APP_DIR/releases/$ts.sbom.json
jq --arg ts "$(date -u +%FT%TZ)" --arg env "$ENV_NAME" --arg rel "$ts" '{
  bomFormat: "CycloneDX", specVersion: "1.5", version: 1,
  metadata: { timestamp: $ts, component: { type: "application", name: "notiref-api", version: $rel },
              properties: [ { name: "environment", value: $env } ] },
  components: [ .packages[] | {
    type: "library", name: .name, version: .version,
    purl: ("pkg:composer/" + .name + "@" + .version),
    licenses: [ (.license // [])[] | { license: { name: . } } ] } ] }' "$rel/composer.lock" >"$sbom" ||
  fail "SBOM generation failed"

# ---- Laravel caches (config, routes, events, views)
# view:cache (part of optimize) needs resources/views, which an API-only app may not ship.
[[ -d "$rel/resources/views" ]] || install -d -o "$APP_USER" -g "$APP_USER" "$rel/resources/views"
out=$(as_app php "$rel/artisan" optimize --no-interaction 2>&1) || fail "php artisan optimize failed: $(tail -n 5 <<<"$out")"

# ---- migrations (optional: the NotiRef schema is owned by notiref-db)
if ((migrate)); then
  "$NOTIREF_HOME/bin/migrate.sh" "$ENV_NAME" "$rel" || fail "migration failed"
fi

# ---- permissions: root owns the code, the app user can only read it
chown -R "root:$APP_USER" "$rel"
chown -h "root:$APP_USER" "$rel/storage" "$rel/.env"
find "$rel" -type d -exec chmod 0750 {} +
find "$rel" -type f -exec chmod 0640 {} +
chmod 0750 "$rel/artisan"
setfacl -m u:www-data:x "$rel"
[[ -d "$rel/public" ]] && setfacl -R -m u:www-data:rX "$rel/public"

# ---- switch
previous=$(readlink -f "$APP_DIR/current" 2>/dev/null || true)
ln -sfn "$rel" "$APP_DIR/current.new"
mv -Tf "$APP_DIR/current.new" "$APP_DIR/current"
reload_php_fpm

ok=0
for _ in 1 2 3 4 5; do
  if app_healthy "$ENV_NAME"; then ok=1; break; fi
  sleep 2
done
if ((ok == 0)); then
  if [[ -n "$previous" && -d "$previous" ]]; then
    ln -sfn "$previous" "$APP_DIR/current.new" && mv -Tf "$APP_DIR/current.new" "$APP_DIR/current"
    reload_php_fpm
    notify "$ENV_NAME deployment rolled back" "release $ts failed its health check; back on $(basename "$previous")"
    die "release $ts failed the health check - rolled back to $(basename "$previous")"
  fi
  notify "$ENV_NAME deployment unhealthy" "release $ts failed its health check and there is no previous release"
  die "release $ts failed the health check (no previous release to roll back to)"
fi

# ---- keep the newest releases only
current=$(readlink -f "$APP_DIR/current")
find "$APP_DIR/releases" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -r | tail -n +"$((RELEASES_TO_KEEP + 1))" |
  while read -r old; do
    [[ "$APP_DIR/releases/$old" == "$current" ]] && continue
    rm -rf "${APP_DIR:?}/releases/$old" "${APP_DIR:?}/releases/$old.sbom.json"
  done

log "$ENV_NAME: release $ts is live (https://$DOMAIN)"
