-- 76 · AUSENCIAS: dónde se apunta «X no trabaja tal día» (pedido 2 del plan de automatizar, 07/12)
-- Aplicado en real el 08/12/2026 (revisión automática de Code de las 22:00).
--
-- QUÉ HACE
--   · Tabla privado.ausencias (persona, desde, hasta, motivo). Nunca se borra: se anula.
--   · privado.ausentes_dia(fecha)            → quién no trabaja ese día.
--   · privado.ausencia_apuntar(persona, desde, hasta, motivo, por)  → la apunta, vuelve a repartir lo
--       automático (lo que no está hecho a mano ni empezado, de pasado mañana en adelante) y devuelve
--       las tareas en las que esa persona SIGUE puesta (hechas a mano, hoy o mañana) para cambiarlas
--       con privado.tarea_personas.
--   · privado.ausencia_quitar(id, por)       → la anula y vuelve a repartir.
--   · privado.ausencias_ver(desde, hasta)    → lista.
--   · El reparto automático (privado.plan_reparto) ya no pone a quien no trabaja: sale de su grupo;
--     si su compañero se queda solo, hace pareja con Charlie si Charlie trabaja ese día y está sin grupo;
--     si no, se une al grupo más pequeño (regla de Chio 08/12: no se le da un piso entero a uno solo).
--   · Las limpiezas nuevas que entran de ICNEA (privado.pareja_con_menos) no van a un grupo con un ausente.
--   Sin ausencias apuntadas todo reparte EXACTAMENTE igual que antes (comprobado con huella antes/después).
--
-- CÓMO DESHACERLO
--   1) Reparto como antes: ejecutar el bloque «DESHACER» del final (quita los tres retoques de plan_reparto
--      y vuelve a dejar pareja_con_menos como estaba).
--   2) drop function privado.ausencia_apuntar(text, date, date, text, text);
--      drop function privado.ausencia_quitar(bigint, text);
--      drop function privado.ausencias_ver(date, date);
--      drop function privado.ausentes_dia(date);
--   3) La tabla privado.ausencias se deja (no se borran datos). Si está vacía: drop table privado.ausencias;

create table if not exists privado.ausencias (
  id            bigint generated always as identity primary key,
  persona       text not null references public.equipo(id),
  desde         date not null,
  hasta         date not null,
  motivo        text,
  apuntado_por  text not null default 'Claude',
  creado        timestamptz not null default now(),
  anulada       timestamptz,
  anulada_por   text,
  constraint ausencias_fechas check (hasta >= desde)
);
alter table privado.ausencias enable row level security;
create index if not exists ausencias_dias on privado.ausencias (desde, hasta) where anulada is null;

create or replace function privado.ausentes_dia(p_fecha date default ((now() at time zone 'Europe/Madrid'))::date)
returns text[] language sql stable security definer set search_path to 'public', 'privado', 'pg_temp' as $$
  select coalesce(array_agg(distinct a.persona order by a.persona), '{}'::text[])
  from privado.ausencias a where a.anulada is null and p_fecha between a.desde and a.hasta
$$;

create or replace function privado.ausencias_ver(p_desde date default ((now() at time zone 'Europe/Madrid'))::date, p_hasta date default null)
returns jsonb language sql stable security definer set search_path to 'public', 'privado', 'pg_temp' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'persona', a.persona, 'desde', a.desde, 'hasta', a.hasta,
           'motivo', a.motivo, 'apuntado_por', a.apuntado_por) order by a.desde, a.persona), '[]'::jsonb)
  from privado.ausencias a
  where a.anulada is null and a.hasta >= p_desde and a.desde <= coalesce(p_hasta, p_desde + 60)
$$;

create or replace function privado.ausencia_apuntar(p_persona text, p_desde date, p_hasta date default null,
                                                    p_motivo text default null, p_por text default 'Claude')
returns jsonb language plpgsql security definer set search_path to 'public', 'privado', 'pg_temp' as $$
declare
  h date := (now() at time zone 'Europe/Madrid')::date;
  v_p text := lower(trim(coalesce(p_persona, '')));
  v_h date := coalesce(p_hasta, p_desde);
  v_id bigint; v_t jsonb; v_r jsonb; v_err text; v_ya boolean := false;
