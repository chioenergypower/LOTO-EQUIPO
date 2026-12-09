-- Aplicado en producción el 09/12/2026 como migración «panel_chio_77_pagos_salida_descuentos_20261209» (versión 20261209090151).
-- SQL 77 (09/12/2026) · Panel de Chio: «Pagado» se tacha y se puede deshacer, enlace al correo,
-- Emails solo con lo importante, meses por fecha de SALIDA, Blossom/Amanecer/Edén/Suite Avalanch
-- como pisos de propietarios, descuentos (alquiler, luz) en Equipo. Sin borrar nada.
alter table privado.chio_pendientes add column if not exists enlace text;

create table if not exists privado.chio_descuentos (
  id bigint generated always as identity primary key,
  persona text not null references public.equipo(id),
  mes text not null check (mes ~ '^\d{4}-\d{2}$'),
  concepto text not null,
  importe numeric not null check (importe > 0),
  creado timestamptz not null default now(),
  anulado timestamptz);
alter table privado.chio_descuentos enable row level security;
revoke all on privado.chio_descuentos from anon, authenticated;

-- Reparto de UNA reserva (borrador de rendimiento). Reglas en ajustes.rendimiento_reglas.
create or replace function privado.rend_reserva(p_piso text, p_total numeric, p_com numeric, p_lim numeric, p_salida date)
returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare cfg jsonb; rg jsonb; t numeric := coalesce(p_total, 0); c numeric := coalesce(p_com, 0); l numeric := coalesce(p_lim, 0);
  pct numeric; mn numeric; v_iva numeric := 0; base numeric; loto numeric; prop numeric; nuevo boolean; resta boolean := true; tipo numeric;
begin
  select valor into cfg from ajustes where clave = 'rendimiento_reglas'; cfg := coalesce(cfg, '{}'::jsonb);
  rg := coalesce(cfg->'pisos'->p_piso, cfg->'defecto', '{"pct":30,"min":100}'::jsonb);
  pct := coalesce((rg->>'pct')::numeric, 30); mn := coalesce((rg->>'min')::numeric, 100);
  tipo := coalesce((cfg->>'iva')::numeric, 10);
  nuevo := p_salida >= coalesce((cfg->>'iva_desde')::date, date '2026-12-01');
  if rg ? 'por_reserva' then
    base := t - c; loto := least(greatest(base, 0), (rg->>'por_reserva')::numeric); prop := greatest(base, 0) - loto;
    return jsonb_build_object('base', round(base, 2), 'iva', 0, 'loto', round(loto, 2), 'propietario', round(prop, 2), 'forma', 'propia', 'limpieza_resta', false);
  end if;
  if nuevo then
    v_iva := round(t * tipo / (100 + tipo), 2); base := t - v_iva - c; resta := false;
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
    'forma', case when nuevo then 'iva' else 'antes' end, 'limpieza_resta', resta);
end $f$;
revoke all on function privado.rend_reserva(text, numeric, numeric, numeric, date) from public, anon, authenticated;

