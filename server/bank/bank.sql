-- The Launchpad Bank (Shop): Pounds in savings and shares, a credit card, loans and a credit score.
-- Safe to run again. Every money move takes the same per-person lock the rest of the Shop uses.
--
-- Credit score: 300-850, everyone starts at 600.
--   paid on time +15 · paid during the grace days +5 · bill goes late -40 · debt collected -80
-- Card: spend in the Shop beyond your pence, up to (score-300) x 20p. A bill every Monday for last
--   week's spending, due the next Monday.
-- Loans: up to (score-300) x 40p, for 1-4 weeks, 10% interest a week. One loan at a time.
-- Late: when a bill passes its due time it goes into 2 grace days: +10% interest, and you can't spend
--   anything until it's paid. After the grace days it's collected: pence, then saved pence, then
--   Pounds (40p each), then saved Pounds, then items - rarest first - until it's covered.
--   Anything still owed after that is written off, and you can't borrow for 14 days.
-- Reminders: from 5 days before a bill is due, every day and every time you sign in.
begin;

-- ---------- Pounds in savings (1% a week, at most 3 Pounds a week) ----------
alter table public.savings add column if not exists bal_pounds bigint not null default 0;
alter table public.savings add column if not exists low_pounds bigint not null default 0;

create or replace function public.savings_accrue(u uuid) returns void
language plpgsql security definer set search_path = public as $$
declare s savings%rowtype; cur date := london_week(); weeks bigint; i bigint; ip bigint; k bigint;
begin
  select * into s from savings where user_id = u for update;
  if not found or s.wk >= cur then return; end if;
  weeks := least((cur - s.wk) / 7, 12);
  for k in 1..weeks loop
    i := least(100, floor((case when k = 1 then s.low else s.bal end) * 0.01));
    if i > 0 then
      s.bal := s.bal + i;
      insert into savings_log (user_id, kind, amount, at) values (u, 'interest', i, (s.wk + 7 * k)::timestamp at time zone 'Europe/London');
    end if;
    ip := least(3, floor((case when k = 1 then s.low_pounds else s.bal_pounds end) * 0.01));
    if ip > 0 then
      s.bal_pounds := s.bal_pounds + ip;
      insert into savings_log (user_id, kind, amount, at) values (u, 'interest£', ip, (s.wk + 7 * k)::timestamp at time zone 'Europe/London');
    end if;
  end loop;
  update savings set bal = s.bal, low = s.bal, bal_pounds = s.bal_pounds, low_pounds = s.bal_pounds, wk = cur where user_id = u;
end $$;

create or replace function public.pounds_bal(u uuid) returns bigint language sql stable security definer set search_path = public as $$
  select coalesce(sum(amount), 0)::bigint from pounds_ledger where user_id = u $$;

create or replace function public.savings_move_pounds(u uuid, amt bigint) returns json
language plpgsql security definer set search_path = public as $$
declare have bigint; s savings%rowtype; k text := ':' || txid_current() || ':' || extract(epoch from clock_timestamp());
begin
  if amt is null or amt = 0 or abs(amt) > 1000000000000000 then return json_build_object('error', 'How many Pounds?'); end if;
  perform pg_advisory_xact_lock(hashtext('pounds:' || u::text));
  insert into savings (user_id) values (u) on conflict do nothing;
  perform savings_accrue(u);
  select * into s from savings where user_id = u for update;
  if amt > 0 then
    have := pounds_bal(u);
    if have < amt then return json_build_object('error', format('You have %s Launchpad Pounds to put in.', have)); end if;
    insert into pounds_ledger (user_id, key, amount) values (u, 'save' || k, -amt);
    update savings set bal_pounds = bal_pounds + amt where user_id = u;
    insert into savings_log (user_id, kind, amount) values (u, 'in£', amt);
  else
    if s.bal_pounds < -amt then return json_build_object('error', format('You have %s Pounds saved.', s.bal_pounds)); end if;
    insert into pounds_ledger (user_id, key, amount) values (u, 'unsave' || k, -amt);
    update savings set bal_pounds = bal_pounds + amt, low_pounds = least(low_pounds, bal_pounds + amt) where user_id = u;
    insert into savings_log (user_id, kind, amount) values (u, 'out£', -amt);
  end if;
  return json_build_object('ok', true);
