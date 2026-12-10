-- 109 · App «Loto Nevada» (Chio 10/12/2026): la contabilidad de la empresa y de sus 15 pisos en un solo sitio
--   («que vaya recogiendo todo de cada piso… la parte de administración y de factura… facturas de luces, gastos…
--     para que después sea fácil llevar la contabilidad»). Primera versión: lee lo que ya hay en la base.
-- · Entra solo Chio (misma clave que su panel: _chio).
-- · Ingresos = reservas de ICNEA por MES DE SALIDA (regla del panel), con IVA 10 % desde el 01/12/2026 (≤ 30 noches) y comisión del canal.
-- · Facturas = las hechas en Holded (privado.fac_holded) por FECHA DE FACTURA, con su PDF.
-- · Gastos = privado.gastos de «Loto Nevada» (carpeta del asesor). Nuevo: columna piso (a qué piso va cada gasto, o GENERAL).
-- · Pendiente = lo que falta para cerrar el mes (estancias sin factura y por qué, gastos sin piso o sin importe).
-- Nada se borra.

alter table privado.gastos add column if not exists piso text;
comment on column privado.gastos.piso is 'sql/109: piso al que va el gasto (apartamentos.id) o GENERAL (de toda la empresa). Lo pone Chio en la app Loto Nevada o Claude Code.';

create or replace function privado.emp_pisos() returns text[] language sql stable security definer set search_path to 'public', 'privado' as $f$
  select coalesce((select pisos from privado.prop_propietarios where id = 'loto-nevada'), '{}'::text[]) $f$;

-- Reservas de los 15 pisos por mes de salida
create or replace function privado.emp_reservas(p_mes text) returns table (piso text, entrada date, salida date, noches int, canal text, total numeric, comision numeric, iva numeric)
language sql stable security definer set search_path to 'public', 'privado' as $f$
  select r.apartamento, r.entrada, r.salida, r.noches, r.canal, coalesce(r.total, 0), coalesce(r.comision, 0),
         case when r.salida >= date '2026-12-01' and r.noches <= 30 then round(coalesce(r.total, 0) * 10 / 110, 2) else 0 end
    from privado.icnea_reservas_cuentan r
   where r.apartamento = any(privado.emp_pisos()) and r.desaparecida is null and not coalesce(r.propietario, false)
     and r.estado in ('confirmed', 'pre_paid') and to_char(r.salida, 'YYYY-MM') = p_mes $f$;

create or replace function privado.emp_pendientes() returns jsonb language sql stable security definer set search_path to 'public', 'privado' as $f$
  select jsonb_build_object(
    'estancias', (select coalesce(jsonb_agg(jsonb_build_object('piso', e.piso, 'entrada', e.entrada, 'salida', e.salida, 'total', e.total,
        'motivo', case when e.factura_externa is not null then 'Facturada fuera: ' || e.factura_externa
                       when e.huesped is null and e.total > 400 then 'Faltan los datos del huésped (más de 400 €): Claude recepción se los pide'
                       when e.huesped is null and e.salida >= _hoy() then 'Sin datos: sale la factura simplificada cuando el huésped se vaya'
                       else 'Lista: Claude Code la hace en Holded en la próxima revisión' end) order by e.entrada, e.piso), '[]'::jsonb)
        from privado.fac_estancias e
       where e.propietario = 'loto-nevada' and e.estado = 'abierta' and e.entrada <= _hoy()
         and not exists (select 1 from privado.fac_holded h where h.reserva = e.reserva)),
    'sin_pdf', (select count(*) from privado.fac_holded where pdf_b64 is null),
    'gastos_sin_piso', (select coalesce(jsonb_agg(jsonb_build_object('mes', g.mes, 'n', g.n) order by g.mes desc), '[]'::jsonb) from (
        select mes, count(*) n from privado.gastos where empresa = 'Loto Nevada' and falta is null and cuenta and not duplicado and piso is null
           and mes >= '2026-12' group by 1) g),
    'gastos_sin_importe', (select count(*) from privado.gastos where empresa = 'Loto Nevada' and falta is null and cuenta and not duplicado
           and coalesce(total_mano, total) is null and mes >= '2026-12')) $f$;

