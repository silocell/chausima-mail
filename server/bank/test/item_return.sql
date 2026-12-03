CREATE OR REPLACE FUNCTION public.item_return(u uuid, it text, lim boolean)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare cur jsonb;
begin
  perform pg_advisory_xact_lock(hashtext('pounds:' || u::text));
  select owned into cur from profile_look where user_id = u for update;
  if not coalesce(cur, '[]'::jsonb) ? it then return json_build_object('error', 'They don''t have that.'); end if;
  update profile_look set owned = (select coalesce(jsonb_agg(v), '[]'::jsonb) from jsonb_array_elements_text(owned) v where v <> it), updated = now()
   where user_id = u;
  if lim then update shop_stock set sold = greatest(0, sold - 1) where item = it; end if;
  update market set status = 'gone', closed = now() where seller = u and item = it and status = 'open';
  update trades set status = 'failed', closed = now(), note = 'taken back'
   where status = 'open' and ((from_id = u and give->'items' ? it) or (to_id = u and want->'items' ? it));
  return json_build_object('ok', true);
end $function$;
