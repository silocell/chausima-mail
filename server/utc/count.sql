select (select count(*) from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace where ns.nspname = 'public' and p.prosrc ilike '%Europe/London%')
     + (select count(*) from pg_attrdef d join pg_class c on c.oid = d.adrelid join pg_namespace n on n.oid = c.relnamespace
         where n.nspname = 'public' and pg_get_expr(d.adbin, d.adrelid) ilike '%Europe/London%');
