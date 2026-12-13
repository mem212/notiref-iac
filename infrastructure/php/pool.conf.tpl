; PHP-FPM pool for the __ENV__ API - its own Linux user, socket, temp dir and file-system jail.
[notiref-__DIR__]
user = __USER__
group = __USER__

; Only Nginx (www-data) can connect to this socket.
listen = /run/php/notiref-__DIR__.sock
listen.owner = www-data
listen.group = www-data
listen.mode = 0660

pm = __PM__
pm.max_children = __MAX_CHILDREN__
pm.start_servers = 2
pm.min_spare_servers = 1
pm.max_spare_servers = 3
pm.process_idle_timeout = 60s
pm.max_requests = 1000
request_terminate_timeout = 60s

chdir = /
clear_env = yes
catch_workers_output = yes
decorate_workers_output = no
security.limit_extensions = .php

; The pool can only read its own environment and its own temp directory.
php_admin_value[open_basedir] = /var/www/__DIR__/:/var/lib/notiref/tmp/__DIR__/
php_admin_value[sys_temp_dir] = /var/lib/notiref/tmp/__DIR__
php_admin_value[upload_tmp_dir] = /var/lib/notiref/tmp/__DIR__
php_admin_value[memory_limit] = __MEMORY_LIMIT__
php_admin_flag[display_errors] = off
php_admin_flag[log_errors] = on
php_admin_value[disable_functions] = exec,passthru,shell_exec,system,popen,proc_open,pcntl_exec
