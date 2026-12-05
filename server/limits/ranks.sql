-- Who's who for limits: 'admin' (unlimited everything), 'priority' (higher limits), or 'normal'.
-- Admins: the owner and enabled extra admins (the same test Launchpad AI already uses, suite_exempt).
-- Priority: helpers, Verified pupils (game_verified) and the two testers (the same people Remix and Game Maker treat as priority).
alter table public.hw_settings add column if not exists priority_x integer not null default 3;   -- priority limits = normal x this

create or replace function public.hwl_rank(u uuid) returns text
language plpgsql stable security definer set search_path = public as $$
declare em text;
begin
  if u is null then return 'normal'; end if;
  if public.suite_exempt(u) then return 'admin'; end if;
  select lower(email) into em from auth.users where id = u;
  if em in ('26paaa@hatchend.harrow.sch.uk', '26pash@hatchend.harrow.sch.uk')
     or exists (select 1 from public.helpers where lower(email) = em)
     or exists (select 1 from public.game_verified where user_id = u) then
    return 'priority';
  end if;
  return 'normal';
end $$;

create or replace function public.hwl_x(u uuid) returns integer
language sql stable security definer set search_path = public as $$
  select case when public.hwl_rank(u) = 'priority' then greatest(1, coalesce((select priority_x from hw_settings where id = 1), 3)) else 1 end
$$;

create or replace function public.hwl_my_rank() returns text
language sql stable security definer set search_path = public as $$ select public.hwl_rank(auth.uid()) $$;

revoke all on function public.hwl_rank(uuid) from public, anon, authenticated;
revoke all on function public.hwl_x(uuid) from public, anon, authenticated;
do $$ begin
  -- Launchpad AI's own functions run as their owner, so that owner has to be able to ask too
  execute 'grant execute on function public.hwl_rank(uuid) to service_role, postgres';
  execute 'grant execute on function public.hwl_x(uuid) to service_role, postgres';
  if exists (select 1 from pg_roles where rolname = 'supabase_admin') then
    execute 'grant execute on function public.hwl_rank(uuid) to supabase_admin';
    execute 'grant execute on function public.hwl_x(uuid) to supabase_admin';
  end if;
end $$;
revoke all on function public.hwl_my_rank() from public, anon;
grant execute on function public.hwl_my_rank() to authenticated;

notify pgrst, 'reload schema';   -- so the API keys service can ask hwl_rank straight away
