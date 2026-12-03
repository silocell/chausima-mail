#!/usr/bin/env bash
# Read-only: collects the Shop money code + database rules + biggest balances/money moves (ids only) into ~/hwlbug.tgz
# Run as opc:  bash collect.sh
D=/tmp/hwlbug; sudo rm -rf $D; mkdir -p $D
F=/home/opc/supabase/volumes/functions
sudo ls $F > $D/functions.txt
for f in profile levelup admin; do sudo cp $F/$f/index.ts $D/$f.ts 2>/dev/null || echo "no $f" >> $D/functions.txt; done
Q() { echo "=== $1" >> $D/db.txt; sudo docker exec -i supabase-db psql -U supabase_admin -d postgres -P pager=off -c "$1" >> $D/db.txt 2>&1; }
Q "select tablename, policyname, cmd, roles, qual, with_check from pg_policies where schemaname='public' order by 1,2"
Q "select table_name, grantee, string_agg(privilege_type, ',') from information_schema.role_table_grants where table_schema='public' and grantee in ('anon','authenticated') and privilege_type in ('INSERT','UPDATE','DELETE') group by 1,2 order by 1"
Q "select c.relname, c.relrowsecurity from pg_class c where c.relnamespace='public'::regnamespace and c.relkind='r' order by 1"
Q "select table_name, string_agg(column_name||':'||data_type, ', ' order by ordinal_position) from information_schema.columns where table_schema='public' group by 1 order by 1"
Q "select proname, prosecdef from pg_proc where pronamespace='public'::regnamespace order by 1"
Q "select split_part(key,':',1) kind, count(*), max(amount), min(amount), sum(amount) from public.pounds_ledger group by 1 order by 5 desc nulls last"
Q "select * from public.pounds_ledger order by abs(amount) desc limit 40"
# richest 15 in every money-looking column (ids only)
sudo docker exec -i supabase-db psql -U supabase_admin -d postgres -At -c "select format('select %L as col, * from (select %I::text as amount, %s from public.%I order by %I desc nulls last limit 15) x;', table_name||'.'||column_name, column_name, case when exists(select 1 from information_schema.columns c2 where c2.table_schema='public' and c2.table_name=c.table_name and c2.column_name='id') then 'id' else 'null as id' end, table_name, column_name) from information_schema.columns c where table_schema='public' and data_type in ('integer','bigint','numeric','double precision','real') and column_name ~* '(pts|pence|pound|balance|coins|money|bal|saved|shares|cash)'" | while read -r s; do Q "$s"; done
tar czf /home/opc/hwlbug.tgz -C /tmp hwlbug && chmod 644 /home/opc/hwlbug.tgz && echo PACKED
