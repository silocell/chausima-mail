#!/usr/bin/env bash
# Marks of a real Chausima email (11 Dec 2026):
#  1. Chausima Mail: mail that really comes from chausima.com (our mail server's own DKIM/SPF/DMARC check, the top
#     Authentication-Results line) gets the real logo and a blue Verified tick. Mail that only pretends to be from
#     chausima.com, or uses our name from another address, gets a red "Careful" warning and no quick replies.
#  2. Security phrase: people set a few words at chausima.com/account; every account email shows them
#     (the email designs come from chausima.com/email/, so they're already updated - the sign-in service is
#     restarted here so it picks them up straight away).
# Safe to re-run. Never touches the firewall.   Run:  sudo bash install.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE=$(cd "$(dirname "$0")" && pwd); SB=/home/opc/supabase; FN=$SB/volumes/functions/chausima-id
echo "== Chausima Mail page"
bash "$HERE/../deploy.sh"
echo; echo "== Chausima ID (security phrase)"
if [ -d $FN ]; then
  cp "$HERE/../chausima-id/chausima-id/index.ts" "$HERE/../chausima-id/chausima-id/names.ts" $FN/ && chmod 644 $FN/*.ts
  ( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || docker restart supabase-edge-functions >/dev/null ) && echo "updated"
else echo "Chausima ID isn't installed here - skipped"; fi
echo; echo "== sign-in service: fetch the new email designs"
docker restart supabase-auth >/dev/null && sleep 4 && docker ps --filter name=supabase-auth --format '{{.Names}}: {{.Status}}'
echo; echo "done"
