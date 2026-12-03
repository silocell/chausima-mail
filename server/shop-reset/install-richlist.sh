#!/usr/bin/env bash
# Rich list: the owner is on it; test and deleted accounts are left out (no more "A player"). Only replaces the function if it's still exactly the
# copy this change was made from (so newer edits are never overwritten). Keeps a backup.   Run:  sudo bash install-richlist.sh
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SB=/home/opc/supabase; F=$SB/volumes/functions/profile
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
if [ "$(sha256sum $F/index.ts | cut -d' ' -f1)" != "4c720abae41d741295ad21f6ce50a0b54a904817bcd78d312d5f10cfbfde1b68" ]; then echo "The profile function has changed since the rich-list update - not touching it. Ask Claude for an updated version."; exit 1; fi
B=$F/index.ts.before-richlist-$(date +%Y%m%d%H%M%S); cp $F/index.ts $B; echo "old function kept as $B"
install -m 644 "$HERE/profile.ts" $F/index.ts
( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || docker restart supabase-edge-functions >/dev/null ) && echo "functions restarted"
sleep 8
c=$(curl -s -o /dev/null -w '%{http_code}' -X POST https://hehs-live.duckdns.org/functions/v1/profile -H 'content-type: application/json' -d '{"action":"get"}')
echo "profile without signing in -> $c (want 401)"
case "$c" in 401|403) echo "Done. The rich list updates within a minute.";; *) echo "Something's wrong - putting the old one back"; cp $B $F/index.ts; ( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || docker restart supabase-edge-functions >/dev/null ); exit 1;; esac
