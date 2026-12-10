-- 106 · Chio 10/12/2026: las facturas de Suite Avalanch las hace SIEMPRE la aplicación (se deja el Excel) y siguen la numeración
--   del Excel: la última presentada es la 005/26 (05/11/2026) → la siguiente es la 006/26. Formato «NNN/AA» (cada año vuelve a 001).
-- · ajustes.propietarios_app.fac_formato_serie: {"SUITEAVA": "NNN/AA"} → fac_emitir arma el número con ese formato.
-- · fac_contador SUITEAVA 2026 = 5.
-- · La estancia del 23/11 al 16/12 YA está facturada en el Excel (005/26): se marca como facturada fuera (factura_externa) para que
--   el programa NO la vuelva a facturar ni se avise al huésped.
-- Nada se borra.

update ajustes set valor = valor || '{"fac_formato_serie": {"SUITEAVA": "NNN/AA"}}'::jsonb where clave = 'propietarios_app';
insert into privado.fac_contador (serie, anio, ultimo) values ('SUITEAVA', 2026, 5)
  on conflict (serie, anio) do update set ultimo = greatest(privado.fac_contador.ultimo, 5);

alter table privado.fac_estancias add column if not exists factura_externa text;
update privado.fac_estancias set estado = 'facturada', aviso_lista = coalesce(aviso_lista, now()), factura_externa = '005/26 (Excel, 05/11/2026)', actualizado = now()
 where propietario = 'suite-avalanch' and entrada = date '2026-11-23' and estado = 'abierta';

do $$ declare d text; begin
  d := pg_get_functiondef('privado.fac_emitir(bigint)'::regprocedure);
  d := replace(d, $x$cod := v_serie || '-' || y || '-' || lpad(n::text, 4, '0');$x$,
                  $x$cod := case coalesce(cfg->'fac_formato_serie'->>v_serie, '')
                   when 'NNN/AA' then lpad(n::text, 3, '0') || '/' || lpad((y % 100)::text, 2, '0')   -- sql/106: Avalanch, como su Excel
                   else v_serie || '-' || y || '-' || lpad(n::text, 4, '0') end;$x$);
  if d !~ 'NNN/AA' then raise exception 'fac_emitir sin cambiar'; end if;
  execute d;
end $$;
