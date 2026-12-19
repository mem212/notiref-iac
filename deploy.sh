#!/usr/bin/env bash
# NotiRef - build the server with one command. Safe to run again at any time: every step
# skips what is already done, and nothing existing is deleted or overwritten.
#
#   ./deploy.sh
#
# Settings: infrastructure/parameters/production.params (set AdminEmail once).
# Needs: AWS CLI v2 with credentials for us-east-1, jq, openssl, curl.
#
#   1. Origin certificate   stored from secrets/origin.pem + secrets/origin-key.pem if present
#   2. AWS + server         SSH key, CloudFormation stack, then server configuration
#   3. Health check
# Result: Nginx serving srv / srv-dev, PostgreSQL with the two (empty) databases and their users.
# Everything the application uses (.env, APP_KEY, DB passwords) belongs to the web app and its
# GitHub secrets; the database schema to notiref-db.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")" && pwd)
L=$ROOT/infrastructure/scripts/local
# shellcheck source=infrastructure/scripts/local/common.sh
source "$L/common.sh"
cd "$ROOT"

step() { echo; echo "==== $*"; }
abs() { case "$1" in /*) echo "$1" ;; *) echo "$ROOT/$1" ;; esac; }

[[ -n "$(param AdminEmail)" || -n "${ADMIN_EMAIL:-}" ]] ||
  die "set AdminEmail in infrastructure/parameters/production.params"

step "1/3 Origin certificate"
cert=$(abs "$(param ORIGIN_CERT_FILE)"); key=$(abs "$(param ORIGIN_KEY_FILE)")
if [[ -f "$cert" && -f "$key" ]]; then
  stored=$(aws ssm get-parameter --name "$SSM_PREFIX/SSL/ORIGIN_CERT" --with-decryption \
    --query Parameter.Value --output text 2>/dev/null || true)
  if [[ "$stored" == "$(cat "$cert")" ]]; then
    log "certificate already stored"
  else
    "$L/put-origin-cert.sh" "$cert" "$key" --no-apply
    log "stored. You can now delete $key (it stays in Parameter Store)."
  fi
elif param_exists "$SSM_PREFIX/SSL/ORIGIN_CERT"; then
  log "certificate already stored"
else
  log "WARNING: no origin certificate yet - Cloudflare will answer 526 until you add $cert and $key and run ./deploy.sh again"
fi

step "2/3 AWS resources and server configuration"
"$L/deploy-stack.sh"

step "3/3 Health"
run_on_instance "/opt/notiref/bin/health-check.sh"

ip=$(stack_output Ec2ElasticIp); private_ip=$(stack_output Ec2PrivateIp)
cat <<MSG

Done. Run ./deploy.sh again whenever this repository or the settings change.

SSH (from the CloudShell VPC environment, see infrastructure/README.md "SSH"):
      ssh -i $(param Ec2KeyPair)-ssh.pem ubuntu@$private_ip

Cloudflare (manual, once):
  DNS:  A  srv      -> $ip   (Proxied)
        A  srv-dev  -> $ip   (Proxied)
        A  admin    -> $ip   (Proxied)
        A  admin-dev -> $ip  (Proxied)
  SSL/TLS: Full (strict) · Always Use HTTPS on · Minimum TLS 1.2
MSG
