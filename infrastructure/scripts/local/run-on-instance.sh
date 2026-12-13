#!/usr/bin/env bash
# Runs a command on the instance as root through SSM Run Command (no SSH) and prints the output.
#
#   scripts/local/run-on-instance.sh "/opt/notiref/bin/health-check.sh"
#   scripts/local/run-on-instance.sh "/opt/notiref/bin/backup-db.sh production"
#   scripts/local/run-on-instance.sh "/opt/notiref/bin/rollback-app.sh production"
# Never put secrets in the command: Run Command history keeps it.
source "$(dirname "$0")/common.sh"
[[ $# -ge 1 ]] || die "usage: run-on-instance.sh \"<command>\""
run_on_instance "$*"