begin
  if not exists (select 1 from equipo e where e.id = v_p and e.activo) then
    return jsonb_build_object('ok', false, 'motivo', 'persona_no_valida',
                              'validas', (select jsonb_agg(e.id order by e.id) from equipo e where e.activo));
  end if;
  if p_desde is null or v_h < p_desde then return jsonb_build_object('ok', false, 'motivo', 'fechas_mal'); end if;
  if v_h < h then return jsonb_build_object('ok', false, 'motivo', 'pasada'); end if;
  if v_h > p_desde + 92 then return jsonb_build_object('ok', false, 'motivo', 'mas_de_3_meses'); end if;

  select a.id into v_id from privado.ausencias a
  where a.persona = v_p and a.anulada is null and a.desde <= p_desde and a.hasta >= v_h order by a.id limit 1;
  if v_id is not null then
    v_ya := true;
  else
    insert into privado.ausencias(persona, desde, hasta, motivo, apuntado_por)
    values (v_p, p_desde, v_h, nullif(trim(coalesce(p_motivo, '')), ''), coalesce(nullif(trim(p_por), ''), 'Claude'))
    returning id into v_id;
    begin
      perform privado.repartir_activaciones();
    exception when others then v_err := sqlerrm;
    end;
  end if;

  select jsonb_agg(jsonb_build_object('id', t.id, 'fecha', t.fecha, 'apartamento', t.apartamento, 'tipo', t.tipo,
           'personas', t.personas, 'a_mano', t.personas_manual, 'empezada', t.inicio is not null) order by t.fecha, t.apartamento)
    into v_t
  from tareas_limpieza t
  where t.fecha between greatest(p_desde, h) and v_h and t.fin is null and t.origen is distinct from 'prueba'
    and (v_p = any(t.personas) or v_p = any(coalesce(t.solo_camas, '{}')));

  -- cómo quedan repartidos esos días (máx. 14), para que quien apunta la ausencia lo revise
  select jsonb_agg(jsonb_build_object('fecha', s.fecha, 'grupos', s.g) order by s.fecha) into v_r from (
    select z.fecha, jsonb_agg(jsonb_build_object('personas', z.personas, 'pisos', z.n) order by z.n desc) g
    from (select t.fecha, t.personas, count(*) n from tareas_limpieza t
          where t.fecha between greatest(p_desde, h) and least(v_h, greatest(p_desde, h) + 13)
            and t.tipo in ('salida', 'salida-entrada') and t.origen is distinct from 'prueba' and t.fin is null
          group by 1, 2) z
    group by z.fecha) s;

  return jsonb_build_object('ok', true, 'id', v_id, 'ya_estaba', v_ya, 'persona', v_p, 'desde', p_desde, 'hasta', v_h,
    'sigue_puesta_en', coalesce(v_t, '[]'::jsonb), 'reparto_de_esos_dias', coalesce(v_r, '[]'::jsonb),
    'nota', case when v_t is null then 'No está en ninguna tarea de esos días.'
                 else 'En estas tareas sigue puesta (hechas a mano, o de hoy y mañana): cámbialas con privado.tarea_personas.' end,
    'error_reparto', v_err);
end $$;

create or replace function privado.ausencia_quitar(p_id bigint, p_por text default 'Claude')
returns jsonb language plpgsql security definer set search_path to 'public', 'privado', 'pg_temp' as $$
declare v_a privado.ausencias; v_err text;
begin
  select * into v_a from privado.ausencias where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  if v_a.anulada is not null then return jsonb_build_object('ok', true, 'ya_estaba', true); end if;
  update privado.ausencias set anulada = now(), anulada_por = coalesce(nullif(trim(p_por), ''), 'Claude') where id = p_id;
  begin
    perform privado.repartir_activaciones();
  exception when others then v_err := sqlerrm;
  end;
  return jsonb_build_object('ok', true, 'persona', v_a.persona, 'desde', v_a.desde, 'hasta', v_a.hasta, 'error_reparto', v_err);
end $$;

revoke all on function privado.ausentes_dia(date) from public, anon, authenticated;
revoke all on function privado.ausencias_ver(date, date) from public, anon, authenticated;
revoke all on function privado.ausencia_apuntar(text, date, date, text, text) from public, anon, authenticated;
revoke all on function privado.ausencia_quitar(bigint, text) from public, anon, authenticated;

-- Limpiezas nuevas de ICNEA: nunca a un grupo con alguien que no trabaja ese día
create or replace function privado.pareja_con_menos(p_fecha date, p_apartamento text)
returns text[] language sql stable security definer set search_path to 'public', 'privado' as $function$
  with n as (
    select edificio, portal from apartamentos where id = p_apartamento
  ), g as (
    select (select array_agg(x order by x) from unnest(t.personas) x) as clave,
           (min(t.personas::text))::text[] as pareja,
           sum(coalesce(a.minutos, 60)) as minutos,
           coalesce(bool_or(a.edificio = (select edificio from n) and a.portal is not distinct from (select portal from n)), false) as mismo_portal,
           coalesce(bool_or(a.edificio = (select edificio from n)), false) as mismo_edificio
    from tareas_limpieza t
    left join apartamentos a on a.id = t.apartamento
    where t.fecha = p_fecha and t.tipo in ('salida', 'salida-entrada')
      and t.origen is distinct from 'prueba'
      and t.apartamento <> p_apartamento
      and cardinality(t.personas) > 0
    group by 1
  )
  select coalesce(
    (select pareja from g where not pareja && privado.ausentes_dia(p_fecha)
      order by minutos, mismo_portal desc, mismo_edificio desc, pareja::text limit 1),
    nullif(array(select p from unnest(array['yudi', 'julieta', 'jose_luis', 'seba', 'grishell', 'denzel']) with ordinality q(p, o)
                 where p <> all(privado.ausentes_dia(p_fecha)) order by o limit 2), '{}'::text[]),
    array['yudi', 'julieta'])