do $p$
declare d text; n text;
begin
  -- 1) chio_panel: Emails ya no sale del buzón de reservas; hechos recientes aparte; enlace; meses por salida
  d := pg_get_functiondef('public.chio_panel(text)'::regprocedure);
  n := regexp_replace(d, 'select coalesce\(jsonb_agg\(jsonb_build_object\(''id'', c\.id, ''cat'', c\.categoria.*?limit 80\) c;', 'j_mail := ''[]''::jsonb;');
  if n = d then raise exception 'parche panel: mail'; end if; d := n;
  n := replace(d, '''urgente'', c.urgente, ''creado'', c.creado) order by', '''urgente'', c.urgente, ''creado'', c.creado, ''enlace'', c.enlace) order by');
  if n = d then raise exception 'parche panel: enlace'; end if; d := n;
  n := replace(d, '''pendientes'', j_pend', '''pendientes'', j_pend, ''hechos'', (select coalesce(jsonb_agg(jsonb_build_object(''id'', c.id, ''tipo'', c.tipo, ''titulo'', c.titulo, ''detalle'', c.detalle, ''piso'', c.piso, ''importe'', c.importe, ''hecho'', c.hecho, ''respuesta'', c.respuesta, ''enlace'', c.enlace) order by c.hecho desc), ''[]''::jsonb) from privado.chio_pendientes c where c.hecho > now() - interval ''45 days'' and c.tipo in (''pago'', ''cobro'', ''email''))');
  if n = d then raise exception 'parche panel: hechos'; end if; d := n;
  n := replace(d, 'to_char(r.entrada, ''YYYY-MM'') mes, count(*) n, sum(r.noches) noches, round(sum(r.total)) total', 'to_char(r.salida, ''YYYY-MM'') mes, count(*) n, sum(r.noches) noches, round(sum(r.total)) total');
  if n = d then raise exception 'parche panel: mes'; end if; d := n;
  n := replace(d, 'and r.entrada >= date_trunc(''month'', h)::date and r.entrada < (date_trunc(''month'', h) + interval ''3 months'')::date', 'and r.salida >= date_trunc(''month'', h)::date and r.salida < (date_trunc(''month'', h) + interval ''3 months'')::date');
  if n = d then raise exception 'parche panel: rango'; end if; d := n;
  execute d;

  -- 2) chio_hacer: volver a abrir lo marcado por error
  d := (select pg_get_functiondef(pr.oid) from pg_proc pr join pg_namespace ns on ns.oid = pr.pronamespace where ns.nspname = 'public' and pr.proname = 'chio_hacer');
  n := replace(d, '  raise exception ''no_se_que'' using errcode = ''P0001'';',
    '  if p_que = ''pendiente_abrir'' then
    update privado.chio_pendientes set hecho = null, respuesta = null where id = (p->>''id'')::bigint and hecho is not null;
    if not found then return jsonb_build_object(''ok'', false, ''motivo'', ''no_existe''); end if;
    insert into rec_notas (de, para, texto, importante, tipo)
    select ''Chio'', ''Claude'', ''👑 CHIO ha vuelto a abrir «'' || c.titulo || ''» ('' || c.tipo || ''): lo marcó por error, sigue pendiente.'', false, ''aviso''
      from privado.chio_pendientes c where c.id = (p->>''id'')::bigint;
    return jsonb_build_object(''ok'', true);
  end if;
  raise exception ''no_se_que'' using errcode = ''P0001'';');
  if n = d then raise exception 'parche hacer'; end if;
  execute n;

  -- 3) chio_admin: los meses van por fecha de SALIDA
  d := pg_get_functiondef('public.chio_admin(text,text)'::regprocedure);
  n := replace(replace(d, 'r.entrada', 'r.salida'), 'to_char(x.entrada, ''YYYY-MM'') = mm.mes', 'to_char(x.salida, ''YYYY-MM'') = mm.mes');
  if n = d or position('to_char(x.salida' in n) = 0 or position('r.entrada' in n) > 0 then raise exception 'parche admin'; end if;
  execute n;

  -- 4) chio_admin_grupo: por salida; Blossom, Amanecer, Edén y Suite Avalanch son pisos de propietarios
  d := pg_get_functiondef('public.chio_admin_grupo(text,text)'::regprocedure);
  n := replace(d, 'to_char(x.entrada, ''YYYY-MM'') mes', 'to_char(x.salida, ''YYYY-MM'') mes');
  if n = d then raise exception 'parche grupo: mes'; end if; d := n;
  n := replace(d, 'and x.entrada >= m0 and x.entrada < m1', 'and x.salida >= m0 and x.salida < m1');
  if n = d then raise exception 'parche grupo: rango'; end if; d := n;
  n := replace(d, 'coalesce(g->''aparte'', ''[]''::jsonb)', 'coalesce(g->''propietarios'', ''[]''::jsonb)');
  if n = d then raise exception 'parche grupo: lista'; end if; d := n;
  n := replace(d, 'when ''todo'' then not (a.id = any(v_aval))', 'when ''todo'' then true');
  if n = d then raise exception 'parche grupo: todo'; end if; d := n;
  n := replace(d, 'when ''loto'' then not (a.id = any(v_ext || v_aparte || v_aval))', 'when ''loto'' then not (a.id = any(v_ext))');
  if n = d then raise exception 'parche grupo: loto'; end if; d := n;
  n := replace(d, 'when ''empresa'' then coalesce(a.propio, false) and not (a.id = any(v_ext || v_aparte || v_aval))', 'when ''empresa'' then coalesce(a.propio, false) and not (a.id = any(v_ext || v_aparte))');
  if n = d then raise exception 'parche grupo: empresa'; end if; d := n;
  n := replace(d, 'when ''propietarios'' then not coalesce(a.propio, false) and not (a.id = any(v_ext || v_aparte || v_aval))', 'when ''propietarios'' then (not coalesce(a.propio, false) or a.id = any(v_aparte)) and not (a.id = any(v_ext))');
  if n = d then raise exception 'parche grupo: propietarios'; end if; d := n;
  n := replace(d, 'coalesce(x.extras, 0) lim, coalesce(a.propio, false) propio,', 'coalesce(x.extras, 0) lim, (coalesce(a.propio, false) and not (x.apartamento = any(v_aparte))) propio,');
  if n = d then raise exception 'parche grupo: propio'; end if; d := n;
  n := replace(d, '(x.apartamento = any(v_aparte || v_aval)) aparte, x.salida,', 'false aparte, x.salida,');
  if n = d then raise exception 'parche grupo: aparte'; end if; d := n;
  n := regexp_replace(d, 'select r\.\*, case\s+when r\.aparte then null.*?end loto\s+from r\),',
    'select r.*, case when r.propio then r.total - r.com
        else r.total - r.com - (privado.rend_reserva(r.apartamento, r.total, r.com, r.lim, r.salida)->>''propietario'')::numeric end loto
      from r),');
  if n = d then raise exception 'parche grupo: reparto'; end if; d := n;
  execute d;

  -- 5) chio_equipo_mes: descuentos (alquiler, luz) restan de lo que queda por pagar
  d := pg_get_functiondef('privado.chio_equipo_mes(date)'::regprocedure);
  n := replace(d, '''queda'', round(coalesce(x.euros, 0) - coalesce(n.nomina, 0) - coalesce(pg.total, 0), 2)) as j',
    '''descuentos'', ds.total, ''desc_lista'', coalesce(ds.lista, ''[]''::jsonb),
                    ''queda'', round(coalesce(x.euros, 0) - coalesce(n.nomina, 0) - coalesce(pg.total, 0) - coalesce(ds.total, 0), 2)) as j');
  if n = d then raise exception 'parche equipo: queda'; end if; d := n;
  n := replace(d, 'where p.persona = x.id and p.mes = mm and p.anulado is null) pg on true',
    'where p.persona = x.id and p.mes = mm and p.anulado is null) pg on true
      left join lateral (
        select sum(q.importe) total, jsonb_agg(jsonb_build_object(''id'', q.id, ''concepto'', q.concepto, ''importe'', q.importe, ''fijo'', q.id is null) order by q.id nulls first) lista
          from (select null::bigint id, f->>''concepto'' concepto, (f->>''importe'')::numeric importe
                  from jsonb_array_elements(coalesce((select a.valor from ajustes a where a.clave = ''descuentos_fijos''), ''[]''::jsonb)) f
                 where f->>''persona'' = x.id and mm >= f->>''desde'' and (f->>''hasta'' is null or mm <= f->>''hasta'')
                union all
                select dd.id, dd.concepto, dd.importe from privado.chio_descuentos dd where dd.persona = x.id and dd.mes = mm and dd.anulado is null) q) ds on true');
  if n = d then raise exception 'parche equipo: lateral'; end if; d := n;
  n := replace(d, '''pagado'', (select sum((p->>''pagado'')::numeric) from jsonb_array_elements(pers) p),',
    '''pagado'', (select sum((p->>''pagado'')::numeric) from jsonb_array_elements(pers) p),
    ''descuentos'', (select sum((p->>''descuentos'')::numeric) from jsonb_array_elements(pers) p),');
  if n = d then raise exception 'parche equipo: total'; end if; d := n;
  execute d;
end $p$;

create or replace function public.chio_descuento(p_k text, p_persona text default null, p_mes text default null, p_concepto text default null, p_importe numeric default null, p_quitar bigint default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  perform _chio(p_k);
  if p_quitar is not null then
    update privado.chio_descuentos set anulado = now() where id = p_quitar and anulado is null;
    return jsonb_build_object('ok', found);
  end if;
  if p_mes is null or p_mes !~ '^\d{4}-\d{2}$' or not exists (select 1 from equipo e where e.id = p_persona)
     or coalesce(p_importe, 0) <= 0 or coalesce(p_importe, 0) > 20000 or coalesce(trim(p_concepto), '') = '' then
    return jsonb_build_object('ok', false, 'motivo', 'datos');
  end if;
  insert into privado.chio_descuentos (persona, mes, concepto, importe) values (p_persona, p_mes, left(trim(p_concepto), 80), round(p_importe, 2));
  return jsonb_build_object('ok', true);
end $f$;
revoke all on function public.chio_descuento(text, text, text, text, numeric, bigint) from public;
grant execute on function public.chio_descuento(text, text, text, text, numeric, bigint) to anon, authenticated;

-- ===== Datos ejecutados aparte el 09/12/2026 (no son estructura; los valores viven solo en la base) =====
-- ajustes 'admin_grupos' (lista 'propietarios'), 'rendimiento_reglas' (reglas de reparto por piso) y 'descuentos_fijos'.
-- Se apagó el reloj de Hacienda: select cron.unschedule('chio-hacienda-reloj');  (la tabla privado.hacienda se conserva)
-- Para volver a encenderlo: select cron.schedule('chio-hacienda-reloj', '0 8 * * *', 'select privado.hacienda_reloj()');
