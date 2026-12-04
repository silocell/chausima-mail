#!/usr/bin/env bash
# Moves HEH-Live's whole day/night cycle from UK time to UTC. Safe to re-run.
#   - database: every public function / column default that said Europe/London (day caps, Shop/Bank weeks, Suite charges...)
#   - edge functions: every .ts file under volumes/functions that said Europe/London, then the functions restart
#   - the night timetable (hwl-sleep) and YaCy's day/night timers, HWL Admin and the emergency page clocks
#   - the Chausima Mail web page (its sleep screen)
# Saves everything it changes first; undo.sh puts it all back. In winter UK time = UTC, so nothing
# behaves differently until British Summer Time starts (28 Mar 2027); after that it's 1 hour earlier on UK clocks.
#   Run:  sudo bash install.sh
set -e
HERE=$(cd "$(dirname "$0")" && pwd); S=$(dirname "$HERE"); SB=/home/opc/supabase; F=$SB/volumes/functions
B=/root/utc-backup; mkdir -p $B; chmod 700 $B
PSQL="docker exec -i supabase-db psql -U supabase_admin -d postgres -X -q -v ON_ERROR_STOP=1"
say() { echo "== $*"; }
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }

say "database"
echo "places still on UK time: $($PSQL -At < $HERE/count.sql)"
if [ ! -s $B/database.sql ]; then $PSQL -At < $HERE/backup.sql > $B/database.sql; echo "saved the old versions ($(grep -c . $B/database.sql) lines) to $B/database.sql"; fi
$PSQL < $HERE/migrate.sql 2>&1 | sed 's/^.*NOTICE: *//'
left=$($PSQL -At < $HERE/count.sql); echo "places still on UK time: $left (want 0)"

say "edge functions"
n=0
while IFS= read -r f; do
  [ -f "$f.before-utc" ] || cp -p "$f" "$f.before-utc"
  sed -i 's#Europe/London#UTC#g' "$f"; n=$((n+1)); echo "  ${f#$F/}"
done < <(grep -rl --include='*.ts' 'Europe/London' $F 2>/dev/null || true)
echo "$n file(s) switched"
if [ $n -gt 0 ]; then ( cd $SB && docker compose up -d --force-recreate --no-deps functions >/dev/null 2>&1 || docker restart supabase-edge-functions >/dev/null ) && echo "functions restarted"; fi

say "night timetable + YaCy timers"
bash $S/search/sleep.sh >/dev/null && echo "hwl-sleep on UTC"
bash $S/search/yacy-schedule.sh >/dev/null && echo "yacy timers on UTC"
systemctl list-timers 'hwl-sleep*' --no-pager 2>/dev/null | sed -n 2p | cut -c1-60

say "HWL Admin + emergency page clocks"
for p in /usr/local/lib/hwl-admin/agent.py:$S/hwl-admin/agent.py:hwl-admin /usr/local/lib/hwl-emergency/emergency.py:$S/emergency/emergency.py:hwl-emergency; do
  dst=${p%%:*}; rest=${p#*:}; src=${rest%%:*}; svc=${rest#*:}
  if [ -f "$dst" ]; then [ -f "$dst.before-utc" ] || cp -p "$dst" "$dst.before-utc"; install -m 700 "$src" "$dst"; systemctl restart $svc && echo "$svc: $(systemctl is-active $svc)"; fi
done

say "Chausima Mail web page"
bash $S/deploy.sh 2>&1 | tail -1

say "check"
echo "now (UTC): $(date -u '+%a %H:%M') - $(TZ=UTC /usr/local/bin/hwl-sleep now 2>/dev/null | cut -c1-80)"
echo "public health -> $(curl -s https://hehs-live.duckdns.org/hwl-admin/health | head -c 60)"
[ "$left" = 0 ] && echo "Done. Everything runs on UTC. To undo: sudo bash $HERE/undo.sh" || echo "Some database places are still on UK time - send Claude this output."