end $$;

-- ---------- shares bought with Pounds ----------
create table if not exists public.stock_holdings_pounds (
  user_id uuid not null, sym text not null, shares bigint not null default 0, spent bigint not null default 0,
  primary key (user_id, sym));
alter table public.stock_holdings_pounds enable row level security;
alter table public.stock_trades add column if not exists cur text not null default 'p';

create or replace function public.stock_trade_pounds(u uuid, s text, n integer, price bigint) returns json
language plpgsql security definer set search_path = public as $$
declare have bigint; held bigint; spent0 bigint; amt bigint; costpart bigint; k text := ':' || txid_current() || ':' || extract(epoch from clock_timestamp());
begin
  if n is null or n = 0 or abs(n) > 100000000 then return json_build_object('error', 'How many shares? (1 to 100,000,000)'); end if;
  if price is null or price < 1 then return json_build_object('error', 'No price just now.'); end if;
  amt := n::bigint * price;
  if abs(amt) > 1000000000000000 then return json_build_object('error', 'That''s too big a deal.'); end if;
  perform pg_advisory_xact_lock(hashtext('pounds:' || u::text));
  insert into stock_holdings_pounds (user_id, sym) values (u, s) on conflict do nothing;
  select shares, spent into held, spent0 from stock_holdings_pounds where user_id = u and sym = s for update;
  if n > 0 then
    have := pounds_bal(u);
    if have < amt then return json_build_object('error', 'need', 'need', amt, 'have', have); end if;
    insert into pounds_ledger (user_id, key, amount) values (u, 'stock:' || s || k, -amt);
    update stock_holdings_pounds set shares = shares + n, spent = spent + amt where user_id = u and sym = s;
    insert into stock_trades (user_id, sym, shares, price, cur) values (u, s, n, price, '£');
  else
    if held < -n then return json_build_object('error', 'few', 'held', held); end if;
    costpart := case when held + n = 0 then spent0 else round(spent0::numeric * (-n) / held)::bigint end;
    insert into pounds_ledger (user_id, key, amount) values (u, 'stock:' || s || k, -amt);
    update stock_holdings_pounds set shares = shares + n, spent = spent0 - costpart where user_id = u and sym = s;
    insert into stock_trades (user_id, sym, shares, price, profit, cur) values (u, s, n, price, -amt - costpart, '£');
  end if;
  return json_build_object('ok', true, 'pounds', pounds_bal(u));
end $$;

-- ---------- the bank ----------
create table if not exists public.bank (
  user_id      uuid primary key,
  score        int not null default 600 check (score between 300 and 850),
  last_bill_wk date,
  no_credit_until timestamptz,          -- after a debt couldn't be covered: no card or loans until then
  created      timestamptz not null default now()
);
create table if not exists public.bank_charges (       -- card spending not billed yet (bill_id null)
  id bigserial primary key, user_id uuid not null, amount bigint not null check (amount > 0),
  what text, at timestamptz not null default now(), bill_id bigint);
create index if not exists bank_charges_open on public.bank_charges (user_id) where bill_id is null;
create table if not exists public.bank_bills (
  id          bigserial primary key,
  user_id     uuid not null,
  kind        text not null check (kind in ('card', 'loan')),
  amount      bigint not null check (amount >= 0),   -- still owed
  principal   bigint not null default 0,             -- what was borrowed / spent
  created     timestamptz not null default now(),
  due_at      timestamptz not null,
  grace_until timestamptz,
  status      text not null default 'open' check (status in ('open', 'grace', 'paid', 'collected')),
  closed      timestamptz,
  note        text);
create index if not exists bank_bills_user on public.bank_bills (user_id, status);
create table if not exists public.bank_log (
  id bigserial primary key, user_id uuid not null, at timestamptz not null default now(),
  kind text not null, amount bigint, score int, note text);
