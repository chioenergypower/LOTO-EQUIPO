-- APLICADO 22/12 con el sí de Chio (migración chico_chica_todos_hasta_10_enero_y_arreglo_solo_186)
-- sql/186 · Chio 22/12 (R-22.12-REPARTO-CHICO-CHICA-TODOS-HASTA-10-ENERO)
-- 1) Hasta el 10/01/2027: siempre parejas de 2, una chica (Yudi, Julieta, Grishell) y un chico (Denzel, Seba, José Luis).
--    Trabajan TODOS: tantas parejas como haga falta para que nadie se quede en casa (hasta 3; cada pareja al menos 1 piso).
--    Sin el descanso de «6 días seguidos» hasta el 10/01. Si falta alguien, los sueltos forman chico+chica; si queda uno solo, ese día no limpia.
-- 2) Arreglo AUTOMÁTICO cada 10 min (y tras cada reparto), desde HOY, sin preguntar (permiso de Chio 22/12):
--    (solo dentro de los 15 días del reparto) pisos sin pareja, solapes (alguien en dos parejas el mismo día), Grishell+Denzel, 3 chicos, Suite Avalanch mal,
--    y hasta el 10/01 parejas que no sean chico+chica → se pasan a la pareja que vale con menos trabajo (pareja_con_menos).
--    Si el cambio es de hoy o mañana, se avisa en la app a quien deja el piso y a quien lo recibe. Nada empezado se toca.
-- No se borra nada.

update ajustes set valor = valor || jsonb_build_object('parejas_fijas_hasta', '2027-01-10', 'chico_chica_hasta', '2027-01-10',
  'chicas', jsonb_build_array('yudi', 'julieta', 'grishell'), 'chicos', jsonb_build_array('denzel', 'seba', 'jose_luis'))
where clave = 'reparto_equipo';

