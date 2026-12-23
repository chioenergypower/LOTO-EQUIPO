-- 199 · Chio 23/12: Copo se firmó el lunes 14/12/2026. Hasta el 13/12 es de Sonia (propietario 'copo');
-- desde el 14/12 todo cuenta para Christian ('copo-christian'). Regla de Loto: cada reserva va por su día de SALIDA.
-- Ninguna estancia cruza el 14 (Sonia: última salida 13/12; Christian: primera entrada 18/12).

insert into ajustes(clave, valor) values ('prop_periodos',
  '{"copo": {"hasta": "2026-12-13"}, "copo-christian": {"desde": "2026-12-14"}}'::jsonb)
on conflict (clave) do update set valor = coalesce(ajustes.valor, '{}'::jsonb) || excluded.valor;

-- ¿Esta fecha (día de salida) es de este propietario?
create or replace function privado.prop_en_periodo(p_prop text, p_dia date) returns boolean
language sql stable security definer set search_path to 'public', 'privado' as $$
  select coalesce((select (p_dia >= coalesce((valor->p_prop->>'desde')::date, '-infinity'::date))
                      and (p_dia <= coalesce((valor->p_prop->>'hasta')::date, 'infinity'::date))
                     from ajustes where clave = 'prop_periodos'), true);
$$;

-- Meses de la app de cada propietario: solo los que tocan su periodo
create or replace function privado.prop_meses_de(p_prop text) returns text[]
language sql stable security definer set search_path to 'public', 'privado' as $$
  select coalesce(array_agg(m order by m desc), '{}')
    from unnest(privado.prop_meses()) m
    left join ajustes a on a.clave = 'prop_periodos'
   where coalesce((a.valor->p_prop->>'desde')::date, '-infinity'::date) <= ((m || '-01')::date + interval '1 month' - interval '1 day')::date
     and coalesce((a.valor->p_prop->>'hasta')::date, 'infinity'::date) >= (m || '-01')::date;
$$;

