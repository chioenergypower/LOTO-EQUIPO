-- 100 · Liquidación a propietarios: mínimo de Loto por reserva = 140 € desde diciembre de 2026 (Chio, 10/12/2026)
-- «Ahora en diciembre el servicio mínimo del apartamento va a ser de 140 euros… con los 100 euros no llegamos a ningún lado.
--  Aplícalo también en administración para la contabilidad y para todo.»
--  · Regla general (30 %): el mínimo pasa de 100 € a 140 € por reserva para las reservas que SALEN desde el 01/12/2026
--    (mismo criterio que el IVA: la reserva cuenta en el mes de salida). Noviembre y antes siguen con 100 €.
--  · Pisos con regla propia NO cambian: Edén y Santa Fe (mín. 160 €), Blossom (160 € fijos), Suite Avalanch (30 € por reserva).
--  · Se guarda en ajustes.rendimiento_reglas.defecto.min_desde = {fecha, min}; lo usan rend_reserva (cálculo),
--    rend_mes y chio_rendimiento (texto de la regla) → Admin, Rendimiento, liquidación y app del propietario.
-- La limpieza (45 €) y todos los servicios ya están DENTRO del total que se reparte desde diciembre (sql de la «nueva forma», 04/12).
-- Nada se borra.

update ajustes set valor = jsonb_set(valor, '{defecto,min_desde}', '{"fecha": "2026-12-01", "min": 140}'::jsonb)
 where clave = 'rendimiento_reglas';

do $$
declare d text; f text;
begin
  d := pg_get_functiondef('privado.rend_reserva(text,numeric,numeric,numeric,date)'::regprocedure);
  d := replace(d, 'mn := coalesce((rg->>''min'')::numeric, 100);',
    'mn := coalesce((rg->>''min'')::numeric, 100);
  if rg ? ''min_desde'' and p_salida >= (rg->''min_desde''->>''fecha'')::date then mn := (rg->''min_desde''->>''min'')::numeric; end if;  -- sql/100');
  if d !~ 'sql/100' then raise exception 'sql/100: rend_reserva no encaja'; end if;
  execute d;

  foreach f in array array['privado.rend_mes(text,text)', 'public.chio_rendimiento'] loop
    if f = 'public.chio_rendimiento' then d := pg_get_functiondef('public.chio_rendimiento'::regproc);
    else d := pg_get_functiondef(f::regprocedure); end if;
    d := replace(d, 'mínimo '' || (rg.v->>''min'') || '' € por reserva''',
      'mínimo '' || coalesce(case when d1 >= (rg.v->''min_desde''->>''fecha'')::date then rg.v->''min_desde''->>''min'' end, rg.v->>''min'') || '' € por reserva''');
    if d !~ 'min_desde' then raise exception 'sql/100: % no encaja', f; end if;
    execute d;
  end loop;
end $$;
