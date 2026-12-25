-- 211 · 25/12/2026: los arreglos de la app de noviembre de 2026 (con cargo al propietario) se cobran en la liquidación de diciembre.
-- Aplicado en producción con apply_migration.
do $$
declare d text; f text := 'and to_char(pa.cerrado at time zone ''Europe/Madrid'', ''YYYY-MM'') = p_mes and p_mes >= ''2026-12''';
begin
  select pg_get_functiondef(p.oid) into d from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'privado' and p.proname = 'prop_mes_json' and p.pronargs = 2;
  if position('sql/211' in d) > 0 then return; end if;
  if position(f in d) = 0 then raise exception 'prop_mes_json cambió'; end if;
  d := replace(d, f, 'and (to_char(pa.cerrado at time zone ''Europe/Madrid'', ''YYYY-MM'') = p_mes or (p_mes = ''2026-12'' and to_char(pa.cerrado at time zone ''Europe/Madrid'', ''YYYY-MM'') = ''2026-11'')) /* sql/211 */ and p_mes >= ''2026-12''');
  execute d;
end $$;