-- Cuenta del mes de un piso, solo con lo que es de ese propietario
create or replace function privado.prop_mes_json(p_piso text, p_mes text, p_prop text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $$
declare j jsonb; d1 date := (p_mes || '-01')::date; d2 date; ds date; hs date; det jsonb; pro jsonb; car jsonb;
  nd int; ndm int; v_int numeric; v_prop numeric; v_pp numeric; v_car numeric; neto numeric;
begin
  j := privado.prop_mes_json(p_piso, p_mes);
  if j is null or p_prop is null then return j; end if;
  select (valor->p_prop->>'desde')::date, (valor->p_prop->>'hasta')::date into ds, hs from ajustes where clave = 'prop_periodos';
  if ds is null and hs is null then return j; end if;
  d2 := (d1 + interval '1 month' - interval '1 day')::date;
  if coalesce(ds, d1) <= d1 and coalesce(hs, d2) >= d2 then return j; end if;   -- mes entero suyo
  if coalesce(ds, d1) > d2 or coalesce(hs, d2) < d1 then return null; end if;    -- mes que no es suyo
  select coalesce(jsonb_agg(e), '[]'::jsonb) into det from jsonb_array_elements(coalesce(j->'detalle', '[]'::jsonb)) e
   where privado.prop_en_periodo(p_prop, (e->>'salida')::date);
  select coalesce(jsonb_agg(e), '[]'::jsonb) into pro from jsonb_array_elements(coalesce(j->'propias', '[]'::jsonb)) e
   where privado.prop_en_periodo(p_prop, (e->>'salida')::date);
  select coalesce(jsonb_agg(e), '[]'::jsonb) into car from jsonb_array_elements(coalesce(j->'cargos', '[]'::jsonb)) e
   where privado.prop_en_periodo(p_prop, (e->>'fecha')::date);
  ndm := d2 - d1 + 1;
  nd := least(coalesce(hs, d2), d2) - greatest(coalesce(ds, d1), d1) + 1;
  v_int := round(coalesce((j->>'internet')::numeric, 0) * nd / ndm, 2);            -- internet por días
  select coalesce(sum((e->>'propietario')::numeric), 0) into v_prop from jsonb_array_elements(det) e;
  select coalesce(sum((e->>'importe')::numeric), 0) into v_pp from jsonb_array_elements(pro) e;
  select coalesce(sum((e->>'importe')::numeric), 0) into v_car from jsonb_array_elements(car) e;
  neto := v_prop - v_int - v_pp - v_car;
  return j || jsonb_build_object(
    'detalle', det, 'propias', pro, 'cargos', car, 'cargos_eur', round(v_car, 2),
    'reservas', jsonb_array_length(det),
    'noches', (select coalesce(sum((e->>'noches')::numeric), 0) from jsonb_array_elements(det) e),
    'total', (select round(coalesce(sum((e->>'total')::numeric), 0), 2) from jsonb_array_elements(det) e),
    'iva', (select round(coalesce(sum((e->>'iva')::numeric), 0), 2) from jsonb_array_elements(det) e),
    'comision', (select round(coalesce(sum((e->>'comision')::numeric), 0), 2) from jsonb_array_elements(det) e),
    'loto', (select round(coalesce(sum((e->>'loto')::numeric), 0), 2) from jsonb_array_elements(det) e),
    'propietario', round(v_prop, 2), 'internet', v_int,
    'estancias_prop', jsonb_array_length(pro), 'estancias_prop_eur', round(v_pp, 2),
    'a_pagar', greatest(round(neto, 2), 0), 'pendiente', greatest(round(-neto, 2), 0),
    'periodo', jsonb_build_object('desde', ds, 'hasta', hs));
end $$;
revoke all on function privado.prop_mes_json(text, text, text) from public, anon, authenticated;
revoke all on function privado.prop_en_periodo(text, date) from public, anon, authenticated;
revoke all on function privado.prop_meses_de(text) from public, anon, authenticated;

-- Que las apps de propietarios, la liquidación, las facturas de Loto y las de huéspedes usen el periodo
do $$
declare f text; d text; d2 text;
begin
  foreach f in array array['public.prop_inicio(text)','public.prop_anio(text,text,integer)','public.prop_calendario(text,text,date)',
                           'public.prop_liquidacion(text,text,text)','public.prop_mes(text,text,text)'] loop
    d := pg_get_functiondef(f::regprocedure);
    d2 := replace(d, 'prop_mes_json(v_piso, to_char(h, ''YYYY-MM''))', 'prop_mes_json(v_piso, to_char(h, ''YYYY-MM''), p.id)');
    d2 := replace(d2, 'prop_mes_json(v_piso, to_char(h - interval ''1 month'', ''YYYY-MM''))', 'prop_mes_json(v_piso, to_char(h - interval ''1 month'', ''YYYY-MM''), p.id)');
    d2 := replace(d2, 'prop_mes_json(v_piso, m)', 'prop_mes_json(v_piso, m, p.id)');
    d2 := replace(d2, 'prop_mes_json(v_piso, mm)', 'prop_mes_json(v_piso, mm, p.id)');
    d2 := replace(d2, 'prop_mes_json(v_piso, p_mes)', 'prop_mes_json(v_piso, p_mes, p.id)');
    d2 := replace(d2, 'privado.prop_meses()', 'privado.prop_meses_de(p.id)');
    d2 := replace(d2, 'r.apartamento = v_piso and r.desaparecida is null', 'r.apartamento = v_piso and r.desaparecida is null and privado.prop_en_periodo(p.id, r.salida)');
    if d2 = d then raise exception 'no cambió %', f; end if; execute d2;
  end loop;

  d := pg_get_functiondef('privado.liq_mes_holded(text)'::regprocedure);
  d2 := replace(d, 'prop_mes_json(v_piso, p_mes)', 'prop_mes_json(v_piso, p_mes, pr.id)');
  if d2 = d then raise exception 'no cambió liq_mes_holded'; end if; execute d2;

  d := pg_get_functiondef('privado.fac_preparar()'::regprocedure);
  d2 := replace(d, 'and rv.salida >= desde and rv.entrada <= hoy + dias', 'and rv.salida >= desde and rv.entrada <= hoy + dias and privado.prop_en_periodo(p.id, rv.salida)');
  if d2 = d then raise exception 'no cambió fac_preparar'; end if; execute d2;
end $$;

-- Estancias de Copo desde el 14/12 (aún sin factura) pasan a Christian
update privado.fac_estancias set propietario = 'copo-christian'
 where piso = 'Copo' and propietario = 'copo' and salida >= '2026-12-14' and estado = 'abierta'
   and not exists (select 1 from privado.fac_facturas f where f.reserva = fac_estancias.reserva and f.estado <> 'anulada');
