-- Aplicado en producción el 09/12/2026 como migración «panel_chio_78_rendimientos_gastos_calendario_20261209» (versión 20261209090301).
-- SQL 78 (09/12/2026) · Panel de Chio: rendimientos mensuales (borrador), gastos por empresa y mes,
-- calendario con precios y cerrar/abrir noches desde el panel. Nada se borra.

create or replace function public.chio_rendimiento(p_k text, p_mes text default null, p_apartamento text default null)
returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare h date := _hoy(); cfg jsonb; g jsonb; ext jsonb; v_ext text[]; v_prop text[]; v_fuera text[]; mm text; d1 date; d2 date; res jsonb;
begin
  perform _chio(p_k);
  mm := case when p_mes ~ '^\d{4}-\d{2}$' then p_mes else to_char(date_trunc('month', h) - interval '1 month', 'YYYY-MM') end;
  d1 := to_date(mm || '-01', 'YYYY-MM-DD'); d2 := (d1 + interval '1 month')::date;
  select valor into cfg from ajustes where clave = 'rendimiento_reglas'; cfg := coalesce(cfg, '{}'::jsonb);
  select valor into g from ajustes where clave = 'admin_grupos'; g := coalesce(g, '{}'::jsonb);
  select valor into ext from ajustes where clave = 'externos_limpieza'; ext := coalesce(ext, '{}'::jsonb);
  v_ext   := array(select jsonb_array_elements_text(coalesce(ext->'pisos', '[]'::jsonb)));
  v_prop  := array(select jsonb_array_elements_text(coalesce(g->'propietarios', '[]'::jsonb)));
  v_fuera := array(select jsonb_array_elements_text(coalesce(g->'fuera', '[]'::jsonb)));
  with pisos as (
    select a.id from apartamentos a
     where not (a.id = any(v_fuera || v_ext)) and (not coalesce(a.propio, false) or a.id = any(v_prop))
       and (p_apartamento is null or a.id = p_apartamento)),
  r as (
    select x.apartamento, x.entrada, x.salida, coalesce(x.noches, 0) noches, x.canal, coalesce(x.total, 0) total,
           coalesce(x.comision, 0) com, coalesce(x.extras, 0) lim, coalesce(x.propietario, false) es_prop,
           privado.rend_reserva(x.apartamento, x.total, x.comision, x.extras, x.salida) c
      from privado.icnea_reservas x join pisos p on p.id = x.apartamento
     where x.desaparecida is null and x.estado in ('confirmed', 'pre_paid') and x.salida >= d1 and x.salida < d2),
  t as (
    select p.id piso,
      count(r.apartamento) filter (where not r.es_prop) n,
      coalesce(sum(r.noches) filter (where not r.es_prop), 0) noches,
      coalesce(round(sum(r.total) filter (where not r.es_prop), 2), 0) total,
      coalesce(round(sum(r.com) filter (where not r.es_prop), 2), 0) com,
      coalesce(round(sum(r.lim) filter (where not r.es_prop), 2), 0) lim,
      coalesce(round(sum((r.c->>'iva')::numeric) filter (where not r.es_prop), 2), 0) iva,
      coalesce(round(sum((r.c->>'loto')::numeric) filter (where not r.es_prop), 2), 0) loto,
      coalesce(round(sum((r.c->>'propietario')::numeric) filter (where not r.es_prop), 2), 0) prop,
      count(r.apartamento) filter (where r.es_prop) np,
      coalesce(round(sum(r.total) filter (where r.es_prop), 2), 0) propias,
      coalesce(jsonb_agg(jsonb_build_object('entrada', r.entrada, 'salida', r.salida, 'noches', r.noches, 'canal', r.canal, 'total', r.total,
          'comision', r.com, 'limpieza', r.lim, 'limpieza_resta', (r.c->>'limpieza_resta')::boolean, 'iva', (r.c->>'iva')::numeric, 'base', (r.c->>'base')::numeric,
          'loto', (r.c->>'loto')::numeric, 'propietario', (r.c->>'propietario')::numeric) order by r.salida, r.entrada) filter (where not r.es_prop), '[]'::jsonb) det,
      coalesce(jsonb_agg(jsonb_build_object('entrada', r.entrada, 'salida', r.salida, 'importe', r.total) order by r.entrada) filter (where r.es_prop), '[]'::jsonb) det_prop
    from pisos p left join r on r.apartamento = p.id group by p.id)
  select coalesce(jsonb_agg(z.j order by z.piso), '[]'::jsonb) into res from (
    select t.piso, jsonb_build_object('piso', t.piso,
       'regla', case when rg.v ? 'por_reserva' then (rg.v->>'por_reserva') || ' € por reserva para Loto (limpieza y llave); el resto, 70 % sociedad y 30 % Chio'
                     when rg.v ? 'fijo' then (rg.v->>'fijo') || ' € fijos por reserva hasta ' || (rg.v->>'hasta') || ' €; ' || (rg.v->>'pct') || ' % por encima'
                     else (rg.v->>'pct') || ' % para Loto, mínimo ' || (rg.v->>'min') || ' € por reserva' end,
       'forma', case when rg.v ? 'por_reserva' then 'propia' when d1 >= coalesce((cfg->>'iva_desde')::date, date '2026-12-01') then 'iva' else 'antes' end,
       'partes', (rg.v->>'partes')::int,
       'reservas', t.n, 'noches', t.noches, 'total', t.total, 'comision', t.com, 'limpieza', t.lim, 'iva', t.iva, 'loto', t.loto, 'propietario', t.prop,
       'internet', i.eur, 'estancias_prop', t.np, 'estancias_prop_eur', t.propias,
       'a_pagar', greatest(round(t.prop - i.eur - t.propias, 2), 0),
       'pendiente', greatest(round(i.eur + t.propias - t.prop, 2), 0),
       'detalle', t.det, 'propias', t.det_prop) j
    from t
    cross join lateral (select coalesce(cfg->'pisos'->t.piso, cfg->'defecto', '{"pct":30,"min":100}'::jsonb) v) rg
    cross join lateral (select case when cfg->'internet_siempre' ? t.piso then (cfg->'internet_siempre'->>t.piso)::numeric
                                    when cfg->'internet' ? t.piso and t.n > 0 then (cfg->'internet'->>t.piso)::numeric else 0 end eur) i
    where p_apartamento is not null or t.n + t.np > 0 or i.eur > 0) z;
  return jsonb_build_object('mes', mm, 'mes_actual', to_char(h, 'YYYY-MM'),
    'meses', (select jsonb_agg(to_char(d, 'YYYY-MM') order by d desc) from generate_series(date_trunc('month', h) - interval '6 months', date_trunc('month', h) + interval '1 month', interval '1 month') d),
    'pisos', res);
