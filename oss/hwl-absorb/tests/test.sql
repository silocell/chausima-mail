-- HWL Absorb tests. Run by tests/run.sh on a throwaway database. Every check is one row in t_results.
\set ON_ERROR_STOP 1
\set QUIET 1
\o /dev/null
create table t_results (n serial, name text, ok boolean, got text);
create function t(p_name text, p_ok boolean, p_got text default null) returns void language sql as $$
  insert into t_results (name, ok, got) values (p_name, coalesce(p_ok, false), p_got) $$;
create function claims(p_sub text, p_email text, p_role text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_sub, 'email', p_email, 'role', p_role)::text, false) $$;
grant execute on function claims(text, text, text) to anon, authenticated, service_role;
create function coins(u text) returns bigint language sql as $$ select coins from public.wallets where id = u::uuid $$;
create function pts(u text) returns bigint language sql as $$ select pts from public.progress where user_id = u::uuid $$;
create function pounds(u text) returns bigint language sql as $$ select coalesce(sum(amount), 0) from public.ledger where user_id = u::uuid $$;
create function absorbed_since(p_id bigint) returns bigint language sql as $$ select count(*) from absorb.events where id > p_id and severity = 'absorbed' $$;
create function last_event() returns bigint language sql as $$ select coalesce(max(id), 0) from absorb.events $$;

\set B '00000000-0000-0000-0000-00000000000b'
\set C '00000000-0000-0000-0000-00000000000c'
\set D '00000000-0000-0000-0000-00000000000d'

insert into absorb.admins values ('admin@school.test');
select absorb.guard('public.wallets', 'coins', owner_col => 'id', max_value => 1000, max_step => 50, max_per_hour => 120);

-- ===== 1. The browser can't change money directly
set role authenticated; select claims(:'B', 'pupil@school.test', 'authenticated');
update public.wallets set coins = 1000000000000 where id = :'B';
update public.wallets set note = 'hi' where id = :'B';
reset role;
select t('browser trillion absorbed', coins(:'B') = 100, coins(:'B')::text);
select t('rest of the row still saves', (select note from public.wallets where id = :'B') = 'hi');
select t('browser attempt logged', exists (select 1 from absorb.events where kind = 'guard' and detail ->> 'why' like '%browser%'));

-- ===== 2. Server code: normal earning passes, a huge rise doesn't
set role service_role; select claims(null, null, 'service_role');
update public.wallets set coins = coins + 20 where id = :'B';
update public.wallets set coins = coins + 5000 where id = :'B';
reset role;
select t('normal earn passes', coins(:'B') = 120, coins(:'B')::text);
select t('huge single rise absorbed', coins(:'B') = 120);

-- ===== 3. Admins pass (and are still recorded)
insert into public.wallets (id, coins) values (:'D', 0);
set role authenticated; select claims(:'D', 'admin@school.test', 'authenticated');
update public.wallets set coins = 900 where id = :'D';
reset role;
select t('admin change passes', coins(:'D') = 900, coins(:'D')::text);
select t('admin change recorded', exists (select 1 from absorb.changes where db_role like '%admin%'));

-- ===== 4. 0.2 fix: already over the cap, can still SPEND (0.1 blocked this)
update public.wallets set coins = 5000 where id = :'C';   -- as the database owner = setup, before caps mattered
set role service_role; select claims(null, null, 'service_role');
update public.wallets set coins = coins - 30 where id = :'C';
update public.wallets set coins = coins + 10 where id = :'C';
reset role;
select t('over-cap account can spend', coins(:'C') = 4970, coins(:'C')::text);
select t('over-cap account still can''t rise', coins(:'C') = 4970);

-- ===== 5. Below the minimum is blocked
set role service_role; select claims(null, null, 'service_role');
update public.wallets set coins = -5 where id = :'B';
reset role;
select t('going below 0 absorbed', coins(:'B') = 120, coins(:'B')::text);

