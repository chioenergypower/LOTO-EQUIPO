-- 197 · APLICADO 23/12 madrugada con OK de Chio
-- privado.claude_cerrar_reserva ya NO bloquea por faltar datos de factura (>400 €);
-- cierra la reserva y avisa de lo que falta. Nueva privado.claude_datos_factura(id, jsonb)
-- para completarlos después. Caso esperando: NIRVANA 12–14/02/2027, 900 €.
do $mig$
declare d text; d0 text;
begin
  d0 := pg_get_functiondef('privado.claude_cerrar_reserva(jsonb)'::regprocedure);
  d := replace(d0, E'    if array_length(falta, 1) > 0 then\n      return jsonb_build_object(''ok'', false, ''motivo'', ''faltan datos de facturación (más de 400 €, factura completa): '' || array_to_string(falta, '', '')\n        || ''. Pídeselos al cliente antes de cerrar (R-07.12-DATOS-FACTURACION).'');\n    end if;\n', '');
  if d = d0 then raise exception 'no encontré el bloque de datos de facturación'; end if;
  d0 := d;
  d := replace(d, $q$'factura', case when total > 400 then 'Factura completa: datos de facturación guardados.'$q$,
    $q$'faltan_datos_factura', to_jsonb(falta),
    'factura', case when total > 400 and array_length(falta, 1) > 0 then 'Reserva CERRADA igualmente (orden de Chio 22/12). Para la factura completa faltan: ' || array_to_string(falta, ', ') || '. Pídeselos al cliente y guárdalos con privado.claude_datos_factura(' || nid || ', {...}).' when total > 400 then 'Factura completa: datos de facturación guardados.'$q$);
  if d = d0 then raise exception 'no encontré el texto de factura'; end if;
  execute d;
end $mig$;

create or replace function privado.claude_datos_factura(p_id bigint, p jsonb)
returns jsonb language plpgsql security definer set search_path to 'public','privado' as $f$
declare r privado.rec_reservas;
begin
  update privado.rec_reservas set
    fact_nombre    = coalesce(nullif(trim(p->>'fact_nombre'), ''), fact_nombre),
    fact_nif       = coalesce(nullif(upper(regexp_replace(coalesce(p->>'fact_nif', ''), '[\s.-]', '', 'g')), ''), fact_nif),
    fact_direccion = coalesce(nullif(trim(p->>'fact_direccion'), ''), fact_direccion),
    fact_cp        = coalesce(nullif(trim(p->>'fact_cp'), ''), fact_cp),
    fact_ciudad    = coalesce(nullif(trim(p->>'fact_ciudad'), ''), fact_ciudad),
    fact_pais      = coalesce(nullif(trim(p->>'fact_pais'), ''), fact_pais),
    apellidos      = coalesce(nullif(trim(p->>'apellidos'), ''), apellidos)
  where id = p_id returning * into r;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no existe la reserva #' || p_id); end if;
  return jsonb_build_object('ok', true, 'id', p_id);
end $f$;
revoke all on function privado.claude_datos_factura(bigint, jsonb) from public, anon, authenticated;
