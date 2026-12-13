#!/usr/bin/env bash
# Stores the Cloudflare Origin CA certificate and its private key in Parameter Store
# (<prefix>/SSL/ORIGIN_CERT and <prefix>/SSL/ORIGIN_KEY, SecureString), then installs them on
# the instance. Checks that the key matches the certificate. Prints only subject/expiry.
#
#   scripts/local/put-origin-cert.sh <origin-cert.pem> <origin-key.pem> [--no-apply]
# Delete the local key file afterwards (it must never be committed).
source "$(dirname "$0")/common.sh"
cert=${1:-} key=${2:-}
[[ -f "$cert" && -f "$key" ]] || die "usage: put-origin-cert.sh <cert.pem> <key.pem>"
openssl x509 -noout -in "$cert" >/dev/null 2>&1 || die "$cert is not a PEM certificate"
[[ "$(openssl x509 -noout -pubkey -in "$cert" | openssl sha256)" == "$(openssl pkey -pubout -in "$key" 2>/dev/null | openssl sha256)" ]] ||
  die "the private key does not match the certificate"
openssl x509 -noout -subject -enddate -ext subjectAltName -in "$cert" 2>/dev/null || openssl x509 -noout -subject -enddate -in "$cert"
put_secure "$SSM_PREFIX/SSL/ORIGIN_CERT" "$cert" true
put_secure "$SSM_PREFIX/SSL/ORIGIN_KEY" "$key" true
log "certificate and key stored in Parameter Store"
if [[ "${3:-}" != --no-apply ]]; then
  run_on_instance "/opt/notiref/bin/provision.sh >/root/provision.out 2>&1; rc=\$?; tail -n 20 /root/provision.out; exit \$rc"
fi
