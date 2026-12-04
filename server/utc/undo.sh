#!/usr/bin/env bash
# Puts HEH-Live back on UK time (undoes install.sh) from the copies it saved.
set -e
SB=/home/opc/supabase; F=$SB/volumes/functions; B=/root/utc-backup
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
[ -s $B/database.sql ] && docker exec -i supabase-db psql -U supabase_admin -d postgres -X -q -v ON_ERROR_STOP=1 < $B/database.sql && echo "database back on UK time"
find $F -name '*.before-utc' | while read -r f; do cp -p "$f" "${f%.before-utc}"; echo "put back ${f#$F/}"; done
( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || true )
for d in /usr/local/lib/hwl-admin/agent.py /usr/local/lib/hwl-emergency/emergency.py; do [ -f $d.before-utc ] && cp -p $d.before-utc $d; done
systemctl restart hwl-admin hwl-emergency 2>/dev/null || true
echo "Timetable: re-run search/sleep.sh and search/yacy-schedule.sh from a commit before the UTC change to put the timers back on UK time."
