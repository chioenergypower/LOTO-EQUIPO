-- sql/185 · APLICADO 22/12 con el sí de Chio (migración parejas_fijas_navidad_y_15_dias_185) · Chio 22/12 (R-22.12-APP-15-DIAS-TODOS-ACTUALIZADA)
-- 1) Hasta el 06/01/2027 el reparto automático usa PAREJAS FIJAS: Yudi+Denzel, Grishell+Seba, Julieta+José Luis.
--    1, 2 o 3 parejas según los pisos del día (hasta 6 pisos por pareja). Días de 1–2 pisos: la pareja de Grishell.
--    Si falta alguien de una pareja, los que quedan sueltos forman pareja (nunca Grishell con Denzel).
--    Suite Avalanch y Nature siguen con sus reglas (Suite: Yudi o Julieta; Nature: nunca Yudi ni Julieta).
--    Pasado el 06/01 vuelve solo el reparto de siempre. Todo en ajustes.reparto_equipo (parejas_fijas, parejas_fijas_hasta).
-- 2) El reparto mira 15 días (hoy + 14) y se recalcula también a las 23:00 y a las 08:15 (hora de Madrid).
-- 3) Aviso a las 08:00 si alguien del equipo de limpieza no tiene nada en 15 días o si hay limpiezas sin nadie.
-- Hoy y mañana siguen quietos (reparto_congelar_dias = 2). No se borra nada.

do $m$
declare f text := pg_get_functiondef('privado.plan_reparto'::regproc); a1 text; a2 text;
begin
  a1 := '  i int; k int; kc int; x record; u record; v_pair text[];';
  a2 := '    v_pairs := privado._jl_con_quien(v_pairs, v_av);  -- 182: José Luis siempre con Seba o Grishell';
  if strpos(f, a1) = 0 or strpos(f, a2) = 0 then raise exception 'plan_reparto ha cambiado: no se aplica 185'; end if;
  f := replace(f, a1, a1 || E'\n  v_fh date := (v_cfg->>''parejas_fijas_hasta'')::date; v_fijo boolean; v_cand jsonb; v_sobra text[]; v_ng int;  -- 185');
  f := replace(f, a2, $r$    -- 185 (Chio 22/12): en Navidad, parejas fijas; 1, 2 o 3 según los pisos (hasta 6 por pareja)
    v_fijo := v_fh is not null and d <= v_fh and jsonb_typeof(v_cfg->'parejas_fijas') = 'array';
    if v_fijo then
      v_ng := least(3, greatest(1, ceil(v_nl / 6.0)::int));
      select coalesce(jsonb_agg(z.g order by (v_nl <= 2 and not z.g ? 'grishell'), z.s), '[]') into v_cand
      from (select g, (select coalesce(sum((v_mins->>e)::numeric), 0) from jsonb_array_elements_text(g) e) s
            from jsonb_array_elements(v_cfg->'parejas_fijas') g
            where not exists (select 1 from jsonb_array_elements_text(g) e where not e = any(v_av))) z;
      v_sobra := array(select e from jsonb_array_elements(v_cfg->'parejas_fijas') g, jsonb_array_elements_text(g) e
                       where e = any(v_av) and exists (select 1 from jsonb_array_elements_text(g) e2 where not e2 = any(v_av)));
      if cardinality(v_sobra) >= 2 and not (v_sobra[1:2] @> array['grishell', 'denzel']) then
        v_cand := v_cand || jsonb_build_array(to_jsonb(v_sobra[1:2]));
      elsif cardinality(v_sobra) >= 1 and jsonb_array_length(v_cand) < v_ng then
        v_cand := v_cand || jsonb_build_array(to_jsonb(v_sobra[1:1]));
      end if;
      if jsonb_array_length(v_cand) > 0 then
        v_pairs := (select jsonb_agg(q.c order by q.n) from jsonb_array_elements(v_cand) with ordinality q(c, n) where q.n <= v_ng);
      else
        v_fijo := false;
      end if;
    end if;
    if not v_fijo then
      v_pairs := privado._jl_con_quien(v_pairs, v_av);  -- 182: José Luis siempre con Seba o Grishell
    end if;$r$);
  execute f;
end $m$;

update ajustes set valor = valor || jsonb_build_object(
  'parejas_fijas', jsonb_build_array(jsonb_build_array('yudi', 'denzel'), jsonb_build_array('grishell', 'seba'), jsonb_build_array('julieta', 'jose_luis')),
  'parejas_fijas_hasta', '2027-01-06')
where clave = 'reparto_equipo';
insert into ajustes(clave, valor) values ('reparto_dias', '15') on conflict (clave) do update set valor = excluded.valor;

-- Aviso de huecos (08:00 Madrid)
create or replace function privado.reparto_huecos_avisar() returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_sin text; v_vacias int; v_txt text;
begin
  select string_agg(initcap(replace(e.id, '_', ' ')), ', ') into v_sin
  from equipo e
  where e.activo and e.id in (select jsonb_array_elements_text(valor -> 'orden') from ajustes where clave = 'reparto_equipo')
    and not exists (select 1 from tareas_limpieza t where t.fecha between current_date and current_date + 14
                    and t.origen is distinct from 'prueba' and e.id = any(t.personas));
  select count(*) into v_vacias from tareas_limpieza t
  where t.fecha between current_date and current_date + 14 and t.origen is distinct from 'prueba'
    and coalesce(cardinality(t.personas), 0) = 0 and t.tipo in ('activar', 'salida', 'salida-entrada')
    and coalesce(t.nota, '') not ilike '%NO LIMPIAR%' and t.fin is null;
  if v_sin is null and v_vacias = 0 then return jsonb_build_object('ok', true); end if;
  v_txt := '🧹 Reparto de los próximos 15 días: ' || concat_ws(' · ',
    case when v_sin is not null then 'sin ningún piso: ' || v_sin end,
    case when v_vacias > 0 then v_vacias || ' limpiezas sin nadie' end) || '.';
  perform privado.avisar('chio', v_txt);
  insert into rec_notas(de, para, texto, importante, tipo) values ('Code', 'Claude', v_txt || ' (aviso automático de las 08:00)', true, 'nota');
  return jsonb_build_object('ok', false, 'texto', v_txt);
end $f$;

select cron.schedule('reparto-noche', '0 22 * * *', $$select privado.repartir_activaciones(current_date)$$);
select cron.schedule('reparto-manana', '15 7 * * *', $$select privado.repartir_activaciones(current_date)$$);
select cron.schedule('reparto-huecos', '0 7 * * *', $$select privado.reparto_huecos_avisar()$$);
