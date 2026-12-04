-- HWL Absorb v0.3 - a security safety net for Supabase / Postgres sites.
-- by HWL Systems. MIT licence. https://github.com/silocell/hwl-absorb
--
-- Safe to run again: it only adds or replaces Absorb's own things (schema "absorb"
-- and functions named public.absorb_*). It never changes your tables unless you call
-- absorb.guard(...) on them, and absorb.unguard(...) takes that back.
--
-- Four parts:
--   absorb.doctor()   finds holes: tables anyone can write, money columns the browser can change,
--                     admin functions that don't check who's calling, and more.
--   absorb.guard()    a safety net on a number column (coins, points, balance...). Bad changes
--                     are ABSORBED: the value stays as it was and the attempt is logged.
--   absorb.watch()    run every minute: freezes accounts that keep hitting the guard and
--                     reports balances that are already too high.
--   absorb_hit()      a rate limit for your edge functions (service role only).
--
-- New in 0.2 (after a real incident: an admin account left signed in at school was used to hand out
-- trillions through the site's own "give rewards" tool):
--   - ledger guards: for tables where each row is a + or - amount (a ledger), not one balance
--   - only_if: guard just some changes, e.g. only gifts:  only_if => $$key like 'gift:%'$$
--   - absorb.allow(): server code that has double-checked a big change (e.g. asked for a password)
--     can pre-approve it once; everything else above the limits is still absorbed
--   - mint alarm: warns (and can freeze) when far more is created in an hour than normal
--   - Supabase admin sessions: see where admins are signed in, sign them out, and end admin
--     sessions automatically after N hours (so a forgotten school login stops working)
--   - fix: an account that is already over the cap can still SPEND (only rises are capped)
--
-- New in 0.3 - auto-ban:
--   - public.absorb_offence(ip, kind, weight): your server code reports a bad attempt (wrong password,
--     a scanner probing /.env ...). absorb_hit(key, max, secs, ip) reports one too when a limit trips.
--   - absorb.watch() bans an address once its points in ban_window_minutes reach ban_points. Bans are
--     timed (ban_minutes, doubling for repeat offenders up to ban_max_minutes) and lift by themselves.
--   - shared networks are protected: a school, office or mobile network puts many people behind ONE
--     address, so an address that many different accounts sign in from (shared_ip_users, Supabase) or
--     that is on the never-ban list is never banned - its offences are logged and the ACCOUNTS are
--     dealt with instead (guards, freezes, sign-in limits).
--   - absorb-banner (host side) puts bans into the firewall as runtime rules that expire by themselves:
--     firewalld (never a full reload), else nftables; plus Docker's DOCKER-USER chain if present.

begin;

create schema if not exists absorb;
revoke all on schema absorb from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then execute 'revoke all on schema absorb from anon'; end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then execute 'revoke all on schema absorb from authenticated'; end if;
end $$;

-- ---------- the log (append-only) ----------
create table if not exists absorb.events (
  id       bigserial primary key,
  at       timestamptz not null default now(),
  severity text not null check (severity in ('info','warn','absorbed','frozen')),
  kind     text not null,
  who      text,
  detail   jsonb not null default '{}'
);
create index if not exists events_at on absorb.events (at desc);
create index if not exists events_who on absorb.events (who, at desc);

create or replace function absorb._append_only() returns trigger language plpgsql as $$
begin raise exception 'absorb: % is append-only', tg_table_name; end $$;
drop trigger if exists events_append_only on absorb.events;
create trigger events_append_only before update or delete on absorb.events
  for each row execute function absorb._append_only();
drop trigger if exists events_no_truncate on absorb.events;
create trigger events_no_truncate before truncate on absorb.events
  for each statement execute function absorb._append_only();

-- ---------- what's guarded ----------
create table if not exists absorb.guards (
  tbl            regclass not null,
  col            text     not null,
  owner_col      text     not null,             -- whose number it is (e.g. id or user_id)
  min_value      numeric  not null default 0,
  max_value      numeric,                       -- highest allowed balance (null = no cap)
  max_step       numeric,                       -- biggest single rise (null = no limit)
  max_per_hour   numeric,                       -- most it can rise in an hour (null = no limit)
  browser_writes boolean  not null default false, -- may anon/authenticated change it directly?
  primary key (tbl, col)
);

-- 0.2: kinds of guard, filters and a per-column alarm
alter table absorb.guards add column if not exists mode text not null default 'balance';
alter table absorb.guards add column if not exists only_if text;           -- SQL true/false about the row; null = every change
alter table absorb.guards add column if not exists alarm_per_hour numeric; -- all accounts together; null = no alarm
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'guards_mode_ok') then
    alter table absorb.guards add constraint guards_mode_ok check (mode in ('balance', 'ledger'));
  end if;
end $$;

-- Pre-approved rises (absorb.allow): used once, then gone. Only server code can add them.
create table if not exists absorb.allowances (
  id         bigserial primary key,
  who        text not null,
  amount     numeric not null check (amount > 0),
  expires_at timestamptz not null,
  reason     text
);
create index if not exists allowances_who on absorb.allowances (who, expires_at);

-- Settings: absorb.set('admin_session_hours', '6') and so on
create table if not exists absorb.settings (
  key   text primary key,
  value text
);

create table if not exists absorb.changes (
  id      bigserial primary key,
  at      timestamptz not null default now(),
  tbl     regclass not null,
  col     text not null,
  who     text,
  old_v   numeric,
  new_v   numeric,
  delta   numeric,
  db_role text
);
create index if not exists changes_who on absorb.changes (tbl, col, who, at desc);

create table if not exists absorb.frozen (
  who    text primary key,
  at     timestamptz not null default now(),
  reason text
);

-- Admins: anyone listed here (by email or user id) is let through every guard; their
-- changes are still recorded. Fill it from your own admin list.
create table if not exists absorb.admins (
  who text primary key   -- lower-case email, or the user's id
);

create table if not exists absorb.hits (
  key text not null,
  at  timestamptz not null default now()
);
create index if not exists hits_key on absorb.hits (key, at desc);

-- ---------- helpers ----------
create or replace function absorb.log(p_sev text, p_kind text, p_who text, p_detail jsonb)
returns void language sql security definer set search_path = absorb, pg_temp as $$
  insert into absorb.events (severity, kind, who, detail) values (p_sev, p_kind, p_who, coalesce(p_detail, '{}'));
