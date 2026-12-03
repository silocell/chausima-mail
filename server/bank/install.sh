#!/usr/bin/env bash
# Launchpad Bank: Pounds in savings and shares, credit card, loans, credit score (bank.sql + the profile function).
# NOT ready to switch on until the Shop page has the Bank screens (see HANDOFF). Keeps backups; safe to re-run.
#   Run:  sudo bash install.sh
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SB=/home/opc/supabase; F=$SB/volumes/functions/profile
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
docker exec -i supabase-db psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -q < "$HERE/bank.sql" && echo "bank tables and functions ready"
B=$F/index.ts.before-bank-$(date +%Y%m%d%H%M%S); cp $F/index.ts $B; echo "old function kept as $B"
install -m 644 "$HERE/profile.ts" $F/index.ts
( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || docker restart supabase-edge-functions >/dev/null ) && echo "functions restarted"
sleep 8
c=$(curl -s -o /dev/null -w '%{http_code}' -X POST https://hehs-live.duckdns.org/functions/v1/profile -H 'content-type: application/json' -d '{"action":"get"}')
echo "profile without signing in -> $c (want 401)"
case "$c" in 401|403) echo "Done.";; *) echo "Putting the old one back"; cp $B $F/index.ts; ( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || docker restart supabase-edge-functions >/dev/null ); exit 1;; esac
