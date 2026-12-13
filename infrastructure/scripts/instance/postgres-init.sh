#!/usr/bin/env bash
# Creates (or brings up to date) the application roles and databases. Idempotent.
#   notiref      owned by notiref_user
#   notiref_dev  owned by notiref_user_dev
# The roles are created WITHOUT a password (nobody can log in yet). The password belongs to the
# web app: its deployment sets it with set-db-password.sh. This script never changes it.
#
#   sudo /opt/notiref/bin/postgres-init.sh [production|development]   (default: both)
source "$(dirname "$0")/lib.sh"
require_root

init_env() {
  env_resolve "$1"
  runuser -u postgres -- psql -X -q -v ON_ERROR_STOP=1 -d postgres \
    -v db="$DB_NAME" -v usr="$DB_USER" <<'SQL'
SELECT format('CREATE ROLE %I LOGIN', :'usr')
 WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'usr') \gexec
ALTER ROLE :"usr" WITH LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS
  CONNECTION LIMIT 25;
SELECT format('CREATE DATABASE %I OWNER %I ENCODING ''UTF8'' TEMPLATE template0', :'db', :'usr')
 WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'db') \gexec
-- Only its own user may connect (pg_hba.conf enforces the same rule).
REVOKE ALL ON DATABASE :"db" FROM PUBLIC;
GRANT CONNECT, TEMPORARY ON DATABASE :"db" TO :"usr";
\c :"db"
-- Extensions need a superuser: created here so the application role never needs one.
CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public;
CREATE EXTENSION IF NOT EXISTS vector WITH SCHEMA public;
CREATE EXTENSION IF NOT EXISTS pg_stat_statements WITH SCHEMA public;
REVOKE CREATE ON SCHEMA public FROM PUBLIC;
SQL
  log "$ENV_NAME: role $DB_USER and database $DB_NAME are in place"
}

rc=0
if [[ $# -gt 0 ]]; then
  init_env "$1" || rc=1
else
  init_env production || rc=1
  init_env development || rc=1
fi
exit $rc