create index if not exists bank_log_user on public.bank_log (user_id, at desc);
alter table public.bank enable row level security;
alter table public.bank_charges enable row level security;
alter table public.bank_bills enable row level security;
alter table public.bank_log enable row level security;
-- (no policies: only the Shop's server code reads and writes these)

create or replace function public.bank_score_add(u uuid, d int) returns int
language sql security definer set search_path = public as $$
  update bank set score = greatest(300, least(850, score + d)) where user_id = u returning score $$;
create or replace function public.bank_card_limit(sc int) returns bigint language sql immutable as $$ select greatest(0, (sc - 300) * 20)::bigint $$;
create or replace function public.bank_loan_limit(sc int) returns bigint language sql immutable as $$ select greatest(0, (sc - 300) * 40)::bigint $$;
create or replace function public.bank_locked(u uuid) returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from bank_bills where user_id = u and status = 'grace') $$;

-- Brings someone's bank up to date: makes Monday's card bill, moves overdue bills into the grace days.
-- Returns the bills whose grace days are over (the Shop then collects them with bank_collect).
create or replace function public.bank_tick(u uuid) returns json
language plpgsql security definer set search_path = public as $$
declare b bank%rowtype; wk date := london_week(); wk_start timestamptz; tot bigint; bid bigint; r record; due json;
begin
  perform pg_advisory_xact_lock(hashtext('pounds:' || u::text));
  insert into bank (user_id) values (u) on conflict do nothing;
  select * into b from bank where user_id = u for update;
  wk_start := wk::timestamp at time zone 'Europe/London';
  -- Monday: bill everything spent on the card before this week
  if b.last_bill_wk is null or b.last_bill_wk < wk then
    select coalesce(sum(amount), 0) into tot from bank_charges where user_id = u and bill_id is null and at < wk_start;
    if tot > 0 then
      insert into bank_bills (user_id, kind, amount, principal, due_at, note)
      values (u, 'card', tot, tot, (wk + 7)::timestamp at time zone 'Europe/London', 'Card spending up to ' || to_char(wk - 1, 'DD Mon'))
      returning id into bid;
      update bank_charges set bill_id = bid where user_id = u and bill_id is null and at < wk_start;
      insert into bank_log (user_id, kind, amount, note) values (u, 'bill', tot, 'Card bill');
    end if;
    update bank set last_bill_wk = wk where user_id = u;
  end if;
  -- past due: 2 grace days, +10%, score -40
  for r in select * from bank_bills where user_id = u and status = 'open' and due_at <= now() for update loop
    update bank_bills set status = 'grace', grace_until = r.due_at + interval '2 days',
           amount = r.amount + ceil(r.amount * 0.10)::bigint where id = r.id;
    insert into bank_log (user_id, kind, amount, score, note)
    values (u, 'late', ceil(r.amount * 0.10)::bigint, bank_score_add(u, -40), initcap(r.kind) || ' payment is late: +10% and no spending until it''s paid');
  end loop;
  select coalesce(json_agg(json_build_object('id', id, 'kind', kind, 'amount', amount) order by id), '[]'::json) into due
    from bank_bills where user_id = u and status = 'grace' and grace_until <= now();
  return json_build_object('collect', due, 'locked', bank_locked(u));
end $$;

