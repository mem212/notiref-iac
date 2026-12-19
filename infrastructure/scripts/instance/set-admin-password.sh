#!/usr/bin/env bash
# Sets the password of a user of the admin app (table notiref.users), as root on the server.
#
#   sudo /opt/notiref/bin/set-admin-password.sh <admin|admin-dev> <email>
#
# admin = production database (notiref), admin-dev = development database (notiref_dev).
# Asks for the password twice (hidden), or reads it from stdin when piped. The password is
# hashed here with bcrypt (cost 12, what Laravel uses): it never reaches a command line, a log
# or the database in clear text.
source "$(dirname "$0")/lib.sh"
require_root

case "${1:-}" in admin | admin-dev) ;; *) die "usage: set-admin-password.sh <admin|admin-dev> <email>" ;; esac
env_resolve "$1"
email=${2:-}
[[ "$email" == *@* ]] || die "usage: set-admin-password.sh <admin|admin-dev> <email>"

if [[ -t 0 ]]; then
  read -rs -p "New password for $email ($ENV_NAME): " NOTIREF_PW; echo
  read -rs -p "Again: " again; echo
  [[ "$NOTIREF_PW" == "$again" ]] || die "the two passwords differ"
  unset again
else
  NOTIREF_PW=$(cat)
fi
[[ ${#NOTIREF_PW} -ge 12 ]] || die "password too short (12 characters minimum)"

hash=$(printf '%s' "$NOTIREF_PW" |
  php -r 'echo password_hash(stream_get_contents(STDIN), PASSWORD_BCRYPT, ["cost" => 12]);')
unset NOTIREF_PW
[[ "$hash" == '$2y$'* ]] || die "could not hash the password"

id=$(runuser -u postgres -- psql -X -q -At -v ON_ERROR_STOP=1 -d "$DB_NAME" -v h="$hash" -v e="$email" <<'SQL'
SET log_statement = 'none'; SET log_min_duration_statement = -1;
UPDATE notiref.users SET password = :'h', updated_at = now() WHERE lower(email) = lower(:'e') RETURNING id;
SQL
)
unset hash
[[ -n "$id" ]] || die "no user $email in $DB_NAME"
log "$ENV_NAME: password of $email (user $id) updated in $DB_NAME"
