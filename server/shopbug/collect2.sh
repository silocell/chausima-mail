#!/usr/bin/env bash
# Read-only, part 2: who can make Pounds/pence appear, who got them, and who asked for them.
# Changes nothing. Makes ~/hwlbug2.tgz.   Run as opc:  bash collect2.sh
D=/tmp/hwlbug2; sudo rm -rf $D; mkdir -p $D
F=/home/opc/supabase/volumes/functions
for f in givepoints schooladmin tables quicklogin main gamesaccess; do sudo cp $F/$f/index.ts $D/$f.ts 2>/dev/null || echo "no $f" >> $D/missing.txt; done
sudo ls -la $F/givepoints > $D/givepoints-dir.txt 2>&1
Q() { echo "=== $1" >> $D/db.txt; sudo docker exec supabase-db psql -U supabase_admin -d postgres -P pager=off -c "$1" >> $D/db.txt 2>&1 < /dev/null; }

# 1. Which money functions can the browser call directly (anon / signed-in)?
Q "select p.proname, pg_get_function_identity_arguments(p.oid) args, p.prosecdef definer, has_function_privilege('anon', p.oid, 'EXECUTE') anon, has_function_privilege('authenticated', p.oid, 'EXECUTE') signed_in from pg_proc p where p.pronamespace='public'::regnamespace and p.prosecdef order by 5 desc, 4 desc, 1"

# 2. The money functions themselves
for fn in grant_pounds grant_points take_pounds take_points pence_give pence_refund pence_spend pounds_spend profile_spend give_item claim_item item_return stock_trade stock_roll savings_move savings_accrue market_buy trade_accept trade_move trade_undo advent_open play_pence play_buy start_bonus levelup_save learn_pence shop_buy shop_buy2 refund_ai pound_tally; do
  Q "select pg_get_functiondef(p.oid) from pg_proc p where p.pronamespace='public'::regnamespace and p.proname='$fn'"
done

# 3. Every gift, and every balance (Pounds = sum of the ledger; pence = levelup_progress.pts)
Q "select * from public.pounds_grants order by id"
Q "select * from public.points_grants order by id"
Q "select user_id, sum(amount) pounds, count(*) moves from public.pounds_ledger group by 1 order by 2 desc limit 25"
Q "select user_id, pts pence, updated from public.levelup_progress order by pts desc nulls last limit 25"
Q "select user_id, sum(amount) pence_logged from public.pence_log group by 1 order by 2 desc limit 15"
Q "select user_id, bal from public.savings order by bal desc nulls last limit 10"
Q "select user_id, sym, shares from public.stock_holdings order by shares desc limit 15"
Q "select * from public.stock_trades order by abs(shares::numeric*price::numeric) desc limit 25"
Q "select * from public.pence_log where abs(amount) > 100000 order by at limit 60"

# 4. Who those people are (name + email, for the owner only)
Q "select p.id, coalesce(p.name, '') name, u.email, u.created_at::date joined, u.last_sign_in_at from public.profiles p join auth.users u on u.id=p.id where p.id in (select user_id from public.pounds_grants union select user_id from public.points_grants union (select user_id from public.pounds_ledger group by 1 order by sum(amount) desc limit 10) union (select user_id from public.levelup_progress order by pts desc nulls last limit 10))"
Q "select id, email from auth.users where id in (select user_id from public.pounds_grants union select user_id from public.points_grants)"

# 5. Who is an admin
Q "select * from public.extra_admins"
Q "select email, added_at from public.demo_admins"
Q "select * from public.quick_settings"
Q "select email from public.helpers"

# 6. Who asked for gifts: the functions' own logs and the gateway's (times + addresses)
sudo docker logs --since 2026-10-25T00:00:00 supabase-edge-functions 2>&1 | grep -iE "givepoint|gift|grant|pounds" | tail -400 > $D/functions-log.txt
for c in supabase-envoy supabase-kong; do
  sudo docker logs --since 2026-10-25T00:00:00 $c 2>&1 | grep -iE "givepoints|grant_pounds|grant_points|/rpc/" | tail -600 > $D/$c-log.txt
done
sudo journalctl -u caddy --since 2026-10-25 --no-pager 2>/dev/null | grep -iE "givepoints|grant_pounds|grant_points|/rpc/" | tail -400 > $D/caddy-log.txt
ls /var/log/caddy 2>/dev/null > $D/caddy-logfiles.txt && sudo sh -c 'cat /var/log/caddy/*.log 2>/dev/null' | grep -iE "givepoints|grant_pounds|grant_points|/rpc/" | tail -600 > $D/caddy-access.txt

tar czf /home/opc/hwlbug2.tgz -C /tmp hwlbug2 && chmod 644 /home/opc/hwlbug2.tgz && echo PACKED