-- Pay a bill (all of it, or part) from your pence.
create or replace function public.bank_pay(u uuid, bid bigint, amt bigint) returns json
language plpgsql security definer set search_path = public as $$
declare bl bank_bills%rowtype; have bigint; pay bigint; sc int;
begin
  perform pg_advisory_xact_lock(hashtext('pounds:' || u::text));
  select * into bl from bank_bills where id = bid and user_id = u and status in ('open', 'grace') for update;
  if not found then return json_build_object('error', 'That bill is already closed.'); end if;
  pay := least(coalesce(amt, bl.amount), bl.amount);
  if pay < 1 then return json_build_object('error', 'How much?'); end if;
  select pts into have from levelup_progress where user_id = u for update;
  if coalesce(have, 0) < pay then return json_build_object('error', format('You have %sp - pay part of it, or take some out of savings first.', coalesce(have, 0))); end if;
  perform set_config('hl.why', 'bank:pay', true);
  update levelup_progress set pts = pts - pay where user_id = u;
  update bank_bills set amount = amount - pay where id = bid;
  if bl.amount - pay = 0 then
    update bank_bills set status = 'paid', closed = now() where id = bid;
    sc := bank_score_add(u, case when bl.status = 'open' then 15 else 5 end);
    insert into bank_log (user_id, kind, amount, score, note) values (u, 'paid', pay, sc,
      initcap(bl.kind) || case when bl.status = 'open' then ' paid on time' else ' paid in the grace days' end);
  else
    insert into bank_log (user_id, kind, amount, note) values (u, 'part', pay, 'Paid part of a ' || bl.kind);
  end if;
  return json_build_object('ok', true, 'left', bl.amount - pay);
end $$;

-- Buy a Shop item with the card (the pence part goes on the card; a Pounds part is paid as usual).
create or replace function public.bank_card_buy(u uuid, it text, pence bigint, pounds bigint, cap integer) returns json
language plpgsql security definer set search_path = public as $$
declare b bank%rowtype; s bigint; bal bigint; cur jsonb; used bigint;
begin
  pence := coalesce(pence, 0); pounds := coalesce(pounds, 0);
  if pence < 1 then return json_build_object('error', 'Only pence can go on the card.'); end if;
  perform pg_advisory_xact_lock(hashtext('pounds:' || u::text));
  insert into bank (user_id) values (u) on conflict do nothing;
  select * into b from bank where user_id = u;
  if bank_locked(u) then return json_build_object('error', 'Pay your overdue bank bill first.'); end if;
  if b.no_credit_until > now() then return json_build_object('error', 'Your card is stopped until ' || to_char(b.no_credit_until at time zone 'Europe/London', 'DD Mon') || '.'); end if;
  select coalesce((select sum(amount) from bank_charges where user_id = u and bill_id is null), 0)
       + coalesce((select sum(amount) from bank_bills where user_id = u and kind = 'card' and status in ('open', 'grace')), 0) into used;
  if used + pence > bank_card_limit(b.score) then
    return json_build_object('error', format('That''s over your card limit: %sp left to spend.', greatest(0, bank_card_limit(b.score) - used)));
  end if;
  if cap is not null then
    insert into shop_stock (item) values (it) on conflict (item) do nothing;
    select sold into s from shop_stock where item = it for update;
    if s >= cap then return json_build_object('error', 'Sold out - every copy has been bought!', 'soldOut', true); end if;
  end if;
  insert into profile_look (user_id, look, owned) values (u, '{}'::jsonb, '[]'::jsonb) on conflict (user_id) do nothing;
  select owned into cur from profile_look where user_id = u for update;
  if coalesce(cur, '[]'::jsonb) ? it then return json_build_object('error', 'You already have that one.'); end if;
  if pounds > 0 then
    bal := pounds_bal(u);
    if bal < pounds then return json_build_object('error', format('You need %s more Launchpad Pounds.', pounds - bal)); end if;
    insert into pounds_ledger (user_id, key, amount) values (u, 'buy:' || it || ':' || txid_current(), -pounds);
  end if;
  insert into bank_charges (user_id, amount, what) values (u, pence, it);
  if cap is not null then update shop_stock set sold = sold + 1 where item = it; end if;
  update profile_look set owned = coalesce(owned, '[]'::jsonb) || to_jsonb(it), updated = now() where user_id = u;
  insert into bank_log (user_id, kind, amount, note) values (u, 'card', pence, it);
  return json_build_object('ok', true);
end $$;

