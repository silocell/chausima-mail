#!/usr/bin/env bash
# READ-ONLY snapshot of HEH-Live for Claude: server code, database layout (no rows, no pupils' data)
# and status. Changes nothing. Leaves out .env files, keys, the admin code, the recovery passphrase and
# the emergency page's address, then blanks anything that looks like a key or token, and checks again.
#   Run:  sudo bash snapshot.sh      ->  /home/opc/hwl-snapshot.tgz
set -u
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
SB=/home/opc/supabase; D=/tmp/hwl-snapshot; rm -rf $D; mkdir -p $D/functions $D/db $D/status
q() { docker exec -i supabase-db psql -U supabase_admin -d postgres -X -q -P pager=off "$@" 2>&1; }

# 1. Every edge function's code (+ backups like index.ts.before-bank-*), never .env files
( cd $SB/volumes/functions && find . -type f \( -name '*.ts' -o -name '*.js' -o -name '*.mjs' -o -name '*.json' -o -name '*.ts.*' -o -name '*.sql' \) \
    ! -name '*.env*' ! -iname '*secret*' ! -iname '*key*' -size -3M -print0 | xargs -0 -I{} cp --parents {} $D/functions/ )

# 2. Server code folders in /home/opc (scripts, SQL, shop-build) - code files only
for d in /home/opc/*/; do
  n=$(basename "$d"); case "$n" in supabase|su|k|hwlbug|.*) continue;; esac
  mkdir -p "$D/home-$n"
  ( cd "$d" && find . -maxdepth 4 -type f \( -name '*.sh' -o -name '*.sql' -o -name '*.ts' -o -name '*.mjs' -o -name '*.js' -o -name '*.py' -o -name '*.md' -o -name 'catalog.json' -o -name 'package.json' \) \
      ! -path '*/node_modules/*' ! -name '*.env*' ! -iname '*secret*' ! -iname '*key*' -size -3M -print0 | xargs -0 -I{} cp --parents {} "$D/home-$n/" 2>/dev/null ) || true
done 2>/dev/null
ls -la /home/opc > $D/status/home-opc-files.txt
find / -xdev \( -path /proc -o -path /sys -o -path '/var/lib/docker' -o -path '/mnt/launchpad-data/storage' \) -prune -o -name gen.mjs -print 2>/dev/null > $D/status/where-is-gen.mjs.txt
find / -xdev \( -path /proc -o -path /sys -o -path '/var/lib/docker' \) -prune -o -type d -name 'shop-build' -print 2>/dev/null >> $D/status/where-is-gen.mjs.txt

# 3. Database layout: tables, columns, policies, functions (no rows)
docker exec supabase-db pg_dump -U supabase_admin -d postgres --schema-only -n public -n absorb > $D/db/schema.sql 2>$D/db/schema.err
q -c "select relname as table, n_live_tup as rows_about from pg_stat_user_tables where schemaname='public' order by 1" > $D/db/table-sizes.txt
q -c "select * from absorb.doctor() order by 1, 3" > $D/db/absorb-doctor.txt
q -c "select score, count(*) from public.bank group by 1 order by 1" > $D/db/bank-scores.txt
q -c "select kind, status, count(*), sum(amount) from public.bank_bills group by 1,2" >> $D/db/bank-scores.txt

# 4. Status
{
  echo "== date"; date; uptime
  echo "== containers"; docker ps -a --format '{{.Names}}: {{.Status}}'
  echo "== services"; systemctl is-active hwl-admin hwl-emergency caddy docker hwl-sleep.timer hwl-absorb-watch.timer hwl-reader 2>&1
  echo "== timers"; systemctl list-timers --all --no-pager | head -40
  echo "== sleep"; /usr/local/bin/hwl-sleep status 2>&1
  echo "== admin code / passphrase (status only)"; /usr/local/bin/hwl-admin-pin --status 2>&1; /usr/local/bin/hwl-admin-pin --admins 2>&1
  echo "== disk"; df -h / /mnt/launchpad-data; free -h
  echo "== ssh key expiry"; awk '{for(i=1;i<=NF;i++) if($i ~ /expiry-time/) print $i, $NF}' /home/opc/.ssh/authorized_keys
  echo "== web addresses (Caddy site names only)"; grep -E '^[^ #].*\{' /etc/caddy/Caddyfile | grep -v hwl-emergency
  echo "== function folders"; ls -la $SB/volumes/functions
  echo "== profile function backups"; ls -la $SB/volumes/functions/profile
} > $D/status/status.txt 2>&1
for c in supabase-edge-functions supabase-auth stalwart cryptpad; do docker logs --tail 60 $c > $D/status/log-$c.txt 2>&1; done

# 5. Blank anything that looks like a secret, then check nothing is left
find $D -type f -print0 | xargs -0 sed -i -E \
  -e 's/sk-ant-[A-Za-z0-9_-]{10,}/[KEY REMOVED]/g' -e 's/gsk_[A-Za-z0-9]{10,}/[KEY REMOVED]/g' -e 's/AIza[0-9A-Za-z_-]{20,}/[KEY REMOVED]/g' \
  -e 's/(sk|pk|rk)_(live|test)_[A-Za-z0-9]{10,}/[KEY REMOVED]/g' -e 's/gh[pousr]_[A-Za-z0-9]{20,}/[KEY REMOVED]/g' \
  -e 's/eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}/[TOKEN REMOVED]/g' \
  -e 's/-----BEGIN [A-Z ]*PRIVATE KEY-----/[PRIVATE KEY REMOVED]/g' \
  -e 's#(hwl-emergency/)[A-Za-z0-9_-]{16,}#\1[SECRET ADDRESS REMOVED]#g' \
  -e 's/((password|passwd|secret|token|api_?key)[\"'"'"' ]*[:=][ \"'"'"']*)[^\"'"'"' ,;)]{6,}/\1[REMOVED]/Ig'
LEFT=$(grep -rlE 'sk-ant-|gsk_[A-Za-z0-9]{10}|PRIVATE KEY-----|AIza[0-9A-Za-z_-]{20}' $D 2>/dev/null)
if [ -n "$LEFT" ]; then echo "STOP: something that looks like a key is still in: $LEFT"; rm -rf $D; exit 1; fi

tar czf /home/opc/hwl-snapshot.tgz -C /tmp hwl-snapshot && chown opc:opc /home/opc/hwl-snapshot.tgz && rm -rf $D
echo "SNAPSHOT READY: $(du -h /home/opc/hwl-snapshot.tgz | cut -f1)"