end $f$;
revoke all on function public.chio_rendimiento(text, text, text) from public;
grant execute on function public.chio_rendimiento(text, text, text) to anon, authenticated;

create or replace function public.chio_calendario(p_k text, p_desde date default null, p_dias integer default 14)
returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare h date := _hoy(); d1 date; n int; ext jsonb; v_no text[];
begin
  perform _chio(p_k);
  d1 := greatest(coalesce(p_desde, h), h - 31); n := least(greatest(coalesce(p_dias, 14), 1), 31);
  select valor into ext from ajustes where clave = 'externos_limpieza';
  v_no := array(select jsonb_array_elements_text(coalesce(ext->'pisos', '[]'::jsonb))) || array['KOMODIN', 'Casa Chio'];
  return jsonb_build_object('hoy', h, 'desde', d1, 'dias', n,
    'pisos', (select coalesce(jsonb_agg(jsonb_build_object('piso', a.id, 'edificio', a.edificio, 'propio', coalesce(a.propio, false), 'icnea', a.icnea is not null,
        'celdas', (select jsonb_agg(jsonb_build_array(
              case when exists (select 1 from estancias s where s.apartamento = a.id and s.llegada <= gd.d and s.salida > gd.d) then 'o'
                   else coalesce((select case when b.tipo = 'cierre' then 'c' else 'r' end from bloqueos b where b.apartamento = a.id and b.desde <= gd.d and b.hasta >= gd.d order by b.id desc limit 1), 'l') end,
              (select t.precio_noche from tarifas t where t.apartamento = a.id and gd.d between t.desde and t.hasta order by t.cargado desc limit 1)) order by gd.d)
            from (select g::date d from generate_series(d1::timestamp, (d1 + n - 1)::timestamp, interval '1 day') g) gd)) order by coalesce(a.propio, false) desc, a.id), '[]'::jsonb)
      from apartamentos a where not (a.id = any(v_no))));
end $f$;
revoke all on function public.chio_calendario(text, date, integer) from public;
grant execute on function public.chio_calendario(text, date, integer) to anon, authenticated;