$$;

create or replace function absorb.freeze(p_who text, p_reason text) returns void
language plpgsql security definer set search_path = absorb, pg_temp as $$
begin
  insert into absorb.frozen (who, reason) values (p_who, p_reason) on conflict (who) do nothing;
  if found then perform absorb.log('frozen', 'freeze', p_who, jsonb_build_object('reason', p_reason)); end if;
end $$;

create or replace function absorb.unfreeze(p_who text) returns void
language plpgsql security definer set search_path = absorb, pg_temp as $$
begin
  delete from absorb.frozen where who = p_who;
  if found then perform absorb.log('info', 'unfreeze', p_who, '{}'); end if;
end $$;

create or replace function absorb.setting(p_key text) returns text
language sql stable security definer set search_path = absorb, pg_temp as $$
  select value from absorb.settings where key = p_key;
$$;
create or replace function absorb.set(p_key text, p_value text) returns text
language plpgsql security definer set search_path = absorb, pg_temp as $$
begin
  if p_key not in ('admin_session_hours', 'admin_session_match', 'alarm_freezes',
                   'autoban', 'ban_points', 'ban_window_minutes', 'ban_minutes', 'ban_max_minutes', 'shared_ip_users') then
    raise exception 'absorb: unknown setting % (admin_session_hours, admin_session_match, alarm_freezes, autoban, ban_points, ban_window_minutes, ban_minutes, ban_max_minutes, shared_ip_users)', p_key;
  end if;
  if p_key = 'admin_session_hours' and p_value is not null and p_value <> '' and p_value !~ '^[0-9]{1,3}$' then
    raise exception 'absorb: admin_session_hours is a whole number of hours';
  end if;
  if p_key in ('ban_points', 'ban_window_minutes', 'ban_minutes', 'ban_max_minutes', 'shared_ip_users')
     and p_value is not null and p_value <> '' and p_value !~ '^[0-9]{1,6}$' then
    raise exception 'absorb: % is a whole number', p_key;
  end if;
  if p_key in ('autoban', 'alarm_freezes') and p_value is not null and p_value not in ('on', 'off', '') then
    raise exception 'absorb: % is on or off', p_key;
  end if;
  if p_value is null or p_value = '' then delete from absorb.settings where key = p_key;
  else insert into absorb.settings values (p_key, p_value) on conflict (key) do update set value = excluded.value; end if;
  perform absorb.log('info', 'setting', null, jsonb_build_object('key', p_key, 'value', p_value));
  return p_key || ' = ' || coalesce(nullif(p_value, ''), '(off)');
end $$;

-- absorb.allow(who, amount): let ONE rise of up to `amount` for `who` through, within p_seconds.
-- For server code that has already double-checked it (asked for a password, a second admin...).
create or replace function absorb.allow(p_who text, p_amount numeric, p_seconds int default 120, p_reason text default null)
returns bigint language plpgsql security definer set search_path = absorb, pg_temp as $$
declare i bigint;
begin
  if p_who is null or p_amount is null or p_amount <= 0 or p_seconds < 1 or p_seconds > 3600 then
    raise exception 'absorb.allow: bad arguments';
  end if;
  insert into absorb.allowances (who, amount, expires_at, reason)
  values (p_who, p_amount, now() + make_interval(secs => p_seconds), left(p_reason, 200)) returning id into i;
  perform absorb.log('info', 'allow', p_who, jsonb_build_object('amount', p_amount, 'seconds', p_seconds, 'reason', p_reason));
  return i;
end $$;
create or replace function absorb._use_allowance(p_who text, p_delta numeric) returns boolean
language plpgsql security definer set search_path = absorb, pg_temp as $$
declare a absorb.allowances;
begin
  delete from absorb.allowances where id = (
    select id from absorb.allowances where who = p_who and amount >= p_delta and expires_at > now()
     order by amount, id limit 1 for update skip locked) returning * into a;
  if a.id is null then return false; end if;
  perform absorb.log('info', 'allowed', p_who, jsonb_build_object('rise', p_delta, 'allowance', a.amount, 'reason', a.reason));
  return true;
end $$;

-- ---------- the guard trigger ----------
-- One trigger per table; it checks every guarded column on that table.
-- A bad change is not an error (an error would also wipe the log line): the column is put
-- back to its old value, the attempt is logged, and the rest of the row saves as normal.
--
-- The trigger itself is NOT "security definer", on purpose: that way current_user tells us who
-- is really making the change. Straight from the browser it's anon/authenticated; from your own
-- security-definer functions it's their owner; from edge functions with the service key it's
-- service_role. The small helpers below do the reading/writing of Absorb's own tables.
create or replace function absorb._guards_for(p_tbl oid) returns setof absorb.guards
language sql stable security definer set search_path = absorb, pg_temp as $$
  select * from absorb.guards where tbl = p_tbl;
$$;
-- Is the person behind this request an admin? Reads the signed-in user from the request
-- (Supabase puts it in request.jwt.claims), so it can't be faked from the browser.
create or replace function absorb._is_admin() returns boolean
language plpgsql stable security definer set search_path = absorb, pg_temp as $$
declare c jsonb;
begin
  begin c := nullif(current_setting('request.jwt.claims', true), '')::jsonb; exception when others then c := null; end;
  if c is null then return false; end if;
  return exists (select 1 from absorb.admins a
                  where a.who = lower(coalesce(c ->> 'email', '')) or a.who = coalesce(c ->> 'sub', ''));
end $$;

create or replace function absorb._is_frozen(p_who text) returns boolean
language sql stable security definer set search_path = absorb, pg_temp as $$
  select exists (select 1 from absorb.frozen where who = p_who);
$$;
create or replace function absorb._hour_sum(p_tbl regclass, p_col text, p_who text) returns numeric
language sql stable security definer set search_path = absorb, pg_temp as $$
  select coalesce(sum(delta), 0) from absorb.changes
   where tbl = p_tbl and col = p_col and who = p_who and delta > 0 and at > now() - interval '1 hour';
$$;
create or replace function absorb._record(p_tbl regclass, p_col text, p_who text, p_old numeric, p_new numeric, p_role text)
returns void language sql security definer set search_path = absorb, pg_temp as $$
  insert into absorb.changes (tbl, col, who, old_v, new_v, delta, db_role)
  values (p_tbl, p_col, p_who, p_old, p_new, coalesce(p_new, 0) - coalesce(p_old, 0), p_role);