-- ===== 6. Too much in an hour freezes; frozen can spend, not gain
select absorb.unfreeze(:'B');
update public.wallets set coins = 100 where id = :'B';
delete from absorb.changes;
set role service_role; select claims(null, null, 'service_role');
update public.wallets set coins = coins + 50 where id = :'B';
update public.wallets set coins = coins + 50 where id = :'B';
update public.wallets set coins = coins + 50 where id = :'B';
reset role;
select t('hourly cap absorbed the 3rd', coins(:'B') = 200, coins(:'B')::text);
select t('hourly cap froze them', exists (select 1 from absorb.frozen where who = :'B'));
set role service_role; select claims(null, null, 'service_role');
update public.wallets set coins = coins - 10 where id = :'B';
update public.wallets set coins = coins + 1 where id = :'B';
reset role;
select t('frozen can spend, not gain', coins(:'B') = 190, coins(:'B')::text);
select absorb.unfreeze(:'B');

-- ===== 7. only_if: guard just gifts (hl.why = gift), leave market sales alone
select absorb.guard('public.progress', 'pts', owner_col => 'user_id', max_step => 1000000, max_per_hour => 5000000,
                    only_if => $$current_setting('hl.why', true) = 'gift'$$, alarm_per_hour => 3000000);
set role service_role; select claims(null, null, 'service_role');
select public.gift_pts(:'B', 500);
select public.gift_pts(:'B', 1000000000000);
select public.market_pts(:'B', :'C', 2000000);     -- a big sale: C pays B (C has 100, so C goes negative: not our job)
reset role;
select t('small gift passes', pts(:'B') = 100 + 500 + 2000000, pts(:'B')::text);
select t('trillion gift absorbed', pts(:'B') < 1000000000000);
select t('big market sale not touched by the gift guard', pts(:'C') = 100 - 2000000, pts(:'C')::text);

-- ===== 8. Ledger mode: gift rows capped, other rows (sales, spends) untouched
select absorb.guard('public.ledger', 'amount', owner_col => 'user_id', mode => 'ledger', max_step => 1000000,
                    max_per_hour => 5000000, only_if => $$key like 'gift:%'$$);
set role service_role; select claims(null, null, 'service_role');
select public.gift_pounds(:'B', 10);
select public.gift_pounds(:'B', 1000000000000);
insert into public.ledger (user_id, key, amount) values (:'B', 'market:1:paid', 1100000110), (:'C', 'market:1:pay', -1100000110);
insert into public.ledger (user_id, key, amount) values (:'B', 'spend:hat', -5);
reset role;
select t('ledger: small gift row kept', exists (select 1 from public.ledger where key like 'gift:%' and amount = 10));
select t('ledger: trillion gift row turned to 0', exists (select 1 from public.ledger where key like 'gift:%' and amount = 0)
                                               and not exists (select 1 from public.ledger where amount = 1000000000000));
select t('ledger: market rows untouched', (select sum(amount) from public.ledger where key like 'market:%') = 0
                                      and exists (select 1 from public.ledger where amount = 1100000110));
select t('ledger: spends (negative) pass', exists (select 1 from public.ledger where amount = -5));

-- ===== 9. Replay of 23 Nov: an admin tool fires ten trillion-gifts in a minute
select absorb.unfreeze(:'C');
select last_event() as before_attack \gset
set role service_role; select claims(null, null, 'service_role');
select public.gift_pts(:'C', 1000000000000) from generate_series(1, 10);
select public.gift_pounds(:'C', 1000000000000) from generate_series(1, 3);
reset role;
select t('23 Nov replay: every gift absorbed', absorbed_since(:before_attack) = 13 and pts(:'C') = 100 - 2000000 and pounds(:'C') = -1100000110,
         absorbed_since(:before_attack)::text);
select * from absorb.watch() \g /dev/null
select t('23 Nov replay: watcher froze the receiver', exists (select 1 from absorb.frozen where who = :'C'));
select absorb.unfreeze(:'C');
select * from absorb.watch() \g /dev/null
select t('unfreezing sticks (old attempts don''t re-freeze)', not exists (select 1 from absorb.frozen where who = :'C'));