-- Cerrar o abrir noches en ICNEA desde el panel (misma puerta que usa Claude recepción; noches, las dos incluidas)
create or replace function public.chio_noches(p_k text, p_apartamento text, p_desde date, p_hasta date default null, p_abrir boolean default false, p_ensayo boolean default false)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare r jsonb; d2 date := coalesce(p_hasta, p_desde);
begin
  perform _chio(p_k);
  if p_desde is null or d2 < p_desde or p_desde < _hoy() or d2 - p_desde > 60 or coalesce(p_apartamento, '') = '' then
    return jsonb_build_object('ok', false, 'motivo', 'fechas');
  end if;
  r := privado.icnea_claude(case when coalesce(p_abrir, false) then 'abrir_noches' else 'cerrar_noches' end,
         jsonb_build_object('apartamento', p_apartamento, 'desde', p_desde, 'hasta', d2, 'ensayo', coalesce(p_ensayo, false)));
  if coalesce((r->>'ok')::boolean, false) and not coalesce(p_ensayo, false) then
    insert into rec_notas (de, para, apartamento, texto, importante, tipo)
    values ('Chio', 'Claude', p_apartamento, '👑 CHIO ha ' || case when coalesce(p_abrir, false) then 'ABIERTO' else 'CERRADO' end || ' en ICNEA las noches del '
            || to_char(p_desde, 'DD/MM') || ' al ' || to_char(d2, 'DD/MM') || ' de ' || p_apartamento || ' desde su panel.', false, 'aviso');
  end if;
  return coalesce(r, jsonb_build_object('ok', false, 'motivo', 'sin respuesta'));
end $f$;
revoke all on function public.chio_noches(text, text, date, date, boolean, boolean) from public;
grant execute on function public.chio_noches(text, text, date, date, boolean, boolean) to anon, authenticated;

-- Gastos: una fila por factura suelta de las carpetas (importe leído del PDF), para sumar por empresa y mes
create table if not exists privado.gastos (
  huella text primary key check (length(huella) = 64),
  empresa text not null, mes text not null check (mes ~ '^\d{4}-\d{2}$'), nombre text not null,
  proveedor text, categoria text, fecha date, total numeric, base numeric, iva numeric,
  seguro boolean not null default false, duplicado boolean not null default false, cuenta boolean not null default true,
  total_mano numeric, barrido text, falta timestamptz,
  visto timestamptz not null default now(), creado timestamptz not null default now());
alter table privado.gastos enable row level security;
revoke all on privado.gastos from anon, authenticated;
create index if not exists gastos_mes_idx on privado.gastos (mes, empresa);

