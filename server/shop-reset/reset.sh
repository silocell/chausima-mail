#!/usr/bin/env bash
# Takes back the Rewards gifts the owner chose (3 Dec 2026): everything gifted to Hriday (26pahr) and Neev (26bhne).
# Uses take_pounds / take_points, like "Take" on the Rewards panel: never below 0, and it shows on their statement.
#   sudo bash reset.sh           shows what it would do (changes nothing)
#   sudo bash reset.sh --apply   does it
set -e
[ "$(id -u)" = 0 ] || { echo "Run with sudo"; exit 1; }
APPLY=0; [ "$1" = "--apply" ] && APPLY=1
docker exec -i supabase-db psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -v apply=$APPLY -P pager=off <<'SQL'
\set QUIET on
create table if not exists public.reset_20261203 (user_id uuid primary key, at timestamptz not null default now());
revoke all on public.reset_20261203 from anon, authenticated;
create temp table who as
  select u.id, u.email,
    coalesce((select sum(amount) from public.pounds_grants g where g.user_id = u.id), 0)::bigint as gifted_pounds,
    coalesce((select sum(amount) from public.points_grants g where g.user_id = u.id), 0)::bigint as gifted_pence,
    coalesce((select sum(amount) from public.pounds_ledger l where l.user_id = u.id), 0)::bigint as pounds_now,
    coalesce((select pts from public.levelup_progress p where p.user_id = u.id), 0)::bigint as pence_now
  from auth.users u where lower(u.email) in ('26pahr@hatchend.harrow.sch.uk', '26bhne@hatchend.harrow.sch.uk')
    and u.id not in (select user_id from public.reset_20261203);   -- each person once, even if this is run again
\set QUIET off
select case when (select count(*) from who) = 0 then 'Already done - nobody left to reset.' else 'People to reset: ' || (select count(*) from who) end as status;
\set QUIET on
\set QUIET off
\echo
\echo '== Before, and what will be taken back (the gifts; never below 0)'
select email, pounds_now, gifted_pounds, greatest(pounds_now - least(gifted_pounds, greatest(pounds_now,0)), 0) as pounds_after,
       pence_now, gifted_pence, greatest(pence_now - least(gifted_pence, greatest(pence_now,0)), 0) as pence_after
  from who order by email;
\if :apply
  \echo '== Taking it back'
  select email,
    case when gifted_pounds > 0 then public.take_pounds(id, gifted_pounds) end as pounds,
    case when gifted_pence  > 0 then public.take_points(id, gifted_pence)  end as pence
  from who order by email;
  insert into public.reset_20261203 (user_id) select id from who;
  do $$ begin
    if to_regclass('public.reward_log') is not null then
      insert into public.reward_log (by_email, action, target, amount, note)
        select 'owner-approved reset', 'reset', id, -(gifted_pounds), 'took back gifted Pounds (3 Dec 2026)' from who where gifted_pounds > 0
        union all
        select 'owner-approved reset', 'reset', id, -(gifted_pence), 'took back gifted pence (3 Dec 2026)' from who where gifted_pence > 0;
    end if; end $$;
  \echo '== After'
  select w.email, (select sum(amount) from public.pounds_ledger l where l.user_id = w.id) pounds,
         (select pts from public.levelup_progress p where p.user_id = w.id) pence from who w order by 1;
\else
  \echo 'Nothing changed. To do it:  sudo bash reset.sh --apply'
\endif
SQL
