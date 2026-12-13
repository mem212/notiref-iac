#!/usr/bin/env bash
# Packages a committed version of the Laravel API, uploads it to S3 and deploys it.
#
#   scripts/local/release.sh <production|development> --repo <git checkout> [--subdir notiref-api]
#                            [--ref HEAD] [--migrate] [--allow-high]
#
# Only committed files are shipped (git archive): no .env, no vendor/, no local secrets.
# Composer runs on the instance (composer install --no-dev ...), then composer audit gates the release.
# A CI pipeline can instead upload its own artifact (with vendor/ and compiled assets) to
# s3://<bucket>/deploy/releases/<env>/ and call: run-on-instance.sh "/opt/notiref/bin/deploy-app.sh <env> s3://..."
source "$(dirname "$0")/common.sh"
env=${1:-}; env_upper "$env" >/dev/null; shift || true
repo="" subdir=notiref-api ref=HEAD extra=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo) repo=$2; shift 2 ;;
    --subdir) subdir=$2; shift 2 ;;
    --ref) ref=$2; shift 2 ;;
    --migrate | --allow-high) extra+=("$1"); shift ;;
    *) die "unknown option $1" ;;
  esac
done
[[ -d "$repo/.git" || -f "$repo/.git" ]] || die "--repo must point to a Git checkout"
sha=$(git -C "$repo" rev-parse --short=12 "$ref")
tree=$(git -C "$repo" rev-parse --short=12 "$ref:$subdir")   # changes only when the app folder changes
[[ "$env" != production ]] || git -C "$repo" diff --quiet "$ref" -- "$subdir" ||
  log "note: uncommitted changes in $subdir are NOT part of the release ($ref = $sha)"

bucket=$(stack_output BackupBucketName)
file=notiref-api-$tree.tar.gz
key=deploy/releases/$env/$file
if ! aws s3api head-object --bucket "$bucket" --key "$key" >/dev/null 2>&1; then
  out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
  git -C "$repo" archive --format=tar.gz -o "$out/$file" "$ref:$subdir"
  digest=$(openssl dgst -sha256 -r "$out/$file" | cut -d' ' -f1)
  aws s3 cp --only-show-errors "$out/$file" "s3://$bucket/$key" --metadata "sha256=$digest,commit=$sha"
  log "uploaded $file (commit $sha)"
fi
run_on_instance "/opt/notiref/bin/deploy-app.sh $env s3://$bucket/$key --revision $tree ${extra[*]:-}"
