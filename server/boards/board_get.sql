-- board_get(): the weekly Launchpad leaderboards for board.civilinitiatives.org.
-- Week = Friday 09:00 UTC to the next Friday 09:00 (the boards reset then). Top 50 each, approved accounts only,
-- first name and initial only ("Shiv K."). Signed-in Launchpad users only (pupils' names aren't public).
--   pounds    Pounds earned this week: daily rewards, playing, lucky wins, Level Up... (not admin gifts, refunds,
--             buying back, bank or stock moves)
--   learning  right answers this week (1p each in pence_log, keys 'learn:...')
--   games     each person's best score in each game this week, added up
--   invites   null: the Launchpad doesn't record who invited whom yet
create or replace function public.board_week_start() returns timestamptz
language sql stable as $$
  select (date_trunc('week', (now() at time zone 'UTC') - interval '4 days 9 hours') + interval '4 days 9 hours') at time zone 'UTC'
$$;

create or replace function public.board_name(u uuid) returns text
language sql stable security definer set search_path = public as $$
  select coalesce(
    nullif(trim(split_part(trim(p.name), ' ', 1)
      || case when array_length(regexp_split_to_array(trim(p.name), '\s+'), 1) > 1
              then ' ' || upper(left((regexp_split_to_array(trim(p.name), '\s+'))[array_length(regexp_split_to_array(trim(p.name), '\s+'), 1)], 1)) || '.'
              else '' end), ''),
    'A Launchpad player')
  from profiles p where p.id = u
$$;

create or replace function public.board_get() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  w timestamptz := board_week_start();
  out jsonb;
begin
  if auth.uid() is null then
    raise exception 'sign in to see the boards' using errcode = '42501';
  end if;
  select jsonb_build_object(
    'week_start', w,
    'pounds', coalesce((select jsonb_agg(jsonb_build_object('name', board_name(t.user_id), 'v', t.v) order by t.v desc)
       from (select l.user_id, sum(l.amount) v from pounds_ledger l join profiles p on p.id = l.user_id and p.approved
             where l.at >= w and l.amount > 0
               and l.key !~* '^(gift|admin|grant|give|refund|take|buy|spend|bank|stock|trade|market|reset|fix)'
               and l.key !~* 'refund'
             group by l.user_id order by v desc limit 50) t), '[]'::jsonb),
    'learning', coalesce((select jsonb_agg(jsonb_build_object('name', board_name(t.user_id), 'v', t.v) order by t.v desc)
       from (select l.user_id, sum(l.amount) v from pence_log l join profiles p on p.id = l.user_id and p.approved
             where l.at >= w and l.amount > 0 and l.key like 'learn:%'
             group by l.user_id order by v desc limit 50) t), '[]'::jsonb),
    'games', coalesce((select jsonb_agg(jsonb_build_object('name', board_name(t.user_id), 'v', t.v, 'sub', t.n || case when t.n = 1 then ' game' else ' games' end) order by t.v desc)
       from (select b.user_id, sum(b.best) v, count(*) n
             from (select s.user_id, s.game, max(s.score) best from game_scores s join profiles p on p.id = s.user_id and p.approved
                   where s.made_at >= w group by s.user_id, s.game) b
             group by b.user_id order by v desc limit 50) t), '[]'::jsonb),
    'invites', null
  ) into out;
  return out;
end $$;

revoke all on function public.board_get() from public, anon;
grant execute on function public.board_get() to authenticated;
revoke all on function public.board_name(uuid) from public, anon, authenticated;