$$;

create or replace function absorb._guard_row() returns trigger
language plpgsql set search_path = absorb, pg_catalog, pg_temp as $$
declare
  g        absorb.guards;
  newj     jsonb := to_jsonb(new);
  oldj     jsonb := case when tg_op = 'UPDATE' then to_jsonb(old) else '{}'::jsonb end;
  v_who    text;
  old_v    numeric;
  new_v    numeric;
  delta    numeric;
  why      text;
  by_role  text := current_user;
  browser  boolean := current_user in ('anon', 'authenticated');
  admin    boolean := absorb._is_admin();
  fix      jsonb := '{}'::jsonb;
  applies  boolean;
  ledger   boolean;
begin
  for g in select * from absorb._guards_for(tg_relid) loop
    v_who := newj ->> g.owner_col;
    new_v := (newj ->> g.col)::numeric;
    old_v := (oldj ->> g.col)::numeric;
    ledger := g.mode = 'ledger';
    by_role := current_user;
    if new_v is not distinct from old_v then continue; end if;
    -- A new row starting at the bottom (e.g. 0 coins) is always fine.
    if tg_op = 'INSERT' and (new_v is null or new_v = case when ledger then 0 else g.min_value end) then continue; end if;
    -- only_if: guard just the changes this filter says yes to (e.g. only gifts). If the filter itself
    -- fails, the guard applies (safer than letting the change through).
    if g.only_if is not null then
      begin
        execute format('select (%s)::boolean from (select ($1).*) r', g.only_if) into applies using new;
      exception when others then applies := true;
      end;
      if not coalesce(applies, false) then continue; end if;
    end if;
    delta := coalesce(new_v, 0) - coalesce(old_v, 0);
    why := null;

    if admin then
      perform absorb._record(g.tbl, g.col, v_who, old_v, new_v, by_role || ' (admin)');
      continue;
    end if;

    if new_v is null then
      why := 'set to empty';
    elsif browser and not g.browser_writes then
      why := 'changed straight from the browser';
    elsif not ledger and delta < 0 and new_v < g.min_value then
      why := 'below ' || g.min_value;
    elsif not ledger and delta > 0 and g.max_value is not null and new_v > g.max_value then
      -- only rises are capped: someone already over the cap can still spend
      why := 'above the cap of ' || g.max_value;
    elsif delta > 0 and absorb._is_frozen(v_who) then
      why := 'account is frozen';
    elsif delta > 0 and g.max_step is not null and delta > g.max_step then
      why := 'rise of ' || delta || ' is bigger than ' || g.max_step;
    elsif delta > 0 and g.max_per_hour is not null
          and absorb._hour_sum(g.tbl, g.col, v_who) + delta > g.max_per_hour then
      why := 'more than ' || g.max_per_hour || ' in an hour';
      perform absorb.freeze(v_who, 'too much ' || g.col || ' too fast');
    end if;

    -- Pre-approved by server code (absorb.allow)? Never for straight-from-the-browser changes.
    if why is not null and delta > 0 and not (browser and not g.browser_writes) and absorb._use_allowance(v_who, delta) then
      why := null;
      by_role := by_role || ' (pre-approved)';
    end if;

    if why is not null then
      perform absorb.log('absorbed', 'guard', v_who, jsonb_build_object(
        'table', g.tbl::text, 'column', g.col, 'from', old_v, 'to', new_v, 'why', why,
        'by', by_role, 'op', tg_op));
      fix := fix || jsonb_build_object(g.col, case when tg_op = 'INSERT' then (case when ledger then to_jsonb(0) else to_jsonb(g.min_value) end)
                                                   else to_jsonb(old_v) end);
    else
      perform absorb._record(g.tbl, g.col, v_who, old_v, new_v, by_role);
    end if;
  end loop;

  if fix <> '{}'::jsonb then
    new := jsonb_populate_record(new, fix);
  end if;
  return new;
end $$;

-- absorb.guard('public.profiles', 'coins', owner_col => 'id', max_value => 1000000, max_step => 5000, max_per_hour => 20000)
create or replace function absorb.guard(
  p_tbl regclass, p_col text, owner_col text default 'id',
  max_value numeric default null, max_step numeric default null, max_per_hour numeric default null,
  min_value numeric default 0, browser_writes boolean default false,
  mode text default 'balance', only_if text default null, alarm_per_hour numeric default null
) returns text language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
declare trg text := 'absorb_guard'; ok boolean;
begin
  if mode not in ('balance', 'ledger') then raise exception 'absorb: mode is balance or ledger'; end if;
  -- Check the filter works on this table before switching it on (a broken one would guard everything).
  if only_if is not null then
    begin
      execute format('select (%s)::boolean from %s limit 0', only_if, p_tbl) into ok;
    exception when others then
      raise exception 'absorb: only_if doesn''t work on %: %', p_tbl, sqlerrm;
    end;
  end if;
  if not exists (select 1 from pg_attribute where attrelid = p_tbl and attname = p_col and not attisdropped) then
    raise exception 'absorb: % has no column %', p_tbl, p_col;
  end if;
  if not exists (select 1 from pg_attribute where attrelid = p_tbl and attname = owner_col and not attisdropped) then
    raise exception 'absorb: % has no column %', p_tbl, owner_col;
  end if;
  insert into absorb.guards (tbl, col, owner_col, min_value, max_value, max_step, max_per_hour, browser_writes, mode, only_if, alarm_per_hour)
  values (p_tbl, p_col, owner_col, min_value, max_value, max_step, max_per_hour, browser_writes, mode, only_if, alarm_per_hour)
  on conflict (tbl, col) do update set owner_col = excluded.owner_col, min_value = excluded.min_value,
    max_value = excluded.max_value, max_step = excluded.max_step, max_per_hour = excluded.max_per_hour,
    browser_writes = excluded.browser_writes, mode = excluded.mode, only_if = excluded.only_if,
    alarm_per_hour = excluded.alarm_per_hour;
  execute format('drop trigger if exists %I on %s', trg, p_tbl);
  -- "zz_" style name ordering: Postgres runs BEFORE triggers in name order; absorb_guard runs
  -- after most app triggers named a..., so it sees the final value.
  execute format('create trigger %I before insert or update on %s for each row execute function absorb._guard_row()', trg, p_tbl);
  perform absorb.log('info', 'guard_on', null, jsonb_build_object('table', p_tbl::text, 'column', p_col, 'mode', mode, 'only_if', only_if));
  return format('guarding %s.%s', p_tbl, p_col);
