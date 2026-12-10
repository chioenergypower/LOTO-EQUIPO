-- 98 · Facturas: tipo de alojamiento (AT / VUT) y código del Registro de Turismo de Andalucía en cada factura (Chio, 10/12/2026)
-- «Los nuestros son los AT y los otros son viviendas de uso turístico, los VUT, y tendrán que aparecer así en la factura;
--  recoge todos los códigos de todos los apartamentos para que todo sea lo más legal posible.»
-- Fuente: public.apartamentos_ficha (tipo_registro, codigo_registro), comprobada el 10/12 con la web lotogroupsierranevada.com:
-- coinciden todos los pisos que salen en la web (Amanecer, Edén y Blossom = AT; el resto de propietarios = VUT).
--  · fac_facturas.alojamiento (jsonb {tipo, codigo}): se fija AL EMITIR (la factura no cambia después si cambia la ficha).
--    Las rectificativas copian el de su factura original.
--  · Las 18 facturas emitidas el 10/12 se completan con su tipo y código (3 ya entregadas: no cambia importe ni número, solo la descripción).
-- Nada se borra.

alter table privado.fac_facturas add column if not exists alojamiento jsonb;
comment on column privado.fac_facturas.alojamiento is 'Tipo de alojamiento (AT/VUT) y código del Registro de Turismo de Andalucía, fijado al emitir (sql/98).';

create or replace function privado.fac_alojamiento(p_piso text) returns jsonb
language sql stable security definer set search_path to 'public', 'privado' as $f$
  select case
           when a.tipo_registro = 'AT' or a.codigo_registro ~ '^A/' then jsonb_build_object('tipo', 'AT', 'codigo', a.codigo_registro)
           when a.codigo_registro ~ '^(VFT|VUT)/' then jsonb_build_object('tipo', 'VUT', 'codigo', a.codigo_registro)
         end
    from public.apartamentos_ficha a
   where lower(a.id) = lower(p_piso)
   limit 1
$f$;
revoke all on function privado.fac_alojamiento(text) from public, anon, authenticated;

do $$
declare d text;
begin
  d := pg_get_functiondef('privado.fac_emitir(bigint)'::regprocedure);
  d := replace(d, 'emitida = now(), destinatario = d,', 'emitida = now(), destinatario = d, alojamiento = coalesce(o.alojamiento, privado.fac_alojamiento(f.piso)),');
  if d !~ 'fac_alojamiento\(f.piso\)' then raise exception 'sql/98: fac_emitir no encaja'; end if;
  execute d;

  d := pg_get_functiondef('privado.fac_json(bigint)'::regprocedure);
  d := replace(d, '''pct'', coalesce(f.pct, 100),', '''pct'', coalesce(f.pct, 100), ''alojamiento'', f.alojamiento,');
  if d !~ '''alojamiento'', f.alojamiento' then raise exception 'sql/98: fac_json no encaja'; end if;
  execute d;
end $$;

-- las ya emitidas (todas del 10/12)
update privado.fac_facturas f set alojamiento = privado.fac_alojamiento(f.piso)
 where f.estado = 'emitida' and f.alojamiento is null;
