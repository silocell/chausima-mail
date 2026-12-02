-- HWL Absorb v0.1 - a security safety net for Supabase / Postgres sites.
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
begin
  for g in select * from absorb._guards_for(tg_relid) loop
    v_who := newj ->> g.owner_col;
    new_v := (newj ->> g.col)::numeric;
    old_v := (oldj ->> g.col)::numeric;
    if new_v is not distinct from old_v then continue; end if;
    -- A new row starting at the bottom (e.g. 0 coins) is always fine.
    if tg_op = 'INSERT' and (new_v is null or new_v = g.min_value) then continue; end if;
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
    elsif new_v < g.min_value then
      why := 'below ' || g.min_value;
    elsif g.max_value is not null and new_v > g.max_value then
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

    if why is not null then
      perform absorb.log('absorbed', 'guard', v_who, jsonb_build_object(
        'table', g.tbl::text, 'column', g.col, 'from', old_v, 'to', new_v, 'why', why,
        'by', by_role, 'op', tg_op));
      fix := fix || jsonb_build_object(g.col, case when tg_op = 'INSERT' then to_jsonb(g.min_value) else to_jsonb(old_v) end);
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
  min_value numeric default 0, browser_writes boolean default false
) returns text language plpgsql security definer set search_path = absorb, pg_catalog, pg_temp as $$
declare trg text := 'absorb_guard';
begin
  if not exists (select 1 from pg_attribute where attrelid = p_tbl and attname = p_col and not attisdropped) then
    raise exception 'absorb: % has no column %', p_tbl, p_col;
  end if;
  if not exists (select 1 from pg_attribute where attrelid = p_tbl and attname = owner_col and not attisdropped) then
    raise exception 'absorb: % has no column %', p_tbl, owner_col;
  end if;
  insert into absorb.guards (tbl, col, owner_col, min_value, max_value, max_step, max_per_hour, browser_writes)
  values (p_tbl, p_col, owner_col, min_value, max_value, max_step, max_per_hour, browser_writes)
  on conflict (tbl, col) do update set owner_col = excluded.owner_col, min_value = excluded.min_value,
    max_value = excluded.max_value, max_step = excluded.max_step, max_per_hour = excluded.max_per_hour,
    browser_writes = excluded.browser_writes;
  execute format('drop trigger if exists %I on %s', trg, p_tbl);
  -- "zz_" style name ordering: Postgres runs BEFORE triggers in name order; absorb_guard runs
  -- after most app triggers named a..., so it sees the final value.
  execute format('create trigger %I before insert or update on %s for each row execute function absorb._guard_row()', trg, p_tbl);
  perform absorb.log('info', 'guard_on', null, jsonb_build_object('table', p_tbl::text, 'column', p_col));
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

  -- 3. Tidy: rate-limit hits older than a day, change history older than 90 days.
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
      execute format('grant execute on function absorb._guard_row(), absorb._is_admin(), absorb._guards_for(oid), absorb._is_frozen(text), absorb._hour_sum(regclass, text, text), absorb._record(regclass, text, text, numeric, numeric, text), absorb.log(text, text, text, jsonb), absorb.freeze(text, text) to %I', r);
    end if;
  end loop;
end $$;

commit;