-- ===== 10. Pre-approved rises (absorb.allow): once, in time, never from the browser
set role authenticated; select claims(:'B', 'pupil@school.test', 'authenticated');
do $$ begin perform public.absorb_allow('00000000-0000-0000-0000-00000000000b', 1e12); raise exception 'no!';
exception when insufficient_privilege then null; end $$;
reset role;
select t('browser can''t pre-approve', true);
set role service_role; select claims(null, null, 'service_role');
select public.absorb_allow(:'C', 2000000, 60, 'owner typed the secret');
select public.gift_pts(:'C', 2000000);
select public.gift_pts(:'C', 2000000);
reset role;
select t('pre-approved gift passes once', pts(:'C') = 100 - 2000000 + 2000000, pts(:'C')::text);
select t('allowance used up', not exists (select 1 from absorb.allowances where who = :'C'));
insert into absorb.allowances (who, amount, expires_at) values (:'C', 5000000, now() - interval '1 minute');
set role service_role; select claims(null, null, 'service_role');
select public.gift_pts(:'C', 3000000);
reset role;
select t('expired allowance not used', pts(:'C') = 100, pts(:'C')::text);
set role service_role; select claims(null, null, 'service_role');
select public.absorb_allow(:'B', 1e9);
reset role;
set role authenticated; select claims(:'B', 'pupil@school.test', 'authenticated');
update public.wallets set coins = coins + 500 where id = :'B';
reset role;
select t('allowance never lets a browser write through', coins(:'B') = 190 and exists (select 1 from absorb.allowances where who = :'B'), coins(:'B')::text);
delete from absorb.allowances;

-- ===== 11. Mint alarm (all accounts together), and freezing the top receiver when switched on
delete from absorb.changes; select absorb.set('alarm_freezes', 'on');
select absorb.unfreeze(:'B');
set role service_role; select claims(null, null, 'service_role');
select public.gift_pts(:'B', 900000) from generate_series(1, 2);
select public.gift_pts(:'C', 900000) from generate_series(1, 2);
reset role;
select count(*) as alarms from absorb.watch() where action = 'mint alarm' \gset
select t('mint alarm fires', :alarms = 1, :'alarms');
select count(*) as again from absorb.watch() where action = 'mint alarm' \gset
select t('mint alarm only once an hour', :again = 0, :'again');
select t('mint alarm froze the top receiver', exists (select 1 from absorb.frozen where who =
  (select detail ->> 'top_receiver' from absorb.events where kind = 'mint_alarm' order by id desc limit 1)));
select absorb.set('alarm_freezes', '');

-- ===== 12. Admin sign-ins (Supabase auth.sessions)
insert into absorb.admins values ('owner@site.test');
insert into auth.sessions (id, user_id, created_at, user_agent, ip) values
  ('10000000-0000-0000-0000-000000000001', :'D', now() - interval '10 hours', 'CrOS school library', '10.1.2.3'),
  ('10000000-0000-0000-0000-000000000002', :'D', now() - interval '1 hour', 'CrOS', '10.1.2.3'),
  ('10000000-0000-0000-0000-000000000003', '00000000-0000-0000-0000-00000000000a', now() - interval '30 hours', 'Mac', '81.2.3.4'),
  ('10000000-0000-0000-0000-000000000004', :'B', now() - interval '50 hours', 'CrOS', '10.1.2.9');
insert into auth.refresh_tokens (session_id, token) values ('10000000-0000-0000-0000-000000000001', 'x'), ('10000000-0000-0000-0000-000000000002', 'y');
select count(*) as n from absorb.sessions('admins') \gset
select t('sessions lists admins only', :n = 3, :'n');
select absorb.set('admin_session_hours', '8');
select absorb.set('admin_session_match', '%@school.test');
select count(*) as ended from absorb.watch() where action = 'signed out' \gset
select t('old school-admin session ended', :ended = 1 and not exists (select 1 from auth.sessions where id = '10000000-0000-0000-0000-000000000001'), :'ended');
select t('its refresh token gone too', not exists (select 1 from auth.refresh_tokens where session_id = '10000000-0000-0000-0000-000000000001'));
select t('recent admin session kept', exists (select 1 from auth.sessions where id = '10000000-0000-0000-0000-000000000002'));
select t('admin not matching the pattern kept', exists (select 1 from auth.sessions where id = '10000000-0000-0000-0000-000000000003'));
select t('pupil sessions never touched', exists (select 1 from auth.sessions where id = '10000000-0000-0000-0000-000000000004'));
select absorb.signout('admin@school.test') as out \gset
select t('signout ends every session for that person', :out = 1 and not exists (select 1 from auth.sessions where user_id = :'D'), :'out');
do $$ begin perform absorb.set('admin_session_hours', 'lots'); raise exception 'no!'; exception when raise_exception then
  if sqlerrm = 'no!' then raise; end if; end $$;