-- Take a loan: the pence arrive now; amount x 1.1^weeks is due in `weeks` weeks.
create or replace function public.bank_loan(u uuid, amt bigint, weeks int) returns json
language plpgsql security definer set search_path = public as $$
declare b bank%rowtype; owed bigint;
begin
  if weeks is null or weeks < 1 or weeks > 4 then return json_build_object('error', 'Pick 1 to 4 weeks.'); end if;
  if amt is null or amt < 10 then return json_build_object('error', 'Borrow at least 10p.'); end if;
  perform pg_advisory_xact_lock(hashtext('pounds:' || u::text));
  insert into bank (user_id) values (u) on conflict do nothing;
  select * into b from bank where user_id = u;
  if bank_locked(u) then return json_build_object('error', 'Pay your overdue bank bill first.'); end if;
  if b.no_credit_until > now() then return json_build_object('error', 'No loans until ' || to_char(b.no_credit_until at time zone 'Europe/London', 'DD Mon') || '.'); end if;
  if exists (select 1 from bank_bills where user_id = u and kind = 'loan' and status in ('open', 'grace')) then
    return json_build_object('error', 'Pay back your loan before taking another.');
  end if;
  if amt > bank_loan_limit(b.score) then return json_build_object('error', format('With your credit score you can borrow up to %sp.', bank_loan_limit(b.score))); end if;
  owed := ceil(amt * power(1.10, weeks))::bigint;
  insert into levelup_progress (user_id, pts, xp, data, owned, wear, updated) values (u, 0, 0, '{}'::jsonb, '[]'::jsonb, '{}'::jsonb, now())
    on conflict (user_id) do nothing;
  perform set_config('hl.why', 'bank:loan', true);
  update levelup_progress set pts = pts + amt where user_id = u;
  insert into bank_bills (user_id, kind, amount, principal, due_at, note)
  values (u, 'loan', owed, amt, now() + make_interval(days => 7 * weeks), format('Loan of %sp for %s week%s', amt, weeks, case when weeks = 1 then '' else 's' end));
  insert into bank_log (user_id, kind, amount, note) values (u, 'loan', amt, format('Borrowed %sp, %sp to pay back', amt, owed));
  return json_build_object('ok', true, 'owed', owed);
end $$;

-- Collect a bill whose grace days are over. items: [{"id":..., "value": pence, "lim": bool}] rarest first.
create or replace function public.bank_collect(u uuid, bid bigint, items jsonb) returns json
language plpgsql security definer set search_path = public as $$
declare bl bank_bills%rowtype; left_ bigint; t bigint; have bigint; sv savings%rowtype; p bigint; x jsonb; took text[] := '{}'; sc int;
begin
  perform pg_advisory_xact_lock(hashtext('pounds:' || u::text));
  select * into bl from bank_bills where id = bid and user_id = u and status = 'grace' and grace_until <= now() for update;
  if not found then return json_build_object('ok', false); end if;
  left_ := bl.amount;
  perform set_config('hl.why', 'bank:collect', true);
  -- 1. pence
  select pts into have from levelup_progress where user_id = u for update;
  t := least(left_, greatest(coalesce(have, 0), 0));
  if t > 0 then update levelup_progress set pts = pts - t where user_id = u; left_ := left_ - t; took := took || (t || 'p'); end if;
  -- 2. saved pence
  select * into sv from savings where user_id = u for update;
  if left_ > 0 and found and sv.bal > 0 then
    t := least(left_, sv.bal);
    update savings set bal = bal - t, low = least(low, bal - t) where user_id = u;
    insert into savings_log (user_id, kind, amount) values (u, 'bank', t);
    left_ := left_ - t; took := took || (t || 'p saved');
  end if;
  -- 3. Pounds (40p each), then 4. saved Pounds
  if left_ > 0 then
    p := least(ceil(left_ / 40.0)::bigint, greatest(pounds_bal(u), 0));
    if p > 0 then
      insert into pounds_ledger (user_id, key, amount) values (u, 'bank:' || bid || ':' || txid_current(), -p);
      left_ := greatest(0, left_ - p * 40); took := took || (p || ' Pounds');
    end if;
  end if;
  if left_ > 0 and sv.user_id is not null then
    select bal_pounds into p from savings where user_id = u;
    p := least(ceil(left_ / 40.0)::bigint, coalesce(p, 0));
    if p > 0 then
      update savings set bal_pounds = bal_pounds - p, low_pounds = least(low_pounds, bal_pounds - p) where user_id = u;
      insert into savings_log (user_id, kind, amount) values (u, 'bank£', p);
      left_ := greatest(0, left_ - p * 40); took := took || (p || ' saved Pounds');
    end if;
  end if;
  -- 5. items, rarest first
  for x in select * from jsonb_array_elements(coalesce(items, '[]'::jsonb)) loop
    exit when left_ <= 0;
    if (item_return(u, x ->> 'id', coalesce((x ->> 'lim')::boolean, false)) ->> 'ok') = 'true' then
      left_ := greatest(0, left_ - greatest(coalesce((x ->> 'value')::bigint, 0), 1));
      took := took || (x ->> 'id');
    end if;
  end loop;
  update bank_bills set status = 'collected', closed = now(), amount = left_,
         note = coalesce(note, '') || ' · collected: ' || array_to_string(took, ', ') || case when left_ > 0 then format(' · %sp written off', left_) else '' end
   where id = bid;
  sc := bank_score_add(u, -80);
  if left_ > 0 then update bank set no_credit_until = now() + interval '14 days' where user_id = u; end if;
  insert into bank_log (user_id, kind, amount, score, note) values (u, 'collected', bl.amount - left_, sc,
    'Overdue ' || bl.kind || ' collected: ' || array_to_string(took, ', '));
  return json_build_object('ok', true, 'took', to_json(took), 'written_off', left_);