$function$;

-- Reparto automático: tres retoques sobre la función que ya está en real (se comprueba que cada trozo existe una sola vez)
do $do$
declare
  v text := pg_get_functiondef('privado.plan_reparto(date,date)'::regprocedure);
  a1 constant text := 'v_pair text[]; v_trio int := 0;';
  b1 constant text := 'v_pair text[]; v_trio int := 0; v_aus text[] := ''{}''; v_k2 int; v_s text;';
  a2 constant text := 'where not p = any(v_off) and (not v_desde ? p';
  b2 constant text := 'where not p = any(v_off) and not p = any(privado.ausentes_dia(d)) and (not v_desde ? p';
  a3 constant text := '    -- Grupo de 3: los días de tres parejas';
  b3 constant text := $b$    -- AUSENCIAS (sql/76): quien no trabaja ese día sale de su grupo; quien se queda solo se une al grupo más pequeño
    v_aus := privado.ausentes_dia(d);
    if cardinality(v_aus) > 0 then
      select coalesce(jsonb_agg(g.q order by g.o), '[]'::jsonb) into v_pairs
      from (select y.o, (select coalesce(jsonb_agg(x.e order by x.eo), '[]'::jsonb)
                         from jsonb_array_elements_text(y.pr) with ordinality x(e, eo) where not x.e = any(v_aus)) q
            from jsonb_array_elements(v_pairs) with ordinality y(pr, o)) g
      where jsonb_array_length(g.q) > 0;
      if jsonb_array_length(v_pairs) = 0 then
        update _plan p set nota = 'REVISAR: nadie disponible ese día (ausencias)'
         where p.fecha = d and p.tarea_id is not null and not p.fija and p.tipo in ('salida', 'salida-entrada');
        continue;
      end if;
      loop
        v_k2 := null;
        select (y.o - 1)::int into v_k2 from jsonb_array_elements(v_pairs) with ordinality y(pr, o)
        where jsonb_array_length(y.pr) = 1 order by y.o limit 1;
        exit when v_k2 is null;
        v_s := v_pairs -> v_k2 ->> 0;
        -- si Charlie trabaja ese día y no está en ningún grupo, hace pareja con quien se quedó solo
        if 'charlie' = any(v_av) and v_s <> 'charlie' and not v_pairs::text like '%"charlie"%' then
          v_pairs := jsonb_set(v_pairs, array[v_k2::text], jsonb_build_array(v_s, 'charlie'));
          continue;
        end if;
        exit when jsonb_array_length(v_pairs) <= 1;
        v_pairs := v_pairs - v_k2;
        select (y.o - 1)::int into v_k2 from jsonb_array_elements(v_pairs) with ordinality y(pr, o)
        order by jsonb_array_length(y.pr), y.o limit 1;
        v_pairs := jsonb_set(v_pairs, array[v_k2::text], (v_pairs -> v_k2) || to_jsonb(v_s));
      end loop;
    end if;

    -- Grupo de 3: los días de tres parejas$b$;
begin
  if v like '%AUSENCIAS (sql/76)%' then raise notice 'plan_reparto ya tiene las ausencias'; return; end if;
  if (length(v) - length(replace(v, a1, ''))) / length(a1) <> 1
     or (length(v) - length(replace(v, a2, ''))) / length(a2) <> 1
     or (length(v) - length(replace(v, a3, ''))) / length(a3) <> 1 then
    raise exception 'plan_reparto ha cambiado: no se aplica el retoque de ausencias';
  end if;
  v := replace(replace(replace(v, a1, b1), a2, b2), a3, b3);
  execute v;
end $do$;

-- DESHACER (solo el reparto; no borra nada):
-- do $do$
-- declare v text := pg_get_functiondef('privado.plan_reparto(date,date)'::regprocedure); i int; j int;
-- begin
--   v := replace(v, ' v_aus text[] := ''{}''; v_k2 int; v_s text;', '');
--   v := replace(v, ' and not p = any(privado.ausentes_dia(d))', '');
--   i := position('    -- AUSENCIAS (sql/76)' in v); j := position('    -- Grupo de 3: los días de tres parejas' in v);
--   if i > 0 and j > i then v := left(v, i - 1) || substr(v, j); end if;
--   execute v;
-- end $do$;
-- y volver a crear privado.pareja_con_menos sin «aus» (versión de sql anterior: sin el «where not pareja && …»
-- y con el último recurso fijo array['yudi','julieta']).
