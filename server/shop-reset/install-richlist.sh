#!/usr/bin/env bash
# Puts the owner account on the rich list (profile function). Only replaces the function if it's still exactly the
# copy this change was made from (so newer edits are never overwritten). Keeps a backup.   Run:  sudo bash install-richlist.sh
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
SB=/home/opc/supabase; F=$SB/volumes/functions/profile
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
if [ "$(sha256sum $F/index.ts | cut -d' ' -f1)" != "5a00ae1b7c99b0dd21fdea4543664fc1c261f5e67aba206212362e1f02d80e3b" ]; then echo "The profile function has changed since 3 Dec 17:23 - not touching it. Ask Claude for an updated version."; exit 1; fi
B=$F/index.ts.before-richlist-$(date +%Y%m%d%H%M%S); cp $F/index.ts $B; echo "old function kept as $B"
install -m 644 "$HERE/profile.ts" $F/index.ts
( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || docker restart supabase-edge-functions >/dev/null ) && echo "functions restarted"
sleep 8
c=$(curl -s -o /dev/null -w '%{http_code}' -X POST https://hehs-live.duckdns.org/functions/v1/profile -H 'content-type: application/json' -d '{"action":"get"}')
echo "profile without signing in -> $c (want 401)"
case "$c" in 401|403) echo "Done. The rich list updates within a minute.";; *) echo "Something's wrong - putting the old one back"; cp $B $F/index.ts; ( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || docker restart supabase-edge-functions >/dev/null ); exit 1;; esac
