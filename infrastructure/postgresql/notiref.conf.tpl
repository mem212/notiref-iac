# /etc/postgresql/__PG_VERSION__/main/conf.d/notiref.conf - managed by NotiRef provisioning.
# Values come from /opt/notiref/config/notiref.conf.
listen_addresses = 'localhost'
port = 5432
max_connections = __PG_MAX_CONNECTIONS__
password_encryption = scram-sha-256

shared_buffers = __PG_SHARED_BUFFERS__
effective_cache_size = __PG_EFFECTIVE_CACHE_SIZE__
work_mem = __PG_WORK_MEM__
maintenance_work_mem = __PG_MAINTENANCE_WORK_MEM__
shared_preload_libraries = 'pg_stat_statements'

random_page_cost = 1.1
effective_io_concurrency = 200
checkpoint_completion_target = 0.9
min_wal_size = 80MB
max_wal_size = 1GB
wal_compression = on
idle_in_transaction_session_timeout = 300s

# Logging (file /var/log/postgresql/postgresql-__PG_VERSION__-main.log, rotated by logrotate).
log_line_prefix = '%m [%p] %q%u@%d '
log_min_duration_statement = __PG_LOG_MIN_DURATION_MS__
log_lock_waits = on
log_temp_files = 10MB
log_autovacuum_min_duration = 10s
log_connections = off
log_disconnections = off
# Never write query parameter values (personal data, password hashes) to the logs.
log_parameter_max_length = 0
log_parameter_max_length_on_error = 0
