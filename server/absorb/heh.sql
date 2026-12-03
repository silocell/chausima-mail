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
