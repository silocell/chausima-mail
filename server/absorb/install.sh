#!/usr/bin/env bash
# HWL Absorb (website guard) installer. Safe to re-run.
# Installs the "absorb" schema (doctor, money guard, watcher, rate limit), copies the HWL Admin
# admin list in, starts a 1-minute watcher, then prints the doctor report.
# It does NOT guard any column by itself: that's done with absorb-guard once the shop's
# columns are known (see the end of this script's output).
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
SB=/home/opc/supabase
PSQL="docker exec -i supabase-db psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -q"

# 0. The absorb schema must never be reachable through the website API.
if grep -E '^PGRST_DB_SCHEMAS=.*absorb' $SB/.env >/dev/null 2>&1; then
  echo "STOP: 'absorb' is in PGRST_DB_SCHEMAS in $SB/.env - take it out first."; exit 1
fi

# 1. Install / update
$PSQL < "$HERE/absorb.sql"
echo "absorb: installed (v0.3)"

# 2. Admins = the HWL Admin list (one email per line). Admins pass every guard (still recorded).
if [ -f /etc/hwl-admin/admins ]; then
  { echo "begin; delete from absorb.admins;"
    grep -vE '^\s*(#|$)' /etc/hwl-admin/admins | tr 'A-Z' 'a-z' | tr -d " \r'" | while read -r e; do
      echo "insert into absorb.admins values ('$e') on conflict do nothing;"; done
    echo "commit;"; } | $PSQL
  echo "absorb: admins = $($PSQL -Atc 'select string_agg(who, $$, $$) from absorb.admins')"
fi

# 2b. The Launchpad's own settings (gift guards, school sign-ins)
$PSQL < "$HERE/heh.sql" >/dev/null && echo "absorb: Launchpad gift guards on, school admin sign-ins end after 8 hours, wrong passwords count towards auto-ban"

# 3. Helper commands
install -m 755 "$HERE/absorb-cli-generic" /usr/local/lib/absorb-cli
printf '#!/bin/sh\nABSORB_PSQL="docker exec -i supabase-db psql -U supabase_admin -d postgres" exec /usr/local/lib/absorb-cli "$@"\n' > /usr/local/bin/absorb
chmod 755 /usr/local/bin/absorb; ln -sf /usr/local/bin/absorb /usr/bin/absorb
echo "absorb: command 'sudo absorb' ready (sudo absorb help)"

# 4. Watcher every minute (freezes repeat cheaters, reports over-cap balances). Logs: journalctl -u hwl-absorb-watch
cat > /etc/systemd/system/hwl-absorb-watch.service <<'UNIT'
[Unit]
Description=HWL Absorb watcher
After=docker.service
[Service]
Type=oneshot
ExecStart=/usr/bin/docker exec supabase-db psql -U supabase_admin -d postgres -Atc "select action || ' ' || who || ' ' || detail from absorb.watch()"
UNIT
cat > /etc/systemd/system/hwl-absorb-watch.timer <<'UNIT'
[Unit]
Description=HWL Absorb watcher, every minute
[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
AccuracySec=10s
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now hwl-absorb-watch.timer >/dev/null 2>&1
echo "absorb: watcher $(systemctl is-active hwl-absorb-watch.timer)"

# 4b. Auto-ban: the banner puts bans into the firewall every 15 s (runtime firewalld rules with timeouts:
#     never a full reload) and into Docker's DOCKER-USER chain (mail ports). Never bans SSH users or this server.
install -m 755 "$HERE/absorb-banner" /usr/local/lib/absorb-banner
printf '#!/bin/sh\nABSORB_PSQL="docker exec -i supabase-db psql -U supabase_admin -d postgres" exec /usr/local/lib/absorb-banner "$@"\n' > /usr/local/bin/absorb-banner
chmod 755 /usr/local/bin/absorb-banner
cat > /etc/systemd/system/hwl-absorb-banner.service <<'UNIT'
[Unit]
Description=HWL Absorb banner (puts bans into the firewall)
After=docker.service firewalld.service
[Service]
Type=oneshot
ExecStart=/usr/local/bin/absorb-banner
UNIT
cat > /etc/systemd/system/hwl-absorb-banner.timer <<'UNIT'
[Unit]
Description=HWL Absorb banner, every 15 seconds
[Timer]
OnBootSec=90s
OnUnitActiveSec=15s
AccuracySec=2s
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now hwl-absorb-banner.timer >/dev/null 2>&1
echo "absorb: banner $(systemctl is-active hwl-absorb-banner.timer) (firewall: $(firewall-cmd --state 2>/dev/null))"
echo "absorb: shared networks (never banned) right now:"
$PSQL -At -c "select '  ' || ip_address || ' - ' || count(distinct payload->>'actor_id') || ' accounts' from auth.audit_log_entries where created_at > now() - interval '30 days' and ip_address <> '' group by ip_address having count(distinct payload->>'actor_id') >= 5 order by 1" 2>/dev/null || true

# 5. Report
echo; echo "===== DOCTOR REPORT (worst first) ====="
docker exec supabase-db psql -U supabase_admin -d postgres -P pager=off -c "select level, problem, thing from absorb.doctor() order by 1, 3"
echo "Full fixes: sudo absorb doctor"
