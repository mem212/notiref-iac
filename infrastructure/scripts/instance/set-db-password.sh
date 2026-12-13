#!/usr/bin/env bash
# Sets an environment's database password. For the web app's deployment (it owns the password,
# kept in its GitHub secrets). The password is read from stdin: never on the command line,
# never logged (statement logging is off for this session).
#
#   printf '%s' "$DB_PASSWORD" | sudo /opt/notiref/bin/set-db-password.sh <production|development>
source "$(dirname "$0")/lib.sh"
require_root
env_resolve "${1:-}"
[[ ! -t 0 ]] || die "pipe the password on stdin"
NOTIREF_DB_PW=$(cat)
[[ ${#NOTIREF_DB_PW} -ge 16 ]] || die "password too short (16 characters minimum)"
export NOTIREF_DB_PW
runuser -u postgres -w NOTIREF_DB_PW -- psql -X -q -v ON_ERROR_STOP=1 -d postgres -v usr="$DB_USER" <<'SQL'
SET log_statement = 'none';
SET log_min_duration_statement = -1;
SET log_min_error_statement = 'panic';
\getenv pw NOTIREF_DB_PW
ALTER ROLE :"usr" PASSWORD :'pw';
\unset pw
SQL
unset NOTIREF_DB_PW
log "$ENV_NAME: password of $DB_USER updated"
