#!/usr/bin/env bash
# Rewards: the main admin account, and the school account while its admin switch is on (since 11 Dec 2026, at
# Shiv's request). Gifts over 1,000,000 need the secret admin password; every change is logged in public.reward_log.
#   Run:  sudo bash install.sh
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SB=/home/opc/supabase; F=$SB/volumes/functions/givepoints
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
echo "== backup"; B=$F/index.ts.before-rewards-fix-$(date +%Y%m%d%H%M%S); cp $F/index.ts $B; echo "old function kept as $B"
echo "== log table"
docker exec -i supabase-db psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -q < "$HERE/reward_log.sql" && echo "reward_log ready"
echo "== function"
install -m 644 "$HERE/index.ts" $F/index.ts
( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || docker restart supabase-edge-functions >/dev/null ) && echo "functions restarted"
sleep 8
c=$(curl -s -o /dev/null -w '%{http_code}' -X POST https://hehs-live.duckdns.org/functions/v1/givepoints -H 'content-type: application/json' -d '{}')
echo "givepoints without signing in -> $c (want 401)"
if [ "$c" != 401 ]; then echo "Something's wrong - putting the old one back"; cp $B $F/index.ts; docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1; exit 1; fi
echo "Done. To undo: sudo cp $B $F/index.ts && cd $SB && sudo docker compose up -d --force-recreate --no-deps functions"