end $$;

create or replace function absorb.unguard(p_tbl regclass, p_col text) returns text
language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
begin
  delete from absorb.guards where tbl = p_tbl and col = p_col;
  if not exists (select 1 from absorb.guards where tbl = p_tbl) then
    execute format('drop trigger if exists absorb_guard on %s', p_tbl);
  end if;
  perform absorb.log('info', 'guard_off', null, jsonb_build_object('table', p_tbl::text, 'column', p_col));
  return format('stopped guarding %s.%s', p_tbl, p_col);
end $$;

-- ---------- Supabase sign-ins (auth.sessions) ----------
-- Everything here does nothing on a plain Postgres without Supabase's auth schema.
create or replace function absorb._has_sessions() returns boolean language sql stable as $$
  select to_regclass('auth.sessions') is not null and to_regclass('auth.users') is not null;
$$;
-- Whose sessions: an email, a user id, or 'admins' (everyone in absorb.admins, optionally only
-- emails matching the admin_session_match setting, e.g. '%@myschool.org').
create or replace function absorb.sessions(p_who text default 'admins')
returns table (email text, session_id uuid, created_at timestamptz, last_used timestamptz, ip text, device text)
language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
begin
  if not absorb._has_sessions() then return; end if;
  return query execute $q$
    select u.email::text, s.id, s.created_at, coalesce(s.refreshed_at::timestamptz, s.updated_at, s.created_at),
           host(s.ip)::text, left(coalesce(s.user_agent, ''), 80)
      from auth.sessions s join auth.users u on u.id = s.user_id
     where case when $1 = 'admins'
                then exists (select 1 from absorb.admins a where a.who = lower(u.email) or a.who = u.id::text)
                     and lower(u.email) like coalesce(absorb.setting('admin_session_match'), '%')
                else lower(u.email) = lower($1) or u.id::text = $1 end
     order by u.email, s.created_at desc $q$ using p_who;
end $$;
create or replace function absorb._old_admin_sessions(p_age interval)
returns table (email text, session_id uuid, created_at timestamptz, ip text)
language sql stable security definer set search_path = absorb, pg_catalog, pg_temp as $$
  select s.email, s.session_id, s.created_at, s.ip from absorb.sessions('admins') s where s.created_at < now() - p_age;
$$;
create or replace function absorb._end_session(p_id uuid) returns void
language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
begin
  if not absorb._has_sessions() then return; end if;
  -- refresh tokens belong to the session; removing the session ends it at the next refresh
  -- (a page that is open keeps working only until its short access token runs out, about an hour).
  if to_regclass('auth.refresh_tokens') is not null then
    execute 'delete from auth.refresh_tokens where session_id = $1' using p_id;
  end if;
  execute 'delete from auth.sessions where id = $1' using p_id;
end $$;
-- Sign someone out everywhere: absorb.signout('name@example.com')
create or replace function absorb.signout(p_who text) returns int
language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
declare r record; n int := 0;
begin
  if p_who is null or p_who = '' or p_who = 'admins' then raise exception 'absorb.signout: give an email or user id'; end if;
  for r in select * from absorb.sessions(p_who) loop
    perform absorb._end_session(r.session_id); n := n + 1;
  end loop;
  perform absorb.log('info', 'signout', p_who, jsonb_build_object('sessions', n));
  return n;
end $$;

