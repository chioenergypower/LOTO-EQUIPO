-- 99 · App del propietario: descargar TODAS las facturas de un mes (PDF + lista para la gestoría) (Chio, 10/12/2026)
-- «Lo que yo quiero es que cada propietario descargue las facturas en bloques mensuales y que las vaya ajustando a Hacienda;
--  yo no voy a presentar la factura de los propietarios.»
--  · public.prop_facturas_mes(p_k, 'AAAA-MM'): solo con la clave del móvil del propietario (privado._prop); devuelve
--    las facturas (y rectificativas) de SU piso con fecha de expedición en ese mes, en el mismo formato que la página de factura.
--  · public.prop_facturas: añade 'meses' (mes de expedición, n.º de facturas, base, IVA, total) para la lista de la app.
--  · El mes cuenta por FECHA DE LA FACTURA (es la que vale para el IVA del propietario), no por la salida.
-- Solo lectura. Nada se borra.

create or replace function public.prop_facturas_mes(p_k text, p_mes text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare pr privado.prop_propietarios; cfg jsonb;
begin
  pr := privado._prop(p_k);
  if p_mes !~ '^\d{4}-\d{2}$' then return jsonb_build_object('error', 'mes'); end if;
  select valor into cfg from ajustes where clave = 'propietarios_app';
  return jsonb_build_object('modo', 'mes', 'mes', p_mes, 'piso', array_to_string(pr.pisos, ', '),
    'vf', jsonb_build_object('modo', coalesce(cfg->>'vf_modo', 'preparado'), 'qr', cfg->>'vf_qr'),
    'facturas', (select coalesce(jsonb_agg(privado.fac_json(f.id) order by f.serie, f.anio, f.numero), '[]'::jsonb)
                   from privado.fac_facturas f
                  where f.propietario = pr.id and f.estado in ('emitida', 'anulada') and to_char(f.fecha_exp, 'YYYY-MM') = p_mes));
end $f$;
revoke all on function public.prop_facturas_mes(text, text) from public;
grant execute on function public.prop_facturas_mes(text, text) to anon, authenticated;

do $$
declare d text;
begin
  d := pg_get_functiondef('public.prop_facturas(text)'::regprocedure);
  d := replace(d, '''fiscal_ok'', privado.fac_fiscal_ok(pr.id),',
    '''fiscal_ok'', privado.fac_fiscal_ok(pr.id),
    ''meses'', (select coalesce(jsonb_agg(jsonb_build_object(''mes'', m.mes, ''n'', m.n, ''base'', m.base, ''iva'', m.iva, ''total'', m.total) order by m.mes desc), ''[]''::jsonb)
               from (select to_char(f.fecha_exp, ''YYYY-MM'') mes, count(*) n, sum(f.base) base, sum(f.iva) iva, sum(f.total) total
                       from privado.fac_facturas f where f.propietario = pr.id and f.estado = ''emitida'' group by 1) m),');
  if d !~ '''meses''' then raise exception 'sql/99: prop_facturas no encaja'; end if;
  execute d;
end $$;