do $m$
declare f text := pg_get_functiondef('privado.plan_reparto'::regproc); a1 text; a2 text; a3 text;
begin
  a1 := $a$    if 'jose_luis' = any(v_av) and (select count(*) from generate_series(1, 6) n$a$;
  a2 := $a$      v_ng := least(3, greatest(1, ceil(v_nl / 6.0)::int));$a$;
  a3 := $a$      if cardinality(v_sobra) >= 2 and not (v_sobra[1:2] @> array['grishell', 'denzel']) then
        v_cand := v_cand || jsonb_build_array(to_jsonb(v_sobra[1:2]));
      elsif cardinality(v_sobra) >= 1 and jsonb_array_length(v_cand) < v_ng then
        v_cand := v_cand || jsonb_build_array(to_jsonb(v_sobra[1:1]));
      end if;$a$;
  if strpos(f, a1) = 0 or strpos(f, a2) = 0 or strpos(f, a3) = 0 then raise exception 'plan_reparto ha cambiado: no se aplica 186'; end if;
  f := replace(f, a1, $b$    if not (v_fh is not null and d <= v_fh) and 'jose_luis' = any(v_av) and (select count(*) from generate_series(1, 6) n$b$);  -- 186: en Navidad trabajan todos
  f := replace(f, a2, $b$      v_ng := least(3, greatest(1, v_nl));  -- 186: trabajan todos (cada pareja al menos 1 piso)$b$);
  f := replace(f, a3, $b$      -- 186: los sueltos, chica con chico (nunca Grishell con Denzel); uno solo no limpia
      v_cand := v_cand || coalesce((select jsonb_agg(jsonb_build_array(ca, co)) from (
          select ca, co from unnest(v_sobra) ca, unnest(v_sobra) co
          where v_cfg->'chicas' ? ca and v_cfg->'chicos' ? co and not (ca = 'grishell' and co = 'denzel') limit 1) z), '[]');$b$);
  execute f;
end $m$;

-- Pareja que vale: hasta el 10/01, además, una chica y un chico
create or replace function privado.equipo_vale(p_fecha date, p_personas text[]) returns boolean
language sql stable set search_path to 'public', 'privado' as $f$
  select cardinality(p_personas) >= 2
     and (select count(*) from unnest(p_personas) u where u in ('seba','jose_luis','denzel','charlie')) < 3
     and not p_personas @> array['grishell','denzel']
     and not (p_fecha = date '2026-12-21' and 'charlie' = any(p_personas))
     and (p_fecha > coalesce((select (valor->>'chico_chica_hasta')::date from ajustes where clave = 'reparto_equipo'), date '2000-01-01')
          or (cardinality(p_personas) = 2
              and exists (select 1 from ajustes a, unnest(p_personas) u where a.clave = 'reparto_equipo' and a.valor->'chicas' ? u)
              and exists (select 1 from ajustes a, unnest(p_personas) u where a.clave = 'reparto_equipo' and a.valor->'chicos' ? u)))
$f$;

-- El vigía también avisa de parejas que no son chico+chica (hasta el 10/01)
do $m$
declare f text := pg_get_functiondef('privado.reparto_reglas_fallos'::regproc); a1 text;
begin
  a1 := $a$    union all
    select fecha, to_char(fecha,'DD/MM') || ' SUITE AVALANCH MAL: '$a$;
  if strpos(f, a1) = 0 then raise exception 'reparto_reglas_fallos ha cambiado: no se aplica 186'; end if;
  f := replace(f, a1, $b$    union all
    select fecha, to_char(fecha,'DD/MM') || ' NO ES CHICO+CHICA: ' || apartamento || ' (' || array_to_string(personas,'+') || ')'
      from tareas_limpieza where fecha between p_desde and p_hasta and origen is distinct from 'prueba' and inicio is null
       and tipo in ('salida','salida-entrada','limpieza') and cardinality(personas) >= 2 and apartamento <> 'Casa Chio'
       and not privado.equipo_vale(fecha, personas)
       and not ((select count(*) from unnest(personas) u where u in ('seba','jose_luis','denzel','charlie')) >= 3 or personas @> array['grishell','denzel'])
$b$ || a1);
  execute f;
end $m$;

-- Arreglo automático (permiso de Chio 22/12: «que se cambie automáticamente, sin decisión ninguna»)
create or replace function privado.reparto_autoarreglo(p_ensayo boolean default false) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare h date := (now() at time zone 'Europe/Madrid')::date; v_fin date := h + coalesce((select (valor #>> '{}')::int from ajustes where clave = 'reparto_dias'), 15) - 1; r record; v_new text[]; n int := 0; v_vueltas int := 0; v_hecho jsonb := '[]'; p text;
begin
  perform set_config('loto.auto', 'si', true);
  loop
    v_vueltas := v_vueltas + 1;
    select t.id, t.fecha, t.apartamento, t.personas into r
    from tareas_limpieza t
    where t.fecha between h and v_fin and t.origen is distinct from 'prueba' and t.apartamento <> 'Casa Chio'
      and t.tipo in ('salida', 'salida-entrada', 'limpieza') and t.inicio is null and t.fin is null and t.activado is null
      and coalesce(t.nota, '') not ilike '%NO LIMPIAR%'
      and not (t.id = any(coalesce((select array_agg((e->>'id')::bigint) from jsonb_array_elements(v_hecho) e), '{}')))
      and (coalesce(cardinality(t.personas), 0) < 2
           or not privado.equipo_vale(t.fecha, t.personas)
           or not privado.equipo_vale_piso(t.apartamento, t.personas)
           or t.id in (select s.tarea_b from privado.solapes_personas s where s.fecha = t.fecha))
    order by t.fecha, t.id limit 1;
    exit when not found or v_vueltas > 60;
    v_new := privado.pareja_con_menos(r.fecha, r.apartamento);
    v_hecho := v_hecho || jsonb_build_array(jsonb_build_object('id', r.id, 'fecha', r.fecha, 'piso', r.apartamento, 'antes', r.personas, 'ahora', v_new));
    continue when v_new is null or v_new = r.personas or not privado.equipo_vale(r.fecha, v_new) or not privado.equipo_vale_piso(r.apartamento, v_new);
    if p_ensayo then n := n + 1; continue; end if;
    update tareas_limpieza set personas = v_new where id = r.id and inicio is null and fin is null and activado is null;
    if found then
      n := n + 1;
      insert into privado.icnea_cambios(accion, fecha, apartamento, detalle)
      values ('reparto_autoarreglo', r.fecha, r.apartamento, jsonb_build_object('antes', r.personas, 'ahora', v_new));
      if r.fecha <= h + 1 then
        for p in select distinct u from unnest(coalesce(r.personas, '{}') || v_new) u where u <> all(coalesce(r.personas, '{}')) or u <> all(v_new) loop
          insert into mensajes(de, para, apartamento, texto)
          values ('recepcion', p, r.apartamento, '🔄 Cambio en el reparto de ' || case when r.fecha = h then 'hoy' else 'mañana' end || ': '
                  || upper(r.apartamento) || case when p = any(v_new) then ' pasa a ti (' || privado._nombres(v_new) || ').' else ' ya no es tuyo; lo hacen ' || privado._nombres(v_new) || '.' end);
        end loop;
      end if;
    end if;
  end loop;
  return jsonb_build_object('arreglados', n, 'mirados', v_hecho);
end $f$;

do $m$
declare f text := pg_get_functiondef('privado.reparto_reglas_vigilar'::regproc); a1 text;
begin
  a1 := '  perform privado.jornada_abierta_vigilar();';
  if strpos(f, a1) = 0 then raise exception 'reparto_reglas_vigilar ha cambiado: no se aplica 186'; end if;
  f := replace(f, a1, a1 || E'\n  perform privado.reparto_autoarreglo();  -- 186: primero se arregla solo; luego se avisa de lo que quede');
  execute f;
end $m$;

do $m$
declare f text := pg_get_functiondef('privado.repartir_activaciones'::regproc); a1 text;
begin
  a1 := E'    perform privado._aplicar_reparto(greatest(p_desde, current_date + v_cong), current_date + v_dias - 1);\n  end if;';
  if strpos(f, a1) = 0 then raise exception 'repartir_activaciones ha cambiado: no se aplica 186'; end if;
  f := replace(f, a1, a1 || E'\n  perform privado.reparto_autoarreglo();  -- 186');
  execute f;
end $m$;