-- ---------- the watcher ----------
-- Run every minute (pg_cron, or a systemd timer running psql). Returns what it did.
create or replace function absorb.watch(p_window interval default '10 minutes', p_strikes int default 3)
returns table (action text, who text, detail text)
language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
declare r record; g absorb.guards%rowtype; v numeric;
begin
  -- 1. Anyone who hit the guard p_strikes times in the window gets frozen.
  for r in select e.who, count(*) n from absorb.events e
            where e.severity = 'absorbed' and e.at > now() - p_window and e.who is not null
              and not exists (select 1 from absorb.frozen f where f.who = e.who)
              -- 0.2: only attempts after they were last unfrozen (else they'd be frozen again straight away)
              and e.id > coalesce((select max(u.id) from absorb.events u where u.kind = 'unfreeze' and u.who = e.who), 0)
            group by e.who having count(*) >= p_strikes loop
    perform absorb.freeze(r.who, r.n || ' blocked attempts in ' || p_window);
    action := 'froze'; who := r.who; detail := r.n || ' blocked attempts'; return next;
  end loop;

  -- 2. Balances that are already over the cap (e.g. from before Absorb was on).
  for g in select * from absorb.guards where max_value is not null loop
    for r in execute format('select %I::text w, %I::numeric v from %s where %I::numeric > $1 limit 50',
                            g.owner_col, g.col, g.tbl, g.col) using g.max_value loop
      if not exists (select 1 from absorb.events e where e.kind = 'over_cap' and e.who = r.w
                       and e.at > now() - interval '1 day') then
        perform absorb.log('warn', 'over_cap', r.w, jsonb_build_object('table', g.tbl::text, 'column', g.col, 'value', r.v));
      end if;
      action := 'over cap'; who := r.w; detail := g.tbl || '.' || g.col || ' = ' || r.v; return next;
    end loop;
  end loop;

  -- 3. Mint alarm: far more created in the last hour than this column should ever see.
  for g in select * from absorb.guards where alarm_per_hour is not null loop
    select coalesce(sum(c.delta), 0) into v from absorb.changes c
     where c.tbl = g.tbl and c.col = g.col and c.delta > 0 and c.at > now() - interval '1 hour';
    if v > g.alarm_per_hour and not exists (select 1 from absorb.events e where e.kind = 'mint_alarm'
         and e.detail ->> 'table' = g.tbl::text and e.detail ->> 'column' = g.col and e.at > now() - interval '1 hour') then
      select c.who, sum(c.delta) s into r from absorb.changes c
       where c.tbl = g.tbl and c.col = g.col and c.delta > 0 and c.at > now() - interval '1 hour'
       group by c.who order by 2 desc limit 1;
      perform absorb.log('warn', 'mint_alarm', r.who, jsonb_build_object('table', g.tbl::text, 'column', g.col,
        'created_last_hour', v, 'alarm', g.alarm_per_hour, 'top_receiver', r.who, 'top_amount', r.s));
      action := 'mint alarm'; who := r.who; detail := g.tbl || '.' || g.col || ': ' || v || ' created in the last hour'; return next;
      if absorb.setting('alarm_freezes') = 'on' and r.who is not null then
        perform absorb.freeze(r.who, 'mint alarm on ' || g.col);
        action := 'froze'; detail := 'top receiver during a mint alarm'; return next;
      end if;
    end if;
  end loop;

  -- 4. Admin sessions older than admin_session_hours end (Supabase), so a forgotten login stops working.
  v := nullif(absorb.setting('admin_session_hours'), '')::numeric;
  if v is not null and v > 0 then
    for r in select * from absorb._old_admin_sessions(make_interval(hours => v::int)) loop
      perform absorb._end_session(r.session_id);
      perform absorb.log('info', 'session_ended', r.email, jsonb_build_object('session', r.session_id, 'started', r.created_at, 'ip', r.ip));
      action := 'signed out'; who := r.email; detail := 'admin session older than ' || v || 'h (from ' || coalesce(r.ip, '?') || ')'; return next;
    end loop;
  end if;

  -- 5. (0.3) Auto-ban: offence points -> timed bans (shared networks are never banned)
  for r in select * from absorb._autoban() loop
    action := r.action; who := r.who; detail := r.detail; return next;
  end loop;

  -- 6. Tidy: rate-limit hits older than a day, change history older than 90 days, used-up allowances.
  delete from absorb.allowances where expires_at < now();
  delete from absorb.hits where at < now() - interval '1 day';
  delete from absorb.changes where at < now() - interval '90 days';
end $$;

-- ---------- rate limit for edge functions ----------
-- select public.absorb_hit('login:' || ip, 10, 900)  -> true if allowed, false if over the limit.
create or replace function public.absorb_hit(p_key text, p_max int, p_seconds int)
returns boolean language plpgsql security definer set search_path = absorb, pg_temp as $$
declare n int;
begin
  if p_key is null or length(p_key) > 200 or p_max < 1 or p_seconds < 1 or p_seconds > 86400 then
    raise exception 'absorb_hit: bad arguments';
  end if;
  perform pg_advisory_xact_lock(hashtext('absorb_hit:' || p_key));
  select count(*) into n from absorb.hits where key = p_key and at > now() - make_interval(secs => p_seconds);
  if n >= p_max then
    if n = p_max then perform absorb.log('warn', 'rate_limit', null, jsonb_build_object('key', p_key)); end if;
    insert into absorb.hits (key) values (p_key);  -- keep counting so we log once
    return false;
  end if;
  insert into absorb.hits (key) values (p_key);
  return true;
end $$;
revoke all on function public.absorb_hit(text, int, int) from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then execute 'revoke all on function public.absorb_hit(text,int,int) from anon, authenticated'; end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then execute 'grant execute on function public.absorb_hit(text,int,int) to service_role'; end if;
end $$;

-- Is this account frozen? (for edge functions: refuse money actions)
create or replace function public.absorb_frozen(p_who text) returns boolean
language sql stable security definer set search_path = absorb, pg_temp as $$
  select exists (select 1 from absorb.frozen where who = p_who);
$$;
revoke all on function public.absorb_frozen(text) from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then execute 'revoke all on function public.absorb_frozen(text) from anon, authenticated'; end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then execute 'grant execute on function public.absorb_frozen(text) to service_role'; end if;
end $$;

-- ---------- the doctor ----------
-- select * from absorb.doctor();   -- worst first
create or replace function absorb.doctor(p_schema text default 'public')
returns table (level text, problem text, thing text, fix text)
language plpgsql stable security definer set search_path = absorb, pg_catalog, pg_temp as $$
declare
  money text := '(^|_)(coins?|pts|points|balance|pounds|pence|credits?|gems|xp|money|wallet|cash|tokens?|score|level)($|_)';
  power text := '(^|_)(is_admin|admin|role|is_staff|staff|owner|banned|verified|permissions?)($|_)';
  r record;
  web text[] := array(select rolname::text from pg_roles where rolname in ('anon', 'authenticated'));
begin
  if array_length(web, 1) is null then web := array['public']; end if;

  -- A. Tables the website roles can touch with RLS switched off.
  for r in select c.oid, c.relname from pg_class c
            where c.relnamespace = p_schema::regnamespace and c.relkind in ('r', 'p') and not c.relrowsecurity loop
    if exists (select 1 from unnest(web) w where has_table_privilege(w, r.oid, 'SELECT,INSERT,UPDATE,DELETE')) then
      level := '1 high'; problem := 'Row security (RLS) is off, but the website can reach this table';
      thing := p_schema || '.' || r.relname;
      fix := format('alter table %I.%I enable row level security;  -- then add policies', p_schema, r.relname);
      return next;
    end if;
  end loop;

  -- B. Write policies that let anyone do anything ("true").
  for r in select p.tablename, p.policyname, p.cmd, p.roles from pg_policies p
            where p.schemaname = p_schema and p.cmd in ('INSERT', 'UPDATE', 'DELETE', 'ALL')
              and (coalesce(p.qual, 'true') = 'true' and coalesce(p.with_check, 'true') = 'true')
              and (p.roles && array['public', 'anon', 'authenticated']::name[]) loop
    level := '1 high'; problem := format('Policy lets %s %s ANY row', array_to_string(r.roles, '/'), lower(r.cmd));
    thing := format('%s.%s  (policy "%s")', p_schema, r.tablename, r.policyname);
    fix := 'Limit it to the signed-in user, e.g. using (auth.uid() = user_id)';
    return next;
  end loop;

  -- C. Money or power columns the browser can change straight away. (Tonight's kind of bug.)
  for r in select c.relname, a.attname, c.oid, c.relrowsecurity rls from pg_attribute a
             join pg_class c on c.oid = a.attrelid
            where c.relnamespace = p_schema::regnamespace and c.relkind in ('r', 'p')
              and a.attnum > 0 and not a.attisdropped
              and (a.attname ~* money or a.attname ~* power) loop
    if exists (select 1 from unnest(web) w where has_column_privilege(w, r.oid, r.attname, 'UPDATE') or has_column_privilege(w, r.oid, r.attname, 'INSERT'))
       and (not r.rls or exists (select 1 from pg_policies p where p.schemaname = p_schema and p.tablename = r.relname
                                   and p.cmd in ('UPDATE', 'INSERT', 'ALL')
                                   and (p.roles && array['public', 'anon', 'authenticated']::name[])))
       and not exists (select 1 from absorb.guards g where g.tbl = r.oid and g.col = r.attname and not g.browser_writes) then
      level := '1 high';
      problem := case when r.attname ~* power then 'The browser can change who has power (admin/role)'
                      else 'The browser can change a money/score number directly' end;
      thing := format('%s.%s.%s', p_schema, r.relname, r.attname);
      fix := format('revoke update (%1$I), insert (%1$I) on %2$I.%3$I from anon, authenticated;  -- change it only in server code', r.attname, p_schema, r.relname)
             || case when r.attname ~* money then format('. Or: select absorb.guard(%L, %L);', p_schema || '.' || r.relname, r.attname) else '' end;
      return next;
    end if;
  end loop;

  -- D. SECURITY DEFINER functions (they run with full power) that the website can call...
  for r in select p.oid, p.proname, p.prosrc, p.proconfig, pg_get_function_identity_arguments(p.oid) args
             from pg_proc p where p.pronamespace = p_schema::regnamespace and p.prosecdef
              and p.proname not like 'absorb\_%' loop
    -- ...with no fixed search_path (a classic way in)
    if r.proconfig is null or not exists (select 1 from unnest(r.proconfig) s where s like 'search_path=%') then
      level := '2 medium'; problem := 'Powerful function has no fixed search_path';
      thing := format('%s.%s(%s)', p_schema, r.proname, r.args);
      fix := format('alter function %I.%I(%s) set search_path = %I, pg_temp;', p_schema, r.proname, r.args, p_schema);
      return next;
    end if;
    -- ...that the website can call but never checks who is calling
    if exists (select 1 from unnest(web) w where has_function_privilege(w, r.oid, 'EXECUTE'))
       and r.prosrc !~* '(auth\.uid\(\)|auth\.jwt\(\)|auth\.role\(\)|current_user|session_user|request\.jwt)' then
      level := case when r.proname ~* '(admin|delete|ban|grant|give|set_|reset|switch|storage|coin|pay|buy)' then '1 high' else '3 check' end;
      problem := 'The website can call this powerful function and it never checks who is calling';
      thing := format('%s.%s(%s)', p_schema, r.proname, r.args);
      fix := 'Check auth.uid() inside it, or: revoke execute on function ... from anon, authenticated;';
      return next;
    end if;
  end loop;

  -- E. Signed-out visitors (anon) who can write anything at all.
  if exists (select 1 from pg_roles where rolname = 'anon') then
    for r in select c.relname from pg_class c
              where c.relnamespace = p_schema::regnamespace and c.relkind in ('r', 'p')
                and has_table_privilege('anon', c.oid, 'INSERT,UPDATE,DELETE')
                and exists (select 1 from pg_policies p where p.schemaname = p_schema and p.tablename = c.relname
                              and p.cmd in ('INSERT', 'UPDATE', 'DELETE', 'ALL')
                              and (p.roles && array['public', 'anon']::name[])) loop
      level := '2 medium'; problem := 'Signed-out visitors can write to this table';
      thing := p_schema || '.' || r.relname;
      fix := 'Make sure that is meant (e.g. a contact form). If not, drop that policy.';
      return next;
    end loop;
  end if;

  -- F. Money columns with no safety net yet.
  for r in select c.relname, a.attname from pg_attribute a join pg_class c on c.oid = a.attrelid
            join pg_type t on t.oid = a.atttypid
            where c.relnamespace = p_schema::regnamespace and c.relkind in ('r', 'p')
              and a.attnum > 0 and not a.attisdropped and a.attname ~* money
              and t.typcategory = 'N'
              and not exists (select 1 from absorb.guards g where g.tbl = c.oid and g.col = a.attname) loop
    level := '4 tip'; problem := 'Money/score number with no Absorb guard';
    thing := format('%s.%s.%s', p_schema, r.relname, r.attname);
    fix := format('select absorb.guard(%L, %L, owner_col => ''id'', max_value => ..., max_step => ...);', p_schema || '.' || r.relname, r.attname);
    return next;
  end loop;

  -- G. (0.2) Guards that don't limit anything.
  for r in select g.tbl, g.col from absorb.guards g
            where g.max_value is null and g.max_step is null and g.max_per_hour is null and g.alarm_per_hour is null loop
    level := '3 check'; problem := 'This guard only blocks browser writes - it has no limits set';
    thing := r.tbl::text || '.' || r.col;
    fix := 'Set max_step / max_per_hour (and alarm_per_hour) with absorb.guard(...)';
    return next;
  end loop;

  -- H. (0.2) Admin sign-ins: old or on lots of devices. A forgotten admin login is a skeleton key.
  if absorb._has_sessions() then
    for r in select s.email, count(*) n, min(s.created_at) oldest from absorb.sessions('admins') s group by 1 loop
      if r.n > 3 or r.oldest < now() - interval '7 days' then
        level := '2 medium';
        problem := format('Admin is signed in on %s device(s), oldest since %s', r.n, to_char(r.oldest, 'DD Mon HH24:MI'));
        thing := r.email;
        fix := format('select absorb.signout(%L);  and/or  select absorb.set(''admin_session_hours'', ''8'');', r.email);
        return next;
      end if;
    end loop;
    if absorb.setting('admin_session_hours') is null and exists (select 1 from absorb.admins) then
      level := '4 tip'; problem := 'Admin sign-ins never expire';
      thing := 'absorb.settings';
      fix := 'select absorb.set(''admin_session_hours'', ''8'');  -- the watcher then ends admin sessions older than 8 hours';
      return next;
    end if;
  end if;
end $$;

-- For edge functions (service role) that have double-checked a big change: select public.absorb_allow(who, amount, seconds, reason)
create or replace function public.absorb_allow(p_who text, p_amount numeric, p_seconds int default 120, p_reason text default null)
returns bigint language sql security definer set search_path = absorb, pg_temp as $$
  select absorb.allow(p_who, p_amount, p_seconds, p_reason);
$$;
revoke all on function public.absorb_allow(text, numeric, int, text) from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'anon') then execute 'revoke all on function public.absorb_allow(text,numeric,int,text) from anon, authenticated'; end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then execute 'grant execute on function public.absorb_allow(text,numeric,int,text) to service_role'; end if;
end $$;


-- ---------- auto-ban (0.3) ----------
create table if not exists absorb.offences (
  id     bigserial primary key,
  at     timestamptz not null default now(),
  ip     inet not null,
  kind   text not null,
  weight int  not null default 1 check (weight between 1 and 100),
  who    text
);
create index if not exists offences_ip on absorb.offences (ip, at desc);

-- state: pending (waiting for the banner) -> active (in the firewall) -> lifting -> done
create table if not exists absorb.bans (
  id      bigserial primary key,
  ip      inet not null,
  at      timestamptz not null default now(),
  until   timestamptz not null,
  reason  text,
  source  text not null default 'auto',
  state   text not null default 'pending' check (state in ('pending', 'active', 'lifting', 'done'))
);
create index if not exists bans_open on absorb.bans (ip) where state <> 'done';

-- Never banned: private ranges, and shared networks you name (a school, an office).
create table if not exists absorb.never_ban (
  net  cidr primary key,
  note text
);
insert into absorb.never_ban values
  ('127.0.0.0/8', 'this machine'), ('10.0.0.0/8', 'private'), ('172.16.0.0/12', 'private'),
  ('192.168.0.0/16', 'private'), ('100.64.0.0/10', 'carrier-grade NAT'), ('169.254.0.0/16', 'link-local'),
  ('::1/128', 'this machine'), ('fc00::/7', 'private'), ('fe80::/10', 'link-local')
on conflict do nothing;

insert into absorb.settings values ('ban_points', '20'), ('ban_window_minutes', '15'), ('ban_minutes', '60'),
  ('ban_max_minutes', '1440'), ('shared_ip_users', '5'), ('autoban', 'on')
on conflict do nothing;

create or replace function absorb._num(p_key text, p_default numeric) returns numeric
language sql stable set search_path = absorb, pg_temp as $$
  select coalesce(nullif(absorb.setting(p_key), '')::numeric, p_default);
$$;

create or replace function absorb._never(p_ip inet) returns boolean
language sql stable set search_path = absorb, pg_temp as $$
  select exists (select 1 from absorb.never_ban n where p_ip <<= n.net);
$$;

-- How many different accounts have signed in from this address lately (Supabase). Many = a shared network.
-- Looks at sign-in sessions and, if there, the sign-in audit log (which keeps addresses even when
-- sessions were made behind a proxy).
create or replace function absorb._ip_users(p_ip inet) returns int
language plpgsql stable security definer set search_path = absorb, pg_catalog, pg_temp as $$
declare n int := 0; m int := 0;
begin
  if absorb._has_sessions() then
    execute 'select count(distinct user_id) from auth.sessions where ip = $1 and created_at > now() - interval ''30 days'''
      into n using p_ip;
  end if;
  if to_regclass('auth.audit_log_entries') is not null then
    execute 'select count(distinct payload ->> ''actor_id'') from auth.audit_log_entries
              where ip_address = $1 and created_at > now() - interval ''30 days'' and payload ->> ''action'' in (''login'', ''token_refreshed'')'
      into m using host(p_ip);
  end if;
  return greatest(coalesce(n, 0), coalesce(m, 0));
end $$;

create or replace function absorb._is_banned(p_ip inet) returns boolean
language sql stable set search_path = absorb, pg_temp as $$
  select exists (select 1 from absorb.bans b where b.ip = p_ip and b.state in ('pending', 'active') and b.until > now());
$$;

-- Ban by hand (or from absorb._autoban). Refuses private / never-ban addresses.
create or replace function absorb.ban(p_ip text, p_minutes int default 60, p_reason text default null, p_source text default 'manual')
returns text language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
declare a inet;
begin
  begin a := host(p_ip::inet)::inet; exception when others then return 'not an internet address: ' || coalesce(p_ip, ''); end;
  if absorb._never(a) then return 'not banned: ' || host(a) || ' is on the never-ban list'; end if;
  if p_minutes is null or p_minutes < 1 or p_minutes > 525600 then return 'minutes must be 1 to 525600'; end if;
  if absorb._is_banned(a) then return host(a) || ' is already banned'; end if;
  insert into absorb.bans (ip, until, reason, source) values (a, now() + make_interval(mins => p_minutes), p_reason, p_source);
  perform absorb.log('warn', 'ban', host(a), jsonb_build_object('minutes', p_minutes, 'reason', p_reason, 'source', p_source));
  return 'banned ' || host(a) || ' for ' || p_minutes || ' min';
end $$;

create or replace function absorb.unban(p_ip text) returns text
language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
declare a inet; n int;
begin
  begin a := host(p_ip::inet)::inet; exception when others then return 'not an internet address'; end;
  update absorb.bans set state = case when state = 'pending' then 'done' else 'lifting' end, until = least(until, now())
   where ip = a and state in ('pending', 'active');
  get diagnostics n = row_count;
  if n > 0 then perform absorb.log('info', 'unban', host(a), '{}'); end if;
  return case when n > 0 then 'unbanned ' || host(a) else host(a) || ' was not banned' end;
end $$;

create or replace function absorb.never_ban_add(p_net text, p_note text default null) returns text
language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
declare c cidr;
begin
  begin c := p_net::cidr; exception when others then return 'not an address or range: ' || coalesce(p_net, ''); end;
  insert into absorb.never_ban values (c, p_note) on conflict (net) do update set note = excluded.note;
  update absorb.bans set state = case when state = 'pending' then 'done' else 'lifting' end, until = least(until, now())
   where ip <<= c and state in ('pending', 'active');
  perform absorb.log('info', 'never_ban', null, jsonb_build_object('net', c::text, 'note', p_note));
  return 'never banning ' || c::text;
end $$;

-- Called every minute by absorb.watch(): turns offence points into timed bans.
create or replace function absorb._autoban()
returns table (action text, who text, detail text)
language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
declare r record; mins int; prev int; users int;
  pts numeric := absorb._num('ban_points', 20); win int := absorb._num('ban_window_minutes', 15)::int;
  base int := absorb._num('ban_minutes', 60)::int; cap int := absorb._num('ban_max_minutes', 1440)::int;
  shared int := absorb._num('shared_ip_users', 5)::int;
begin
  -- bans whose time is up: the banner takes them out of the firewall
  update absorb.bans set state = 'lifting' where state = 'active' and until <= now();
  update absorb.bans set state = 'done' where state = 'pending' and until <= now();
  if coalesce(absorb.setting('autoban'), 'on') <> 'on' then return; end if;
  for r in select o.ip, sum(o.weight) p, string_agg(distinct o.kind, ', ') kinds from absorb.offences o
            where o.at > now() - make_interval(mins => win)
              -- only offences after this address's last ban (the old ones already cost it a ban)
              and o.at > coalesce((select max(b.at) from absorb.bans b where b.ip = o.ip), '-infinity')
            group by o.ip having sum(o.weight) >= pts loop
    continue when absorb._is_banned(r.ip) or absorb._never(r.ip);
    users := absorb._ip_users(r.ip);
    if shared > 0 and users >= shared then
      if not exists (select 1 from absorb.events e where e.kind = 'shared_ip' and e.who = host(r.ip) and e.at > now() - interval '1 hour') then
        perform absorb.log('warn', 'shared_ip', host(r.ip), jsonb_build_object('points', r.p, 'kinds', r.kinds, 'accounts_here', users,
          'note', 'not banned: many accounts use this address (a school or office?). Deal with the accounts instead.'));
        action := 'not banned (shared)'; who := host(r.ip); detail := users || ' accounts sign in from here; ' || r.p || ' points: ' || r.kinds; return next;
      end if;
      continue;
    end if;
    select count(*) into prev from absorb.bans b where b.ip = r.ip and b.at > now() - interval '7 days';
    mins := least(cap, base * (2 ^ least(prev, 10))::int);
    perform absorb.ban(host(r.ip), mins, r.p || ' points in ' || win || ' min: ' || r.kinds, 'auto');
    action := 'banned'; who := host(r.ip); detail := mins || ' min (' || r.p || ' points: ' || r.kinds || ')'; return next;
  end loop;
  delete from absorb.offences where at < now() - interval '7 days';
  delete from absorb.bans where state = 'done' and until < now() - interval '30 days';
end $$;

-- For the host-side banner: what to put in / take out of the firewall, and to confirm it did.
create or replace function absorb.banner_todo()
returns table (id bigint, op text, ip text, seconds int)
language sql security definer set search_path = absorb, pg_catalog, pg_temp as $$
  select b.id, case when b.state = 'pending' then 'add' else 'remove' end, host(b.ip),
         greatest(1, extract(epoch from b.until - now())::int)
    from absorb.bans b where b.state in ('pending', 'lifting') order by b.id limit 500;
$$;
create or replace function absorb.banner_done(p_id bigint, p_op text) returns void
language sql security definer set search_path = absorb, pg_catalog, pg_temp as $$
  update absorb.bans set state = case when p_op = 'add' then 'active' else 'done' end where id = p_id;
$$;
create or replace function absorb.banner_skip(p_id bigint, p_why text) returns void
language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
declare a inet;
begin
  update absorb.bans set state = 'done', until = least(until, now()) where id = p_id returning ip into a;
  perform absorb.log('warn', 'ban_skipped', host(a), jsonb_build_object('why', p_why));
end $$;

-- What your server code calls. Returns true if the address is banned now.
create or replace function public.absorb_offence(p_ip text, p_kind text, p_weight int default 1, p_who text default null)
returns boolean language plpgsql security definer set search_path = absorb, pg_temp as $$
declare a inet;
begin
  begin a := host(p_ip::inet)::inet; exception when others then return false; end;
  if absorb._never(a) then return false; end if;
  insert into absorb.offences (ip, kind, weight, who)
  values (a, left(coalesce(nullif(p_kind, ''), 'offence'), 40), least(100, greatest(1, coalesce(p_weight, 1))), left(p_who, 200));
  return absorb._is_banned(a);
end $$;

-- Rate limit that also reports the address when the limit trips (weight 2).
create or replace function public.absorb_hit(p_key text, p_max int, p_seconds int, p_ip text)
returns boolean language plpgsql security definer set search_path = absorb, pg_temp as $$
declare ok boolean;
begin
  ok := public.absorb_hit(p_key, p_max, p_seconds);
  if not ok then perform public.absorb_offence(p_ip, 'rate_limit:' || split_part(p_key, ':', 1), 2); end if;
  return ok;
end $$;

create or replace function public.absorb_banned(p_ip text) returns boolean
language plpgsql stable security definer set search_path = absorb, pg_temp as $$
begin return absorb._is_banned(host(p_ip::inet)::inet); exception when others then return false; end $$;

do $$ begin
  revoke all on function public.absorb_offence(text, text, int, text), public.absorb_hit(text, int, int, text), public.absorb_banned(text) from public;
  if exists (select 1 from pg_roles where rolname = 'anon') then
    execute 'revoke all on function public.absorb_offence(text,text,int,text), public.absorb_hit(text,int,int,text), public.absorb_banned(text) from anon, authenticated';
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant execute on function public.absorb_offence(text,text,int,text), public.absorb_hit(text,int,int,text), public.absorb_banned(text) to service_role';
  end if;
end $$;

-- Only the database owner / service role uses these.
revoke all on all functions in schema absorb from public;
revoke all on all tables in schema absorb from public;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    execute 'grant usage on schema absorb to service_role';
    execute 'grant select on absorb.events, absorb.frozen, absorb.guards to service_role';
    execute 'grant execute on function absorb.doctor(text), absorb.watch(interval, int), absorb.freeze(text, text), absorb.unfreeze(text) to service_role';
  end if;
end $$;

-- The guard trigger runs as whoever makes the change, so the website roles need to be able to
-- run it and its helpers. This is safe as long as the "absorb" schema is NOT in your API's exposed
-- schemas (Supabase only exposes public/storage/graphql_public unless you add more).
do $$ declare r text; begin
  foreach r in array array['anon', 'authenticated', 'service_role'] loop
    if exists (select 1 from pg_roles where rolname = r) then
      execute format('grant usage on schema absorb to %I', r);
      execute format('grant execute on function absorb._guard_row(), absorb._is_admin(), absorb._guards_for(oid), absorb._is_frozen(text), absorb._hour_sum(regclass, text, text), absorb._record(regclass, text, text, numeric, numeric, text), absorb.log(text, text, text, jsonb), absorb.freeze(text, text), absorb._use_allowance(text, numeric) to %I', r);
    end if;
  end loop;
end $$;

commit;