create or replace function public.emp_inicio(p_k text, p_mes text default null) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare h date := _hoy(); m text; pisos text[] := privado.emp_pisos();
begin
  perform _chio(p_k);
  m := coalesce(nullif(p_mes, ''), to_char(h, 'YYYY-MM'));
  if m !~ '^\d{4}-\d{2}$' then m := to_char(h, 'YYYY-MM'); end if;
  return jsonb_build_object(
    'hoy', h, 'mes', m, 'pisos', to_jsonb(pisos),
    'meses', (select jsonb_agg(to_char(d, 'YYYY-MM') order by d desc) from generate_series(date '2026-12-01', date_trunc('month', h + 31)::date, interval '1 month') d),
    'ingresos', (select jsonb_build_object('reservas', count(*), 'noches', coalesce(sum(noches), 0), 'total', coalesce(sum(total), 0),
                   'comision', coalesce(sum(comision), 0), 'iva', coalesce(sum(iva), 0), 'neto', coalesce(sum(total - comision - iva), 0)) from privado.emp_reservas(m)),
    'facturas', (select jsonb_build_object('n', count(*), 'base', coalesce(sum(h2.base), 0), 'iva', coalesce(sum(h2.iva), 0), 'total', coalesce(sum(h2.total), 0),
                   'completas', count(*) filter (where h2.tipo = 'completa'), 'simplificadas', count(*) filter (where h2.tipo = 'simplificada'))
                   from privado.fac_holded h2 where to_char(h2.fecha, 'YYYY-MM') = m),
    'gastos', (select jsonb_build_object('n', count(*), 'total', coalesce(sum(coalesce(g.total_mano, g.total)), 0), 'iva', coalesce(sum(g.iva), 0),
                   'sin_piso', count(*) filter (where g.piso is null), 'sin_importe', count(*) filter (where coalesce(g.total_mano, g.total) is null),
                   'categorias', (select coalesce(jsonb_agg(jsonb_build_object('categoria', c.cat, 'total', c.t, 'n', c.n) order by c.t desc), '[]'::jsonb) from (
                       select coalesce(x.categoria, 'Otros') cat, round(sum(coalesce(x.total_mano, x.total)), 2) t, count(*) n from privado.gastos x
                        where x.empresa = 'Loto Nevada' and x.mes = m and x.falta is null and x.cuenta and not x.duplicado group by 1) c))
                 from privado.gastos g where g.empresa = 'Loto Nevada' and g.mes = m and g.falta is null and g.cuenta and not g.duplicado),
    'por_piso', (select coalesce(jsonb_agg(jsonb_build_object('piso', p.piso, 'reservas', coalesce(r.n, 0), 'noches', coalesce(r.noches, 0), 'total', coalesce(r.total, 0),
                   'comision', coalesce(r.com, 0), 'iva', coalesce(r.iva, 0), 'facturas', coalesce(f.n, 0), 'facturado', coalesce(f.t, 0),
                   'gastos', coalesce(g.t, 0), 'gastos_n', coalesce(g.n, 0),
                   'resultado', round(coalesce(r.total, 0) - coalesce(r.com, 0) - coalesce(r.iva, 0) - coalesce(g.t, 0), 2)) order by p.piso), '[]'::jsonb)
                 from unnest(pisos) p(piso)
                 left join (select piso, count(*) n, sum(noches) noches, sum(total) total, sum(comision) com, sum(iva) iva from privado.emp_reservas(m) group by 1) r using (piso)
                 left join (select e.piso, count(*) n, sum(h3.total) t from privado.fac_holded h3 join privado.fac_estancias e using (reserva)
                             where to_char(h3.fecha, 'YYYY-MM') = m group by 1) f using (piso)
                 left join (select x.piso, count(*) n, round(sum(coalesce(x.total_mano, x.total)), 2) t from privado.gastos x
                             where x.empresa = 'Loto Nevada' and x.mes = m and x.falta is null and x.cuenta and not x.duplicado group by 1) g using (piso)),
    'general', (select coalesce(round(sum(coalesce(x.total_mano, x.total)), 2), 0) from privado.gastos x
                 where x.empresa = 'Loto Nevada' and x.mes = m and x.falta is null and x.cuenta and not x.duplicado and (x.piso = 'GENERAL' or x.piso is null or not (x.piso = any(pisos)))),
    'pendiente', privado.emp_pendientes());
end $f$;

