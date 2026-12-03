-- A small school-site economy, like the real one Absorb was built for:
--   public.wallets   one balance per person (coins)
--   public.progress  points, changed by server functions that say why (hl.why = gift / market / spend)
--   public.ledger    Pounds as + and - rows (key 'gift:N', 'market:N:paid', 'spend:...')
insert into auth.users values
  ('00000000-0000-0000-0000-00000000000a', 'owner@site.test'),
  ('00000000-0000-0000-0000-00000000000b', 'pupil@school.test'),
  ('00000000-0000-0000-0000-00000000000c', 'friend@school.test'),
  ('00000000-0000-0000-0000-00000000000d', 'admin@school.test');

create table public.wallets (id uuid primary key, coins bigint not null default 0, note text);
alter table public.wallets enable row level security;
create policy own on public.wallets for all to authenticated using (id = auth.uid()) with check (id = auth.uid());
grant select, insert, update on public.wallets to authenticated;          -- a classic mistake
grant all on public.wallets to service_role;

create table public.progress (user_id uuid primary key, pts bigint not null default 0);
alter table public.progress enable row level security;
grant all on public.progress to service_role;

create table public.ledger (id bigserial primary key, user_id uuid not null, key text not null, amount bigint not null);
alter table public.ledger enable row level security;
grant all on public.ledger to service_role;
grant usage on sequence public.ledger_id_seq to service_role;

insert into public.wallets (id, coins) values
  ('00000000-0000-0000-0000-00000000000b', 100), ('00000000-0000-0000-0000-00000000000c', 100);
insert into public.progress values
  ('00000000-0000-0000-0000-00000000000b', 100), ('00000000-0000-0000-0000-00000000000c', 100);

-- The site's own server functions (security definer, like on the real site).
create function public.gift_pts(u uuid, amt bigint) returns void language plpgsql security definer set search_path = public as $$
begin perform set_config('hl.why', 'gift', true); update public.progress set pts = pts + amt where user_id = u; end $$;
create function public.market_pts(seller uuid, buyer uuid, amt bigint) returns void language plpgsql security definer set search_path = public as $$
begin
  perform set_config('hl.why', 'market', true);
  update public.progress set pts = pts - amt where user_id = buyer;
  update public.progress set pts = pts + amt where user_id = seller;
end $$;
create function public.gift_pounds(u uuid, amt bigint) returns void language plpgsql security definer set search_path = public as $$
begin insert into public.ledger (user_id, key, amount) values (u, 'gift:' || txid_current(), amt); end $$;
grant execute on function public.gift_pts(uuid, bigint), public.market_pts(uuid, uuid, bigint), public.gift_pounds(uuid, bigint) to service_role;
revoke execute on function public.gift_pts(uuid, bigint), public.market_pts(uuid, uuid, bigint), public.gift_pounds(uuid, bigint) from public;

-- Planted holes for the doctor to find
create table public.open_scores (id serial primary key, score int);          -- RLS off, reachable
grant select, insert, update on public.open_scores to anon, authenticated;
create table public.board (id serial primary key, msg text);
alter table public.board enable row level security;
create policy anyone_writes on public.board for insert to anon with check (true);
grant insert on public.board to anon;
create function public.give_coins(u uuid, n int) returns void language sql security definer set search_path = public as $$
  update public.wallets set coins = coins + n where id = u $$;                -- never checks who is calling
grant execute on function public.give_coins(uuid, int) to authenticated;
