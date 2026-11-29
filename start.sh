#!/bin/sh
set -eu
umask 077
# Существующий том пары 6 также получает закрытые права при обновлении.
chmod 700 /data
for f in /data/soc.sqlite /data/soc.sqlite-journal /data/soc.sqlite-wal /data/soc.sqlite-shm; do
    if [ -f "$f" ]; then chmod 600 "$f"; fi
done
exec "$@"
