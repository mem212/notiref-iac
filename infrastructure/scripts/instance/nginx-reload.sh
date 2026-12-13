#!/usr/bin/env bash
# Validates the Nginx configuration, then reloads it (no dropped connections).
#   sudo /opt/notiref/bin/nginx-reload.sh
source "$(dirname "$0")/lib.sh"
require_root
nginx -t || die "Nginx configuration is invalid - not reloaded"
systemctl reload nginx
log "Nginx reloaded"