create or replace function public.gastos_cargar(p_llave text, p_barrido text, p_filas jsonb, p_fin boolean default false)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v jsonb; n int := 0; f int := 0;
begin
  select valor into v from ajustes where clave = 'gastos_llave' for update;
  if v is null or not (v ? 'hash') or (v->>'hasta')::timestamptz < now()
     or length(coalesce(p_llave, '')) < 32 or length(coalesce(p_barrido, '')) < 8
     or encode(sha256(convert_to(p_llave, 'UTF8')), 'hex') <> (v->>'hash') then
    raise exception 'no_autorizado';
  end if;
  if jsonb_typeof(coalesce(p_filas, '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p_filas, '[]'::jsonb)) > 600 then raise exception 'filas_no_validas'; end if;
  insert into privado.gastos (huella, empresa, mes, nombre, proveedor, categoria, fecha, total, base, iva, seguro, duplicado, cuenta, barrido)
  select x->>'huella', x->>'empresa', x->>'mes', left(x->>'nombre', 200), nullif(left(x->>'proveedor', 80), ''), nullif(left(x->>'categoria', 60), ''),
         nullif(x->>'fecha', '')::date, nullif(x->>'total', '')::numeric, nullif(x->>'base', '')::numeric, nullif(x->>'iva', '')::numeric,
         coalesce((x->>'seguro')::boolean, false), coalesce((x->>'duplicado')::boolean, false), coalesce((x->>'cuenta')::boolean, true), p_barrido
    from jsonb_array_elements(coalesce(p_filas, '[]'::jsonb)) x
   where x->>'empresa' in ('Loto Nevada', 'Loto Group', 'Suite Avalanch') and x->>'mes' ~ '^\d{4}-\d{2}$'
     and length(x->>'huella') = 64 and coalesce(x->>'nombre', '') <> ''
  on conflict (huella) do update
     set empresa = excluded.empresa, mes = excluded.mes, nombre = excluded.nombre, proveedor = excluded.proveedor, categoria = excluded.categoria,
         fecha = excluded.fecha, total = excluded.total, base = excluded.base, iva = excluded.iva, seguro = excluded.seguro,
         duplicado = excluded.duplicado, cuenta = excluded.cuenta, barrido = excluded.barrido, falta = null, visto = now();
  get diagnostics n = row_count;
  if coalesce(p_fin, false) then
    update privado.gastos set falta = now() where barrido is distinct from p_barrido and falta is null;
    get diagnostics f = row_count;
    update ajustes set valor = jsonb_build_object('usada', now()) where clave = 'gastos_llave';
  end if;
  return jsonb_build_object('ok', true, 'filas', n, 'ya_no_estan', f);
end $f$;
revoke all on function public.gastos_cargar(text, text, jsonb, boolean) from public;
grant execute on function public.gastos_cargar(text, text, jsonb, boolean) to anon, authenticated;

create or replace function public.chio_gastos(p_k text)
returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare h date := _hoy();
begin
  perform _chio(p_k);
  return jsonb_build_object('mes_actual', to_char(h, 'YYYY-MM'), 'actualizado', (select max(visto) from privado.gastos),
    'meses', (select coalesce(jsonb_agg(m.j order by m.mes desc), '[]'::jsonb) from (
      select e.mes, jsonb_build_object('mes', e.mes, 'total', sum(e.total), 'n', sum(e.n), 'sin_importe', sum(e.sin),
               'empresas', jsonb_agg(jsonb_build_object('empresa', e.empresa, 'total', e.total, 'n', e.n, 'sin_importe', e.sin, 'dudosos', e.dud, 'categorias', e.cats) order by e.empresa)) j
        from (select c.mes, c.empresa, sum(c.total) total, sum(c.n) n, sum(c.sin) sin, sum(c.dud) dud,
                     jsonb_agg(jsonb_build_object('categoria', c.categoria, 'total', c.total, 'n', c.n, 'proveedores', c.provs) order by c.total desc, c.categoria) cats
                from (select p.mes, p.empresa, p.categoria, sum(p.total) total, sum(p.n) n, sum(p.sin) sin, sum(p.dud) dud,
                             jsonb_agg(jsonb_build_object('proveedor', p.proveedor, 'total', p.total, 'n', p.n, 'sin_importe', p.sin) order by p.total desc, p.proveedor) provs
                        from (select x.mes, x.empresa, coalesce(x.categoria, 'Otros') categoria, coalesce(x.proveedor, 'Sin identificar') proveedor,
                                     coalesce(round(sum(coalesce(x.total_mano, x.total)), 2), 0) total, count(*) n,
                                     count(*) filter (where coalesce(x.total_mano, x.total) is null) sin,
                                     count(*) filter (where x.total_mano is null and x.total is not null and not x.seguro) dud
                                from privado.gastos x
                               where x.falta is null and x.cuenta and not x.duplicado and x.mes >= to_char(h - interval '11 months', 'YYYY-MM')
                               group by 1, 2, 3, 4) p group by 1, 2, 3) c group by 1, 2) e group by e.mes) m),
    'sin_importe', (select coalesce(jsonb_agg(jsonb_build_object('huella', q.huella, 'empresa', q.empresa, 'mes', q.mes, 'nombre', q.nombre, 'proveedor', q.proveedor) order by q.mes desc, q.empresa, q.nombre), '[]'::jsonb)
                      from (select * from privado.gastos x where x.falta is null and x.cuenta and not x.duplicado and coalesce(x.total_mano, x.total) is null
                             order by x.mes desc, x.nombre limit 80) q));
end $f$;
revoke all on function public.chio_gastos(text) from public;
grant execute on function public.chio_gastos(text) to anon, authenticated;

create or replace function public.chio_gasto(p_k text, p_huella text, p_importe numeric default null, p_no_cuenta boolean default false)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  perform _chio(p_k);
  if coalesce(p_no_cuenta, false) then
    update privado.gastos set cuenta = false where huella = p_huella;
  elsif p_importe is not null and p_importe >= 0 and p_importe < 1000000 then
    update privado.gastos set total_mano = round(p_importe, 2) where huella = p_huella;
  else
    return jsonb_build_object('ok', false, 'motivo', 'datos');
  end if;
  return jsonb_build_object('ok', found);
end $f$;
revoke all on function public.chio_gasto(text, text, numeric, boolean) from public;
grant execute on function public.chio_gasto(text, text, numeric, boolean) to anon, authenticated;