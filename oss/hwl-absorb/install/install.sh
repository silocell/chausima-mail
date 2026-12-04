#!/usr/bin/env bash
# HWL Absorb installer for any Postgres / Supabase. Safe to run again; changes none of your tables.
#   DATABASE_URL=postgres://... install/install.sh
#   or ABSORB_PSQL="docker exec -i supabase-db psql -U supabase_admin -d postgres" install/install.sh
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
P=${ABSORB_PSQL:-psql "${DATABASE_URL:-}"}
q() { $P -X -q -v ON_ERROR_STOP=1 "$@"; }

# The absorb schema must never be reachable through the website API (PostgREST).
exposed=$(q -Atc "select coalesce((select string_agg(c, ',') from pg_roles r, unnest(r.rolconfig) c where r.rolname = 'authenticator' and c like 'pgrst.db_schemas=%'), '')" || true)
if echo "$exposed" | grep -q absorb; then echo "STOP: 'absorb' is in your API's exposed schemas ($exposed). Take it out first."; exit 1; fi

q < "$ROOT/sql/absorb.sql" >/dev/null
echo "absorb: installed ($(grep -m1 -o 'v[0-9.]*' "$ROOT/sql/absorb.sql"))"

# The command
if [ -w /usr/local/bin ]; then
  install -m 755 "$ROOT/cli/absorb" /usr/local/lib/absorb-cli 2>/dev/null || cp "$ROOT/cli/absorb" /usr/local/lib/absorb-cli
  printf '#!/bin/sh\nABSORB_PSQL=%q exec /usr/local/lib/absorb-cli "$@"\n' "$P" > /usr/local/bin/absorb; chmod 755 /usr/local/bin/absorb
  echo "absorb: command ready (absorb help)"
else echo "absorb: run the command as $ROOT/cli/absorb (with ABSORB_PSQL or DATABASE_URL set)"; fi

# The watcher, every minute: systemd if we can, else pg_cron
if [ "$(id -u)" = 0 ] && command -v systemctl >/dev/null; then
  cat > /etc/systemd/system/hwl-absorb-watch.service <<U
[Unit]
Description=HWL Absorb watcher
[Service]
Type=oneshot
ExecStart=/usr/local/bin/absorb watch
U
  cat > /etc/systemd/system/hwl-absorb-watch.timer <<'U'
[Unit]
Description=HWL Absorb watcher, every minute
[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
AccuracySec=10s
[Install]
WantedBy=timers.target
U
  systemctl daemon-reload; systemctl enable --now hwl-absorb-watch.timer >/dev/null 2>&1
  echo "absorb: watcher $(systemctl is-active hwl-absorb-watch.timer)"
elif q -Atc "select 1 from pg_extension where extname = 'pg_cron'" | grep -q 1; then
  q -c "select cron.unschedule('absorb-watch') where exists (select 1 from cron.job where jobname = 'absorb-watch')" >/dev/null
  q -c "select cron.schedule('absorb-watch', '* * * * *', 'select absorb.watch()')" >/dev/null
  echo "absorb: watcher scheduled with pg_cron"
else
  echo "absorb: no watcher yet - run 'select absorb.watch()' every minute (cron, pg_cron, or a scheduled job)"
fi

# Auto-ban (0.3): the banner puts bans into the firewall every 15 s (root + systemd only)
if [ "$(id -u)" = 0 ] && command -v systemctl >/dev/null; then
  install -m 755 "$ROOT/cli/absorb-banner" /usr/local/lib/absorb-banner
  printf '#!/bin/sh\nABSORB_PSQL=%q exec /usr/local/lib/absorb-banner "$@"\n' "$P" > /usr/local/bin/absorb-banner; chmod 755 /usr/local/bin/absorb-banner
  cat > /etc/systemd/system/hwl-absorb-banner.service <<U
[Unit]
Description=HWL Absorb banner (puts bans into the firewall)
[Service]
Type=oneshot
ExecStart=/usr/local/bin/absorb-banner
U
  cat > /etc/systemd/system/hwl-absorb-banner.timer <<'U'
[Unit]
Description=HWL Absorb banner, every 15 seconds
[Timer]
OnBootSec=90s
OnUnitActiveSec=15s
AccuracySec=2s
[Install]
WantedBy=timers.target
U
  systemctl daemon-reload; systemctl enable --now hwl-absorb-banner.timer >/dev/null 2>&1
  echo "absorb: banner $(systemctl is-active hwl-absorb-banner.timer) (firewall: $(firewall-cmd --state 2>/dev/null | grep -q running && echo firewalld || (command -v nft >/dev/null && echo nftables || echo none)))"
else
  echo "absorb: auto-ban records bans; to block them in a firewall, run cli/absorb-banner as root every 15 s"
fi

echo; echo "== doctor (worst first)"
q -P pager=off -c "select level, problem, thing from absorb.doctor() order by 1, 3"
