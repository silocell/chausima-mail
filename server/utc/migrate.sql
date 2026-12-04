-- Switch every day/week boundary in the Launchpad database from UK time to UTC.
-- Rewrites public functions and column defaults that say 'Europe/London' (nothing else).
-- In winter UK time = UTC, so nothing behaves differently until British Summer Time (28 Mar 2027).
-- install.sh saves the old versions first (undo.sh puts them back).
do $$
declare r record; nf int := 0; nd int := 0;
begin
  for r in select p.oid, p.oid::regprocedure::text sig from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
            where ns.nspname = 'public' and p.prokind in ('f', 'p') and p.prosrc ilike '%Europe/London%' loop
    execute replace(pg_get_functiondef(r.oid), 'Europe/London', 'UTC');
    nf := nf + 1;
  end loop;
  for r in select n.nspname s, c.relname t, a.attname col, pg_get_expr(d.adbin, d.adrelid) e
             from pg_attrdef d join pg_class c on c.oid = d.adrelid join pg_namespace n on n.oid = c.relnamespace
             join pg_attribute a on a.attrelid = d.adrelid and a.attnum = d.adnum
            where n.nspname = 'public' and pg_get_expr(d.adbin, d.adrelid) ilike '%Europe/London%' loop
    execute format('alter table %I.%I alter column %I set default %s', r.s, r.t, r.col, replace(r.e, 'Europe/London', 'UTC'));
    nd := nd + 1;
  end loop;
  raise notice 'switched to UTC: % functions, % column defaults', nf, nd;
end $$;
