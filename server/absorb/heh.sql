-- HWL Absorb settings for the Homework Launchpad (HEH-Live). Safe to run again.
-- Guards only GIFTS (the 23 Nov hole), never shop spending, trades or market sales.
--   pence: levelup_progress.pts when the change is a gift (grant_points sets hl.why = 'gift')
--   Pounds: pounds_ledger rows keyed gift:N (grant_pounds)
-- A gift over 1,000,000 needs pre-approval (givepoints does it after the secret admin password).
select absorb.guard('public.levelup_progress', 'pts', owner_col => 'user_id', max_step => 1000000, max_per_hour => 5000000,
                    only_if => $$current_setting('hl.why', true) = 'gift'$$, alarm_per_hour => 20000000);
select absorb.guard('public.pounds_ledger', 'amount', owner_col => 'user_id', mode => 'ledger', max_step => 1000000,
                    max_per_hour => 5000000, only_if => $$key like 'gift:%'$$, alarm_per_hour => 20000000);
-- School accounts: admin sign-ins end after 8 hours (a forgotten login at school stops working by the evening)
select absorb.set('admin_session_hours', '8');
select absorb.set('admin_session_match', '%@hatchend.harrow.sch.uk');

-- 0.3 auto-ban: every wrong password ("Sign in with Chausima" records them in login_tries) is an
-- offence worth 2 points; 20 points in 15 minutes from one address = a timed firewall ban.
-- The school's address is never banned: hundreds of pupils sign in from it (shared_ip_users).
create or replace function public.heh_login_try_offence() returns trigger
language plpgsql security definer set search_path = public, pg_temp as $$
begin
  perform public.absorb_offence(new.ip, 'wrong_password', 2, new.account);
  return new;
exception when others then return new;   -- never let Absorb break signing in
end $$;
revoke all on function public.heh_login_try_offence() from public;
do $$ begin
  if to_regclass('public.login_tries') is not null then
    execute 'drop trigger if exists heh_absorb_offence on public.login_tries';
    execute 'create trigger heh_absorb_offence after insert on public.login_tries for each row execute function public.heh_login_try_offence()';
  end if;
end $$;
select absorb.set('ban_points', '20');
select absorb.set('shared_ip_users', '5');
