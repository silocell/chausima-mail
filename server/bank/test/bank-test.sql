\set QUIET 1
\o /dev/null
create table r (n serial, name text, ok boolean, got text);
create function t(a text, b boolean, g text default null) returns void language sql as $$ insert into r(name, ok, got) values (a, coalesce(b,false), g) $$;
\set U '00000000-0000-0000-0000-0000000000aa'
insert into levelup_progress (user_id, pts) values (:'U', 1000);
insert into pounds_ledger (user_id, key, amount) values (:'U', 'start', 100);
insert into profile_look values (:'U', '{}', '["legend-hat","rare-bg","common-tag"]', now());
-- Pounds savings
select savings_move_pounds(:'U', 60)::text as res \gset
select t('save 60 Pounds', (:'res'::json->>'ok') = 'true' and pounds_bal(:'U') = 40 and (select bal_pounds from savings) = 60);
select t('can''t take out more than saved', savings_move_pounds(:'U', -61)->>'error' is not null);
select savings_move_pounds(:'U', -10)::text as res \gset
select t('take 10 out', (:'res'::json->>'ok') = 'true' and pounds_bal(:'U') = 50, pounds_bal(:'U')::text);
update savings set wk = wk - 7, low_pounds = 1000, bal_pounds = 1000, low = 0;
select savings_accrue(:'U');
select t('Pounds interest capped at 3 a week', (select bal_pounds from savings) = 1003, (select bal_pounds from savings)::text);
update savings set bal_pounds = 50, low_pounds = 50;
-- Pounds shares
select stock_trade_pounds(:'U', 'ACME', 2, 10)::text as res \gset
select t('buy shares with Pounds', (:'res'::json->>'ok') = 'true' and pounds_bal(:'U') = 30, pounds_bal(:'U')::text);
select t('can''t sell more than held', stock_trade_pounds(:'U', 'ACME', -3, 10)->>'error' = 'few');
select stock_trade_pounds(:'U', 'ACME', -1, 15)::text as res \gset
select t('sell 1 at a profit', (:'res'::json->>'ok') = 'true' and pounds_bal(:'U') = 45, pounds_bal(:'U')::text);
-- card (score 600 -> limit 6000p)
select bank_card_buy(:'U', 'epic-frame', 5000, 0, null)::text as res \gset
select t('card buy within limit', (:'res'::json->>'ok') = 'true' and (select pts from levelup_progress) = 1000
       and (select owned from profile_look) ? 'epic-frame');
select t('card over the limit refused', bank_card_buy(:'U', 'other', 2000, 0, null)->>'error' like '%card limit%');
-- Monday: last week's spending becomes a bill due next Monday
update bank_charges set at = now() - interval '8 days';
update bank set last_bill_wk = london_week() - 7;
select bank_tick(:'U');
select t('Monday bill made', exists (select 1 from bank_bills where kind = 'card' and amount = 5000 and due_at = (london_week() + 7)::timestamp at time zone 'Europe/London'));
select t('reminder shows within 5 days of due',
  json_array_length(bank_status(:'U')->'reminders') = case when (london_week() + 7)::timestamp at time zone 'Europe/London' <= now() + interval '5 days' then 1 else 0 end);
-- it goes late
update bank_bills set due_at = now() - interval '1 hour';
select bank_tick(:'U');
select t('late: grace, +10%, score -40, locked', (select status from bank_bills) = 'grace' and (select amount from bank_bills) = 5500
  and (select score from bank) = 560 and bank_locked(:'U'));
select t('locked: no card spending', bank_card_buy(:'U', 'x', 10, 0, null)->>'error' like '%overdue%');
select t('locked: no loans', bank_loan(:'U', 100, 1)->>'error' like '%overdue%');
select t('reminder shows during grace', json_array_length(bank_status(:'U')->'reminders') = 1);
update levelup_progress set pts = 6000;
select bank_pay(:'U', (select id from bank_bills), null)::text as res \gset
select t('pay in grace', (:'res'::json->>'ok') = 'true' and (select status from bank_bills) = 'paid'
  and (select score from bank) = 565 and not bank_locked(:'U') and (select pts from levelup_progress) = 500);
-- loans: score 565 -> limit 10600p; 1000p for 2 weeks -> 1210p
select t('loan over limit refused', bank_loan(:'U', 20000, 1)->>'error' like '%up to 10600p%');
select bank_loan(:'U', 1000, 2)::text as res \gset
select t('loan taken', (:'res'::json->>'owed') = '1210' and (select pts from levelup_progress) = 1500);
select t('one loan at a time', bank_loan(:'U', 10, 1)->>'error' like '%Pay back%');
-- loan unpaid past grace: collect pence, saved pence, Pounds, saved Pounds, then rarest items
update levelup_progress set pts = 100; update savings set bal = 50, low = 50, bal_pounds = 2, low_pounds = 2;
update bank_bills set due_at = now() - interval '3 days' where kind = 'loan';
select bank_tick(:'U');
update bank_bills set grace_until = now() - interval '1 minute' where kind = 'loan';
select t('tick lists it for collection', json_array_length(bank_tick(:'U')->'collect') = 1);
select bank_collect(:'U', (select id from bank_bills where kind = 'loan'), '[{"id":"legend-hat","value":300,"lim":false},{"id":"rare-bg","value":200},{"id":"common-tag","value":5}]');
-- owed 1331: 100p + 50p saved + 45 Pounds(1800p) covers it -> no items taken
select t('collected from money first, items kept when money covers it',
  (select status from bank_bills where kind = 'loan') = 'collected' and (select owned from profile_look) ? 'legend-hat'
  and (select pts from levelup_progress) = 0 and (select bal from savings) = 0, (select note from bank_bills where kind = 'loan'));
select t('score -80 after collection', (select score from bank) = 565 - 40 - 80, (select score from bank)::text);
-- now one that money can't cover: items rarest first, rest written off
update bank set score = 700;
select bank_loan(:'U', 600, 1);
update levelup_progress set pts = 0; delete from pounds_ledger where user_id = :'U'; update savings set bal = 0, bal_pounds = 0;
update bank_bills set due_at = now() - interval '3 days' where kind = 'loan' and status = 'open';
select bank_tick(:'U');
update bank_bills set grace_until = now() - interval '1 minute' where status = 'grace';
select bank_collect(:'U', (select id from bank_bills where status = 'grace'), '[{"id":"legend-hat","value":300,"lim":false},{"id":"rare-bg","value":200},{"id":"common-tag","value":5}]');
select t('rarest items taken first', not ((select owned from profile_look) ? 'legend-hat') and not ((select owned from profile_look) ? 'rare-bg')
  and not ((select owned from profile_look) ? 'common-tag') , (select owned::text from profile_look));
select t('rest written off, no credit for 14 days', (select no_credit_until from bank) > now() + interval '13 days'
  and bank_loan(:'U', 10, 1)->>'error' like 'No loans until%');
select t('statement has it all', (select count(*) from bank_log) >= 8);
\o
\pset tuples_only on
\pset format unaligned
select case when ok then 'PASS ' else 'FAIL ' end || name || coalesce('  (got ' || got || ')', '') from r order by n;
select count(*) filter (where ok) || ' passed, ' || count(*) filter (where not ok) || ' failed' from r;
