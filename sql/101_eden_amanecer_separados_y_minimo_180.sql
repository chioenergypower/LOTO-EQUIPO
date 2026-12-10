-- 101 · Edén y Amanecer SIEMPRE por separado + mínimo de 180 € en Edén y Santa Fe desde diciembre (Chio, 10/12/2026)
-- «Ese propietario tiene 2 apartamentos, pero presenta por un lado Edén y por otro lado Amanecer. Eso nunca puede estar conjunto.»
-- «A Edén y a Santa Fe, que tienen 160 € por servicio, se le va a subir 20 €» (desde el 01/12/2026, IVA incluido).
--  · Serie de factura POR PISO: ajustes.propietarios_app.fac_serie_piso {"Edén":"EDEN","Amanecer":"AMANECER"}; fac_emitir
--    usa esa serie (y la R de rectificativas) si el piso la tiene. Hasta hoy no se había emitido ninguna factura de Edén ni de Amanecer.
--  · prop_facturas_mes acepta el piso (p_piso): la descarga del mes sale por piso. Se cambia la función de 2 a 3 parámetros
--    (se quita la de 2, creada hoy en sql/99, y se crea la nueva; nadie más la usa).
--  · Mínimos: Edén 25 % mín. 180 €, Santa Fe 30 % mín. 180 € para reservas con salida desde el 01/12/2026 (antes 160 €).
--    Blossom (160 € fijos) no cambia.
-- Nada se borra de datos.

update ajustes set valor = valor || '{"fac_serie_piso": {"Edén": "EDEN", "Amanecer": "AMANECER"}}'::jsonb where clave = 'propietarios_app';

update ajustes set valor = jsonb_set(jsonb_set(valor,
         '{pisos,Edén,min_desde}', '{"fecha": "2026-12-01", "min": 180}'::jsonb),
         '{pisos,Santa Fe,min_desde}', '{"fecha": "2026-12-01", "min": 180}'::jsonb)
 where clave = 'rendimiento_reglas';

do $$
declare d text;
begin
  d := pg_get_functiondef('privado.fac_emitir(bigint)'::regprocedure);
  d := replace(d, 'v_serie := t.serie || case',
    'v_serie := coalesce((select a.valor->''fac_serie_piso''->>f.piso from ajustes a where a.clave = ''propietarios_app''), t.serie) || case');  -- sql/101
  if d !~ 'fac_serie_piso' then raise exception 'sql/101: fac_emitir no encaja'; end if;
  execute d;
end $$;

drop function if exists public.prop_facturas_mes(text, text);
create or replace function public.prop_facturas_mes(p_k text, p_mes text, p_piso text default null) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare pr privado.prop_propietarios; cfg jsonb;
begin
  pr := privado._prop(p_k);
  if p_mes !~ '^\d{4}-\d{2}$' then return jsonb_build_object('error', 'mes'); end if;
  if p_piso is not null and not (p_piso = any(pr.pisos)) then return jsonb_build_object('error', 'piso'); end if;
  select valor into cfg from ajustes where clave = 'propietarios_app';
  return jsonb_build_object('modo', 'mes', 'mes', p_mes, 'piso', coalesce(p_piso, array_to_string(pr.pisos, ', ')),
    'vf', jsonb_build_object('modo', coalesce(cfg->>'vf_modo', 'preparado'), 'qr', cfg->>'vf_qr'),
    'facturas', (select coalesce(jsonb_agg(privado.fac_json(f.id) order by f.serie, f.anio, f.numero), '[]'::jsonb)
                   from privado.fac_facturas f
                  where f.propietario = pr.id and f.estado in ('emitida', 'anulada') and to_char(f.fecha_exp, 'YYYY-MM') = p_mes
                    and (p_piso is null or f.piso = p_piso)));
end $f$;
revoke all on function public.prop_facturas_mes(text, text, text) from public;
grant execute on function public.prop_facturas_mes(text, text, text) to anon, authenticated;