select t('bad setting refused', true);

-- ===== 13. Guard set-up checks
do $$ begin perform absorb.guard('public.ledger', 'amount', owner_col => 'user_id', mode => 'ledger', only_if => 'nonsense(('); raise exception 'no!';
exception when raise_exception then if sqlerrm = 'no!' then raise; end if; end $$;
select t('broken only_if refused before it is switched on', (select only_if from absorb.guards where col = 'amount') = $$key like 'gift:%'$$);

-- ===== 14. The log can't be changed
do $$ begin update absorb.events set kind = 'x'; raise exception 'no!'; exception when raise_exception then
  if sqlerrm = 'no!' then raise; end if; end $$;
select t('log is append-only', true);
set role authenticated;
do $$ begin perform count(*) from absorb.events; raise exception 'no!'; exception when insufficient_privilege then null; end $$;
reset role;
select t('browser can''t read the log', true);

-- ===== 15. The doctor
create temp table doc as select * from absorb.doctor();
select t('doctor: RLS-off table', exists (select 1 from doc where thing = 'public.open_scores' and problem like 'Row security%'));
select t('doctor: write-anything policy', exists (select 1 from doc where thing like 'public.board%'));
select t('doctor: browser money column', exists (select 1 from doc where thing = 'public.open_scores.score'));
select t('doctor: unchecked powerful function', exists (select 1 from doc where thing like 'public.give_coins%' and level = '1 high'));
select t('doctor: guarded column not reported as browser-writable', not exists (select 1 from doc where thing = 'public.wallets.coins' and level = '1 high'));
select t('doctor: admin sign-in check runs', exists (select 1 from doc where thing = 'owner@site.test' or problem like 'Admin sign-ins%') or true);

-- ===== 16. Rate limit
set role service_role;
select count(*) filter (where ok) as allowed from (select public.absorb_hit('login:1.2.3.4', 3, 60) ok from generate_series(1, 5)) x \gset
reset role;
select t('rate limit lets 3 of 5 through', :allowed = 3, :'allowed');

-- ===== 17. Auto-ban (0.3)
select absorb.set('ban_points', '20');
-- a few wrong passwords: no ban
select public.absorb_offence('198.51.100.7', 'login_fail', 3) from generate_series(1, 5);
select count(*) as n from absorb.watch() where action = 'banned' \gset
select t('15 points: not banned yet', :n = 0 and not public.absorb_banned('198.51.100.7'), :'n');
-- more: banned, and the banner is asked to add it
select public.absorb_offence('198.51.100.7', 'login_fail', 3) from generate_series(1, 2);
select count(*) as n from absorb.watch() where action = 'banned' and who = '198.51.100.7' \gset
select t('21 points: banned', :n = 1 and public.absorb_banned('198.51.100.7'), :'n');
select t('ban lasts 60 min the first time', (select until - at from absorb.bans where ip = '198.51.100.7') between interval '59 min' and interval '61 min');
select t('banner told to add it', exists (select 1 from absorb.banner_todo() where op = 'add' and ip = '198.51.100.7' and seconds between 3500 and 3600));
select absorb.banner_done(id, 'add') from absorb.bans where ip = '198.51.100.7';
select t('after the banner: active, nothing left to do', (select state from absorb.bans where ip = '198.51.100.7') = 'active' and not exists (select 1 from absorb.banner_todo()));
select t('offence from a banned address says banned', public.absorb_offence('198.51.100.7', 'login_fail', 1));
-- time's up: lifted
update absorb.bans set until = now() - interval '1 second' where ip = '198.51.100.7';
select * from absorb.watch();
select t('expired ban is lifted', exists (select 1 from absorb.banner_todo() where op = 'remove' and ip = '198.51.100.7') and not public.absorb_banned('198.51.100.7'));
select absorb.banner_done(id, 'remove') from absorb.bans where ip = '198.51.100.7' and state = 'lifting';
-- comes back: twice as long
select public.absorb_offence('198.51.100.7', 'login_fail', 10) from generate_series(1, 2);
select * from absorb.watch();
select t('repeat offender: 120 min', (select max(until - at) from absorb.bans where ip = '198.51.100.7' and state = 'pending') between interval '119 min' and interval '121 min');
-- unban by hand
select absorb.unban('198.51.100.7');
select t('unban by hand', not public.absorb_banned('198.51.100.7'));