end $$;

-- Everything the Shop's bank page and the reminders need.
create or replace function public.bank_status(u uuid) returns json
language plpgsql security definer set search_path = public as $$
declare b bank%rowtype; used bigint; unbilled bigint;
begin
  insert into bank (user_id) values (u) on conflict do nothing;
  select * into b from bank where user_id = u;
  select coalesce(sum(amount), 0) into unbilled from bank_charges where user_id = u and bill_id is null;
  select unbilled + coalesce(sum(amount), 0) into used from bank_bills where user_id = u and kind = 'card' and status in ('open', 'grace');
  return json_build_object(
    'score', b.score, 'cardLimit', bank_card_limit(b.score), 'cardUsed', used, 'unbilled', unbilled,
    'loanLimit', bank_loan_limit(b.score), 'noCreditUntil', b.no_credit_until, 'locked', bank_locked(u),
    'bills', (select coalesce(json_agg(json_build_object('id', id, 'kind', kind, 'amount', amount, 'principal', principal,
                'due', due_at, 'graceUntil', grace_until, 'status', status, 'note', note) order by due_at), '[]'::json)
              from bank_bills where user_id = u and status in ('open', 'grace')),
    'reminders', (select coalesce(json_agg(json_build_object('id', id, 'kind', kind, 'amount', amount, 'due', due_at,
                'graceUntil', grace_until, 'status', status) order by due_at), '[]'::json)
              from bank_bills where user_id = u and (status = 'grace' or (status = 'open' and due_at <= now() + interval '5 days'))),
    'log', (select coalesce(json_agg(l order by l.at desc), '[]'::json) from
              (select kind, amount, score, note, at from bank_log where user_id = u order by at desc limit 15) l));
end $$;

-- only the Shop's server code (service role) may call any of these
do $$ declare f text; begin
  foreach f in array array['savings_move_pounds(uuid,bigint)', 'stock_trade_pounds(uuid,text,integer,bigint)', 'bank_score_add(uuid,int)',
    'bank_locked(uuid)', 'bank_tick(uuid)', 'bank_pay(uuid,bigint,bigint)', 'bank_card_buy(uuid,text,bigint,bigint,integer)',
    'bank_loan(uuid,bigint,int)', 'bank_collect(uuid,bigint,jsonb)', 'bank_status(uuid)', 'pounds_bal(uuid)', 'savings_accrue(uuid)'] loop
    execute format('revoke all on function public.%s from public', f);
    if exists (select 1 from pg_roles where rolname = 'anon') then execute format('revoke all on function public.%s from anon, authenticated', f); end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then execute format('grant execute on function public.%s to service_role', f); end if;
  end loop;
end $$;

commit;
