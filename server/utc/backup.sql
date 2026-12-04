-- Prints SQL that puts back every public function / column default that mentions Europe/London.
select pg_get_functiondef(p.oid) || ';'
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
 where ns.nspname = 'public' and p.prokind in ('f', 'p') and p.prosrc ilike '%Europe/London%'
union all
select format('alter table %I.%I alter column %I set default %s;', n.nspname, c.relname, a.attname, pg_get_expr(d.adbin, d.adrelid))
  from pg_attrdef d join pg_class c on c.oid = d.adrelid join pg_namespace n on n.oid = c.relnamespace
  join pg_attribute a on a.attrelid = d.adrelid and a.attnum = d.adnum
 where n.nspname = 'public' and pg_get_expr(d.adbin, d.adrelid) ilike '%Europe/London%';