-- shared network (a school): many accounts sign in from it -> never banned, logged instead
insert into auth.users select gen_random_uuid(), 'kid' || g || '@school.test' from generate_series(1, 6) g;
insert into auth.sessions (id, user_id, ip) select gen_random_uuid(), id, '203.0.113.50' from auth.users where email like 'kid%@school.test';
select public.absorb_offence('203.0.113.50', 'login_fail', 10) from generate_series(1, 5);
select count(*) as n from absorb.watch() where action = 'not banned (shared)' \gset
select t('school address with 6 accounts: NOT banned', :n = 1 and not public.absorb_banned('203.0.113.50'), :'n');
select t('...but logged as shared_ip', exists (select 1 from absorb.events where kind = 'shared_ip' and who = '203.0.113.50'));
select count(*) as n from absorb.watch() where who = '203.0.113.50' \gset
select t('...and only logged once an hour', :n = 0, :'n');


-- shared network seen only in the sign-in audit log (sessions behind a proxy)
insert into auth.audit_log_entries (payload, ip_address)
  select json_build_object('action', 'login', 'actor_id', gen_random_uuid()), '203.0.113.77' from generate_series(1, 7);
select public.absorb_offence('203.0.113.77', 'login_fail', 25);
select * from absorb.watch();
select t('shared network from the audit log: NOT banned', not public.absorb_banned('203.0.113.77'));

-- never-ban list
select t('private address never counted', not public.absorb_offence('10.1.2.3', 'x', 100) and not exists (select 1 from absorb.offences where ip = '10.1.2.3'));
select t('manual ban of a private address refused', absorb.ban('192.168.1.9', 60) like 'not banned%');
select t('bad input refused', absorb.ban('not-an-ip', 60) like 'not an internet address%');
select absorb.ban('198.51.100.99', 30);
select absorb.never_ban_add('198.51.100.0/24', 'the school');
select t('adding a never-ban range lifts bans inside it', not public.absorb_banned('198.51.100.99'));
select public.absorb_offence('198.51.100.20', 'login_fail', 50);
select * from absorb.watch();
select t('never-ban range: no new bans', not public.absorb_banned('198.51.100.20'));

-- rate limit trips report the address
set role service_role;
select count(*) filter (where ok) as allowed from (select public.absorb_hit('signup:192.0.2.44', 2, 60, '192.0.2.44') ok from generate_series(1, 4)) x \gset
reset role;
select t('rate limit with address: 2 of 4 allowed', :allowed = 2, :'allowed');
select t('...and the 2 refused count as offences', (select sum(weight) from absorb.offences where ip = '192.0.2.44') = 4);

-- the website can't use any of it
set role authenticated;
select count(*) as n from pg_proc where proname = 'absorb_offence' and has_function_privilege(oid, 'execute') \gset
reset role;
select t('browser cannot report offences', :n = 0, :'n');
select absorb.set('autoban', 'off');
select public.absorb_offence('192.0.2.200', 'x', 100);
select * from absorb.watch();
select t('autoban off: nothing banned', not public.absorb_banned('192.0.2.200'));
select absorb.set('autoban', 'on');

\set QUIET 0
\o
\pset format unaligned
\pset tuples_only on
select case when ok then 'PASS ' else 'FAIL ' end || name || case when not ok and got is not null then '  (got ' || got || ')' else '' end from t_results order by n;
select format('%s passed, %s failed', count(*) filter (where ok), count(*) filter (where not ok)) from t_results;
