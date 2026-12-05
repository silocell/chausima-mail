#!/usr/bin/env bash
# Admins and priority users (sudo bash install.sh). Safe to re-run.
#   admins   (you and enabled extra admins): unlimited everything. Launchpad AI already gave them unlimited free
#            messages, no cooldown and free Claude; this also lets them past the site-wide Claude daily cap.
#   priority (helpers, Verified pupils, the two testers): Launchpad AI free messages and session/week allowances x3
#            (hw_settings.priority_x), and twice the messages a minute. API keys: see server/apikeys.
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"; SB=/home/opc/supabase
say() { echo "== $*"; }
U=supabase_admin
docker exec supabase-db psql -U $U -d postgres -tAc 'select 1' >/dev/null 2>&1 || U=postgres
PSQL="docker exec -i supabase-db psql -U $U -d postgres"

say "backup of the functions this changes"
$PSQL -tA -c "select string_agg(pg_get_functiondef(p.oid), E';\n\n') || ';' from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname in ('hw_take_free','hw_inhouse_take','hw_hwlai_take','hw_inhouse_state','hw_hwlai_state','hw_info','spend_minute')" \
  > /root/limits-functions-before.sql && echo "saved /root/limits-functions-before.sql"

say "who's an admin, who's priority"
$PSQL -q -v ON_ERROR_STOP=1 < "$HERE/ranks.sql" && echo "hwl_rank: added"

say "Launchpad AI: priority limits"
python3 "$HERE/patch.py" $PSQL

say "Launchpad AI: admins past the Claude daily cap"
F=$SB/volumes/functions/hwchat/index.ts
if [ -f "$F" ]; then
  python3 - "$F" <<'PY'
import shutil, sys, time
p = sys.argv[1]; s = open(p).read()
old = 'const { data: allowed } = await db.rpc("claude_take", { per_day: CLAUDE_PER_DAY, per_month: CLAUDE_PER_MONTH });'
new = 'const { data: allowed } = exempt ? { data: true } : await db.rpc("claude_take", { per_day: CLAUDE_PER_DAY, per_month: CLAUDE_PER_MONTH });   // admins: unlimited'
if new in s: print("already done")
elif s.count(old) == 1:
    shutil.copy(p, p + ".before-limits-" + time.strftime("%Y%m%d%H%M")); open(p, "w").write(s.replace(old, new)); print("done")
else: print("hwchat has changed since this was written - left alone")
PY
  docker restart supabase-edge-functions >/dev/null && echo "functions restarted"
else
  echo "hwchat not found at $F - skipped"
fi

say "check"
$PSQL -tA -c "select 'admins: ' || count(*) filter (where public.hwl_rank(id) = 'admin') || ', priority: ' || count(*) filter (where public.hwl_rank(id) = 'priority') || ', normal: ' || count(*) filter (where public.hwl_rank(id) = 'normal') from auth.users"
$PSQL -tA -c "select 'priority limits are x' || priority_x || ' (change: update hw_settings set priority_x = 5;)' from hw_settings where id = 1"