create or replace function public.emp_piso(p_k text, p_piso text, p_mes text default null) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare m text;
begin
  perform _chio(p_k);
  if not (p_piso = any(privado.emp_pisos())) then return jsonb_build_object('error', 'no_existe'); end if;
  m := coalesce(nullif(p_mes, ''), to_char(_hoy(), 'YYYY-MM'));
  return jsonb_build_object('piso', p_piso, 'mes', m,
    'reservas', (select coalesce(jsonb_agg(jsonb_build_object('entrada', r.entrada, 'salida', r.salida, 'noches', r.noches, 'canal', r.canal, 'total', r.total,
                   'comision', r.comision, 'iva', r.iva, 'factura', (select h.numero from privado.fac_holded h join privado.fac_estancias e using (reserva)
                     where e.piso = p_piso and e.entrada = r.entrada and e.salida = r.salida limit 1)) order by r.salida), '[]'::jsonb) from privado.emp_reservas(m) r where r.piso = p_piso),
    'gastos', (select coalesce(jsonb_agg(jsonb_build_object('huella', g.huella, 'fecha', g.fecha, 'proveedor', g.proveedor, 'categoria', g.categoria,
                   'total', coalesce(g.total_mano, g.total), 'iva', g.iva) order by g.fecha), '[]'::jsonb)
                 from privado.gastos g where g.empresa = 'Loto Nevada' and g.mes = m and g.piso = p_piso and g.falta is null and g.cuenta and not g.duplicado));
end $f$;

create or replace function public.emp_facturas(p_k text, p_mes text default null) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare m text;
begin
  perform _chio(p_k);
  m := coalesce(nullif(p_mes, ''), to_char(_hoy(), 'YYYY-MM'));
  return jsonb_build_object('mes', m, 'facturas', (select coalesce(jsonb_agg(jsonb_build_object('numero', h.numero, 'tipo', h.tipo, 'fecha', h.fecha, 'piso', e.piso,
      'entrada', e.entrada, 'salida', e.salida, 'base', h.base, 'iva', h.iva, 'total', h.total, 'pdf', h.pdf_b64 is not null) order by h.numero), '[]'::jsonb)
    from privado.fac_holded h join privado.fac_estancias e using (reserva) where to_char(h.fecha, 'YYYY-MM') = m));
end $f$;

create or replace function public.emp_factura_pdf(p_k text, p_numero text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare v text;
begin
  perform _chio(p_k);
  select pdf_b64 into v from privado.fac_holded where numero = p_numero;
  if v is null then return jsonb_build_object('error', 'sin_pdf'); end if;
  return jsonb_build_object('nombre', 'Factura ' || p_numero || '.pdf', 'b64', v);
end $f$;

create or replace function public.emp_gastos(p_k text, p_mes text default null) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare m text;
begin
  perform _chio(p_k);
  m := coalesce(nullif(p_mes, ''), to_char(_hoy(), 'YYYY-MM'));
  return jsonb_build_object('mes', m, 'pisos', to_jsonb(privado.emp_pisos()), 'otros', (select jsonb_agg(id order by id) from apartamentos where not (id = any(privado.emp_pisos())) and id <> 'Casa Chio'),
    'gastos', (select coalesce(jsonb_agg(jsonb_build_object('huella', g.huella, 'fecha', g.fecha, 'proveedor', g.proveedor, 'categoria', g.categoria,
      'archivo', g.nombre, 'total', coalesce(g.total_mano, g.total), 'base', g.base, 'iva', g.iva, 'piso', g.piso, 'seguro', g.seguro) order by g.piso nulls first, g.fecha, g.proveedor), '[]'::jsonb)
    from privado.gastos g where g.empresa = 'Loto Nevada' and g.mes = m and g.falta is null and g.cuenta and not g.duplicado));
end $f$;

create or replace function public.emp_gasto_piso(p_k text, p_huella text, p_piso text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v text := nullif(trim(coalesce(p_piso, '')), '');
begin
  perform _chio(p_k);
  if v is not null and v <> 'GENERAL' and not exists (select 1 from apartamentos where id = v) then return jsonb_build_object('ok', false, 'motivo', 'piso'); end if;
  update privado.gastos set piso = v where huella = p_huella and empresa = 'Loto Nevada';
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  return jsonb_build_object('ok', true);
end $f$;

revoke all on function privado.emp_pisos(), privado.emp_reservas(text), privado.emp_pendientes() from public, anon, authenticated;
grant execute on function public.emp_inicio(text, text), public.emp_piso(text, text, text), public.emp_facturas(text, text),
  public.emp_factura_pdf(text, text), public.emp_gastos(text, text), public.emp_gasto_piso(text, text, text) to anon;
