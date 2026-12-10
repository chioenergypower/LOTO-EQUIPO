-- 102 · Estancias de más de 30 noches: EXENTAS de IVA (Chio, 10/12/2026, con la guía del RDL 29/2026)
-- Ley: art. 20.Uno.23.º e´) LIVA (redacción del art. 7 del RDL 29/2026): vivienda amueblada 30 noches o menos → 10 %;
-- más de 30 noches sin servicios de hotel → exenta. Del 1 al 31 son 30 noches (lleva IVA); 31 o más, exenta.
--  · ajustes.rendimiento_reglas.iva_max_noches = 30.
--  · privado.rend_reserva gana el parámetro p_noches (por defecto null = como antes). Si la reserva es de la forma nueva y
--    noches > 30 → IVA 0 y forma 'exenta' (la limpieza sigue dentro y el reparto igual). Se cambia la firma: se quita la de
--    5 parámetros y se crea la de 6 con valor por defecto (las llamadas antiguas siguen funcionando).
--  · rend_mes, chio_rendimiento y chio_admin_grupo pasan las noches.
--  · privado.fac_facturar_estancia: estancia de más de 30 noches → factura con IVA 0 % (exenta). La factura dice por qué.
-- Nada se borra de datos.

update ajustes set valor = valor || '{"iva_max_noches": 30}'::jsonb where clave = 'rendimiento_reglas';

drop function if exists privado.rend_reserva(text, numeric, numeric, numeric, date);
create or replace function privado.rend_reserva(p_piso text, p_total numeric, p_com numeric, p_lim numeric, p_salida date, p_noches int default null)
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado' as $function$
declare cfg jsonb; rg jsonb; t numeric := coalesce(p_total, 0); c numeric := coalesce(p_com, 0); l numeric := coalesce(p_lim, 0);
  pct numeric; mn numeric; v_iva numeric := 0; base numeric; loto numeric; prop numeric; nuevo boolean; resta boolean := true; tipo numeric;
  exenta boolean := false;
begin
  select valor into cfg from ajustes where clave = 'rendimiento_reglas'; cfg := coalesce(cfg, '{}'::jsonb);
  rg := coalesce(cfg->'pisos'->p_piso, cfg->'defecto', '{"pct":30,"min":100}'::jsonb);
  pct := coalesce((rg->>'pct')::numeric, 30); mn := coalesce((rg->>'min')::numeric, 100);
  if rg ? 'min_desde' and p_salida >= (rg->'min_desde'->>'fecha')::date then mn := (rg->'min_desde'->>'min')::numeric; end if;  -- sql/100
  tipo := coalesce((cfg->>'iva')::numeric, 10);
  nuevo := p_salida >= coalesce((cfg->>'iva_desde')::date, date '2026-12-01');
  exenta := nuevo and coalesce(p_noches, 0) > coalesce((cfg->>'iva_max_noches')::int, 30);  -- sql/102
  if rg ? 'por_reserva' then
    base := t - c; loto := least(greatest(base, 0), (rg->>'por_reserva')::numeric); prop := greatest(base, 0) - loto;
    return jsonb_build_object('base', round(base, 2), 'iva', 0, 'loto', round(loto, 2), 'propietario', round(prop, 2), 'forma', 'propia', 'limpieza_resta', false);
  end if;
  if nuevo then
    v_iva := case when exenta then 0 else round(t * tipo / (100 + tipo), 2) end; base := t - v_iva - c; resta := false;
  else
    base := t - c - l;
    if not (rg ? 'fijo') and base < mn then base := t - c; resta := false; end if;
  end if;
  if base <= 0 then loto := 0; prop := 0;
  else
    if rg ? 'fijo' then
      loto := case when base <= coalesce((rg->>'hasta')::numeric, 1500) then least(base, (rg->>'fijo')::numeric) else round(base * pct / 100, 2) end;
    else
      loto := least(base, greatest(round(base * pct / 100, 2), mn));
    end if;
    prop := base - loto + v_iva;
  end if;
  return jsonb_build_object('base', round(base, 2), 'iva', v_iva, 'loto', round(loto, 2), 'propietario', round(prop, 2),
    'forma', case when exenta then 'exenta' when nuevo then 'iva' else 'antes' end, 'limpieza_resta', resta);
end $function$;
revoke all on function privado.rend_reserva(text, numeric, numeric, numeric, date, int) from public, anon, authenticated;

do $$
declare d text; f text;
begin
  foreach f in array array['privado.rend_mes(text,text)', 'public.chio_rendimiento(text,text,text)'] loop
    d := pg_get_functiondef(f::regprocedure);
    d := replace(d, 'privado.rend_reserva(x.apartamento, x.total, x.comision, x.extras, x.salida)',
                    'privado.rend_reserva(x.apartamento, x.total, x.comision, x.extras, x.salida, x.noches::int)');
    if d !~ 'x\.salida, x\.noches::int\)' then raise exception 'sql/102: % no encaja', f; end if;
    execute d;
  end loop;
  d := pg_get_functiondef('public.chio_admin_grupo(text,text)'::regprocedure);
  d := replace(d, 'privado.rend_reserva(r.apartamento, r.total, r.com, r.lim, r.salida)',
                  'privado.rend_reserva(r.apartamento, r.total, r.com, r.lim, r.salida, r.noches::int)');
  if d !~ 'r\.salida, r\.noches::int\)' then raise exception 'sql/102: chio_admin_grupo no encaja'; end if;
  execute d;
  d := pg_get_functiondef('privado.fac_facturar_estancia(text)'::regprocedure);
  d := replace(d, 'v_pct := coalesce((cfg->>''fac_iva'')::numeric, 10);',
    'v_pct := coalesce((cfg->>''fac_iva'')::numeric, 10);
  if e.noches > coalesce((select (a.valor->>''iva_max_noches'')::int from ajustes a where a.clave = ''rendimiento_reglas''), 30) then v_pct := 0; end if;  -- sql/102: exenta');
  if d !~ 'sql/102: exenta' then raise exception 'sql/102: fac_facturar_estancia no encaja'; end if;
  execute d;
end $$;
