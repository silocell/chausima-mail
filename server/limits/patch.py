"""Give priority users higher Launchpad AI limits, by editing the live functions (read from the database, so nothing
newer is lost). Each change is a small exact text swap; already-patched functions are left alone."""
import subprocess, sys
PSQL = sys.argv[1:]          # the psql command
SWAPS = {
  "public.hw_take_free(uuid)": [("free < coalesce(lim, 100)", "free < coalesce(lim, 100) * public.hwl_x(u)")],
  "public.hw_inhouse_take(uuid)": [("h.week_used >= s.inhouse_week", "h.week_used >= s.inhouse_week * public.hwl_x(u)"),
                                     ("h.session_used >= s.inhouse_session", "h.session_used >= s.inhouse_session * public.hwl_x(u)")],
  "public.hw_hwlai_take(uuid)": [("h.week_used >= s.hwlai_week", "h.week_used >= s.hwlai_week * public.hwl_x(u)"),
                                   ("h.session_used >= s.hwlai_session", "h.session_used >= s.hwlai_session * public.hwl_x(u)")],
  "public.hw_inhouse_state(uuid)": [("'session_limit', s.inhouse_session, 'week_limit', s.inhouse_week",
                                       "'session_limit', s.inhouse_session * public.hwl_x(u), 'week_limit', s.inhouse_week * public.hwl_x(u), 'priority', public.hwl_rank(u) = 'priority'")],
  "public.hw_hwlai_state(uuid)": [("'session_limit', s.hwlai_session, 'week_limit', s.hwlai_week",
                                     "'session_limit', s.hwlai_session * public.hwl_x(u), 'week_limit', s.hwlai_week * public.hwl_x(u), 'priority', public.hwl_rank(u) = 'priority'")],
  "public.hw_info()": [("'free_per_day', s.free_per_day,", "'free_per_day', s.free_per_day * public.hwl_x(auth.uid()), 'rank', public.hwl_rank(auth.uid()),")],
  "public.spend_minute(uuid, text, integer)": [("where rate_hits.count < cap", "where rate_hits.count < cap * (case when public.hwl_rank(u) = 'priority' then 2 else 1 end)")],
}
def q(sql):
    r = subprocess.run(PSQL + ["-tA", "-v", "ON_ERROR_STOP=1", "-c", sql], capture_output=True, text=True)
    if r.returncode:
        raise SystemExit("database: " + r.stderr.strip()[-300:])
    return r.stdout
done = 0
for fn, swaps in SWAPS.items():
    d = q("select coalesce((select pg_get_functiondef(to_regprocedure('%s'))), '')" % fn)
    if not d.strip():
        print("  %s: not found - skipped" % fn); continue
    if "hwl_x" in d or "hwl_rank" in d:
        print("  %s: already done" % fn); continue
    new = d
    for a, b in swaps:
        if new.count(a) != 1:
            print("  %s: has changed since this was written ('%s' not found once) - left alone" % (fn, a[:40])); new = None; break
        new = new.replace(a, b)
    if new:
        r = subprocess.run(PSQL + ["-q", "-v", "ON_ERROR_STOP=1"], input=new.rstrip().rstrip(";") + ";\n", capture_output=True, text=True)
        if r.returncode:
            print("  %s: couldn't change it: %s" % (fn, r.stderr.strip()[-200:]))
        else:
            print("  %s: priority limits added" % fn); done += 1
print("changed %d function(s)" % done)
