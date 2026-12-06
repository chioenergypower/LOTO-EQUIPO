-- 25 · «Me voy» (solo José Luis), semáforo de tiempo, refuerzo de Yudi y hora de empezar.
-- APLICADO el 06/12/2026 con el OK de Chio («constrúyelo y directamente pásalo a modo real»).
-- Migraciones: me_voy_refuerzo_hora_inicio_20261206, refuerzo_reloj_textos_20261206, riesgo_tareas_sin_quien_se_fue_20261206.
-- Regla: privado.reglas_proyecto, clave R-06.12-JOSE-LUIS-SE-VA-YUDI-AYUDA.
--
-- Qué hace:
--   · me_voy(p_k): SOLO jose_luis. Sus pisos sin empezar se quedan con el compañero, se cierra su jornada y se avisa a recepción.
--   · privado.riesgo_tiempo_hoy: semáforo por persona (verde: acaba 30 min o más antes de la entrada; amarillo: menos de 30; rojo: no llega).
--     Uno solo tarda 80 min en un piso de 60 (ajuste refuerzo_min_solo). Sin hora de entrada se cuentan las 17:00; sin hora de salida, las 11:00.
--   · privado.refuerzo_reloj (cada 5 min): avisa a recepción si alguien sin compañero va justo o no llega, y propone refuerzo (Yudi primero).
--   · rec_refuerzo / solo_respuesta('ayuda'): añade a la persona de refuerzo a los pisos de salida y entrada pendientes y avisa a los dos.
--   · mi_refuerzo(p_k): lo que enseña la app de limpieza (botón «Me voy», pregunta «¿llegas?», hora de empezar hoy y mañana).
--   · privado.hora_inicio_limpieza(fecha): hora de empezar de cada persona = media hora antes de que quede libre su primer piso
--     (si alguno ya está libre: la hora normal, ajuste limpieza_hora_normal).
-- Interruptores (tabla ajustes): refuerzo_activo, hora_inicio_activo. Con 'false' todo esto se apaga y las apps siguen como antes.
-- En la app de limpieza no aparece ningún dato del huésped: solo piso, horas y peticiones.

create table if not exists privado.refuerzo_eventos (
  id bigint generated always as identity primary key,
  ts timestamptz not null default now(),
  fecha date not null,
  tipo text not null check (tipo in ('me_voy','riesgo','respuesta','refuerzo','terminado')),
  persona text not null,
  otra text,
  detalle jsonb not null default '{}'::jsonb
);
create index if not exists refuerzo_eventos_dia on privado.refuerzo_eventos (fecha, tipo, persona);
alter table privado.refuerzo_eventos enable row level security;
revoke all on privado.refuerzo_eventos from public, anon, authenticated;

insert into public.ajustes(clave, valor) values
  ('refuerzo_activo', 'true'::jsonb), ('refuerzo_min_solo', '80'::jsonb), ('refuerzo_margen_min', '30'::jsonb),
  ('hora_inicio_activo', 'true'::jsonb), ('limpieza_hora_normal', '"10:00"'::jsonb), ('limpieza_antes_min', '30'::jsonb)
on conflict (clave) do nothing;

CREATE OR REPLACE FUNCTION privado._hhmm(p text)
 RETURNS time without time zone
 LANGUAGE sql
 IMMUTABLE
AS $function$ select case when p ~ '^([01]?\d|2[0-3]):[0-5]\d$' then p::time end $function$
;

CREATE OR REPLACE FUNCTION privado._hm(p timestamp with time zone)
 RETURNS text
 LANGUAGE sql
 STABLE
AS $function$ select to_char(p at time zone 'Europe/Madrid', 'HH24:MI') $function$
;

CREATE OR REPLACE FUNCTION privado._aj(p_clave text, p_def text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$ select coalesce((select valor #>> '{}' from ajustes where clave = p_clave), p_def) $function$
;

CREATE OR REPLACE FUNCTION privado.riesgo_tareas(p_ahora timestamp with time zone DEFAULT now())
 RETURNS TABLE(persona text, orden integer, tarea_id bigint, apartamento text, tipo text, n_personas integer, en_curso boolean, minutos integer, empieza timestamp with time zone, acaba timestamp with time zone, limite timestamp with time zone, margen_min integer, estado text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
#variable_conflict use_column
declare
  h date := (p_ahora at time zone 'Europe/Madrid')::date;
  v_solo numeric := privado._aj('refuerzo_min_solo', '80')::numeric / 60.0;
  v_margen int := privado._aj('refuerzo_margen_min', '30')::int;
  v_idos text[] := coalesce((select array_agg(v.persona) from privado.refuerzo_eventos v where v.fecha = h and v.tipo = 'me_voy'), '{}');
  p record; t record; cur timestamptz; n int; v_ini timestamptz; v_min int; v_lib timestamptz; v_n int;
begin
  for p in select e.id from equipo e where e.activo and e.rol = 'limpieza' and not (e.id = any(v_idos))
            and exists (select 1 from tareas_limpieza x where x.fecha = h and e.id = any(x.personas) and x.fin is null
                        and x.tipo in ('salida', 'salida-entrada', 'obra') and x.origen is distinct from 'prueba')
  loop
    cur := p_ahora; n := 0;
    for t in select x.id, x.apartamento, x.tipo, x.personas, x.inicio, x.nota, x.hora_salida, x.hora_entrada, a.minutos as min_piso
             from tareas_limpieza x left join apartamentos a on a.id = x.apartamento
             where x.fecha = h and p.id = any(x.personas) and x.fin is null
               and x.tipo in ('salida', 'salida-entrada', 'obra') and x.origen is distinct from 'prueba'
             order by (x.inicio is null), (x.tipo <> 'salida-entrada'),
                      coalesce(privado._hhmm(x.hora_entrada), time '17:00'), x.apartamento
    loop
      n := n + 1;
      -- quien ya se ha ido («Me voy») no cuenta, aunque siga apuntado en un piso que dejó empezado
      select count(*) into v_n from unnest(t.personas) u(c) where not (u.c = any(v_idos));
      v_min := privado._min_tarea(t.tipo, t.apartamento, t.min_piso);
      if v_n <= 1 then v_min := ceil(v_min * v_solo)::int; end if;
      if t.inicio is not null then
        v_ini := cur;
        v_min := greatest(10, v_min - floor(extract(epoch from (p_ahora - t.inicio)) / 60)::int);
      else
        v_lib := case when coalesce(t.nota, '') ~* 'LIBRE' or t.tipo = 'obra' then p_ahora
                      else (h + coalesce(privado._hhmm(t.hora_salida), time '11:00')) at time zone 'Europe/Madrid' end;
        v_ini := greatest(cur, v_lib);
      end if;
      persona := p.id; orden := n; tarea_id := t.id; apartamento := t.apartamento; tipo := t.tipo;
      n_personas := v_n; en_curso := t.inicio is not null; minutos := v_min;
      empieza := v_ini; acaba := v_ini + make_interval(mins => v_min);
      if t.tipo = 'salida-entrada' then
        limite := (h + coalesce(privado._hhmm(t.hora_entrada), time '17:00')) at time zone 'Europe/Madrid';
        margen_min := floor(extract(epoch from (limite - acaba)) / 60)::int;
        estado := case when margen_min < 0 then 'rojo' when margen_min < v_margen then 'amarillo' else 'verde' end;
      else limite := null; margen_min := null; estado := null; end if;
      cur := acaba;
      return next;
    end loop;
  end loop;
end $function$
;

CREATE OR REPLACE FUNCTION privado.riesgo_personas(p_ahora timestamp with time zone DEFAULT now())
 RETURNS TABLE(persona text, nombre text, solo boolean, se_pendientes integer, pisos_se text[], primera_llegada timestamp with time zone, margen_min integer, estado text, pendientes integer, piso_actual text, no_llega text[], peor_piso text, peor_acaba timestamp with time zone, peor_limite timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
  select r.persona, e.nombre,
         coalesce(bool_or(r.n_personas <= 1) filter (where r.tipo = 'salida-entrada'), false),
         (count(*) filter (where r.tipo = 'salida-entrada'))::int,
         coalesce(array_agg(r.apartamento order by r.orden) filter (where r.tipo = 'salida-entrada'), '{}'),
         min(r.limite), min(r.margen_min),
         case when bool_or(r.estado = 'rojo') then 'rojo' when bool_or(r.estado = 'amarillo') then 'amarillo'
              when count(*) filter (where r.tipo = 'salida-entrada') > 0 then 'verde' end,
         count(*)::int, max(r.apartamento) filter (where r.en_curso),
         coalesce(array_agg(r.apartamento order by r.orden) filter (where r.estado = 'rojo'), '{}'),
         (array_agg(r.apartamento order by r.margen_min) filter (where r.tipo = 'salida-entrada'))[1],
         (array_agg(r.acaba order by r.margen_min) filter (where r.tipo = 'salida-entrada'))[1],
         (array_agg(r.limite order by r.margen_min) filter (where r.tipo = 'salida-entrada'))[1]
  from privado.riesgo_tareas(p_ahora) r join equipo e on e.id = r.persona
  group by r.persona, e.nombre
$function$
;

CREATE OR REPLACE FUNCTION privado.refuerzo_candidato(p_persona text, p_ahora timestamp with time zone DEFAULT now())
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
  with d as (select (p_ahora at time zone 'Europe/Madrid')::date h)
  select e.id from equipo e, d
  where e.activo and e.rol = 'limpieza' and e.id <> p_persona
    and not exists (select 1 from privado.refuerzo_eventos v where v.fecha = d.h and v.tipo = 'me_voy' and v.persona = e.id)
    and not exists (select 1 from jornadas j where j.persona = e.id and j.fecha = d.h and j.fin is not null)
    and (exists (select 1 from jornadas j where j.persona = e.id and j.fecha = d.h)
         or exists (select 1 from tareas_limpieza x where x.fecha = d.h and e.id = any(x.personas) and x.origen is distinct from 'prueba'))
    and not exists (select 1 from tareas_limpieza x where x.fecha = d.h and x.tipo = 'salida-entrada' and x.fin is null
                    and e.id = any(x.personas) and not (p_persona = any(x.personas)) and x.origen is distinct from 'prueba')
    and exists (select 1 from tareas_limpieza x where x.fecha = d.h and x.tipo = 'salida-entrada' and x.fin is null
                and p_persona = any(x.personas) and not (e.id = any(x.personas)) and x.origen is distinct from 'prueba')
  order by (e.id <> 'yudi'),
           (select count(*) from tareas_limpieza x where x.fecha = d.h and x.fin is null and e.id = any(x.personas)), e.nombre
  limit 1
$function$
;

CREATE OR REPLACE FUNCTION privado.refuerzo_enviar(p_persona text, p_quien text, p_por text, p_ahora timestamp with time zone DEFAULT now())
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
declare h date := (p_ahora at time zone 'Europe/Madrid')::date;
  v_q text := coalesce(nullif(p_quien, ''), privado.refuerzo_candidato(p_persona, p_ahora));
  np text; nq text; v_pisos text[]; v_hora text; v_actual text; v_lista text;
begin
  select e.nombre into np from equipo e where e.id = p_persona and e.activo and e.rol = 'limpieza';
  if np is null then raise exception 'persona_no_valida' using errcode = 'P0001'; end if;
  if v_q is null then return jsonb_build_object('ok', false, 'motivo', 'nadie_libre'); end if;
  select e.nombre into nq from equipo e where e.id = v_q and e.activo and e.rol = 'limpieza' and e.id <> p_persona;
  if nq is null then raise exception 'refuerzo_no_valido' using errcode = 'P0001'; end if;
  select array_agg(upper(x.apartamento) order by (x.inicio is null), coalesce(privado._hhmm(x.hora_entrada), time '17:00'), x.apartamento),
         to_char(min(coalesce(privado._hhmm(x.hora_entrada), time '17:00')), 'HH24:MI')
    into v_pisos, v_hora
  from tareas_limpieza x
  where x.fecha = h and x.tipo = 'salida-entrada' and x.fin is null and p_persona = any(x.personas)
    and not (v_q = any(x.personas)) and x.origen is distinct from 'prueba';
  if v_pisos is null then return jsonb_build_object('ok', false, 'motivo', 'sin_pisos'); end if;
  select upper(x.apartamento) into v_actual from tareas_limpieza x
  where x.fecha = h and x.fin is null and x.inicio is not null and p_persona = any(x.personas) order by x.inicio desc limit 1;
  update tareas_limpieza x set personas = x.personas || v_q
  where x.fecha = h and x.tipo = 'salida-entrada' and x.fin is null and p_persona = any(x.personas)
    and not (v_q = any(x.personas)) and x.origen is distinct from 'prueba';
  v_lista := array_to_string(v_pisos, ', ');
  insert into mensajes(de, para, texto, urgente) values
    ('sistema', v_q, '🆘 Ve a ayudar a ' || np || '.' || coalesce(' Ahora está en ' || v_actual || '.', '') || ' Salida y entrada: ' || v_lista
       || '. El primer cliente llega a las ' || v_hora || '. Ya los tienes en tu lista. Tus pisos apagados, al final.', true),
    ('sistema', p_persona, '👍 ' || nq || ' va a ayudarte con ' || v_lista || '.', true);
  insert into mensajes(de, para, texto) values
    ('sistema', 'recepcion', '🤝 Refuerzo: ' || nq || ' va a ayudar a ' || np || ' con ' || v_lista || ' (' || p_por || ').');
  insert into privado.refuerzo_eventos(fecha, tipo, persona, otra, detalle)
  values (h, 'refuerzo', p_persona, v_q, jsonb_build_object('pisos', to_jsonb(v_pisos), 'por', p_por));
  return jsonb_build_object('ok', true, 'refuerzo', nq, 'pisos', to_jsonb(v_pisos));
end $function$
;

CREATE OR REPLACE FUNCTION public.me_voy(p_k text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
declare yo equipo; h date := _hoy(); v_hora text := privado._hm(now());
  v_comp text[]; v_nom text; v_pisos text[]; v_se text[]; v_solos text[]; c text;
begin
  yo := _quien(p_k);
  if yo.id <> 'jose_luis' or privado._aj('refuerzo_activo', 'true') <> 'true' then raise exception 'no_permitido' using errcode = 'P0001'; end if;
  if exists (select 1 from privado.refuerzo_eventos v where v.fecha = h and v.tipo = 'me_voy' and v.persona = yo.id) then
    return jsonb_build_object('ok', true, 'ya', true);
  end if;
  select array_agg(distinct u.c) into v_comp
  from tareas_limpieza x cross join lateral unnest(x.personas) u(c)
  where x.fecha = h and x.fin is null and yo.id = any(x.personas) and u.c <> yo.id and x.origen is distinct from 'prueba';
  select string_agg(e.nombre, ' y ' order by e.nombre) into v_nom from equipo e where e.id = any(coalesce(v_comp, '{}'));
  select array_agg(upper(x.apartamento) order by (x.inicio is null), (x.tipo <> 'salida-entrada'), x.apartamento),
         array_agg(upper(x.apartamento) order by x.apartamento) filter (where x.tipo = 'salida-entrada')
    into v_pisos, v_se
  from tareas_limpieza x
  where x.fecha = h and x.fin is null and yo.id = any(x.personas) and cardinality(x.personas) > 1 and x.origen is distinct from 'prueba';
  select array_agg(upper(x.apartamento) order by x.apartamento) into v_solos
  from tareas_limpieza x
  where x.fecha = h and x.fin is null and x.personas = array[yo.id] and x.origen is distinct from 'prueba';
  -- Los pisos SIN EMPEZAR se quedan solo con el compañero. Los ya empezados no se tocan.
  update tareas_limpieza x set personas = array_remove(x.personas, yo.id),
         nota = concat_ws(' ', nullif(x.nota, ''), '👤 ' || yo.nombre || ' se fue a las ' || v_hora || '.')
  where x.fecha = h and x.fin is null and x.inicio is null and yo.id = any(x.personas)
    and cardinality(x.personas) > 1 and x.origen is distinct from 'prueba';
  update jornadas set fin = now() where persona = yo.id and fecha = h and fin is null;
  insert into privado.refuerzo_eventos(fecha, tipo, persona, otra, detalle)
  values (h, 'me_voy', yo.id, v_comp[1], jsonb_build_object('companeros', coalesce(to_jsonb(v_comp), '[]'::jsonb),
          'pisos', coalesce(to_jsonb(v_pisos), '[]'::jsonb), 'sin_nadie', coalesce(to_jsonb(v_solos), '[]'::jsonb)));
  insert into mensajes(de, para, texto, urgente) values ('sistema', 'recepcion',
    '🚨 ' || yo.nombre || ' se ha ido a las ' || v_hora || '. '
    || case when v_pisos is not null then v_nom || ' sigue sin compañero con: ' || array_to_string(v_pisos, ', ') || '. '
            || case when v_se is not null then 'Salida y entrada: ' || array_to_string(v_se, ', ') || '.' else 'Ninguno es de salida y entrada.' end
            else 'No le quedaban pisos con compañero.' end
    || case when v_solos is not null then ' ⚠️ Se quedan SIN NADIE: ' || array_to_string(v_solos, ', ') || '.' else '' end, true);
  if v_pisos is not null then
    foreach c in array coalesce(v_comp, '{}') loop
      insert into mensajes(de, para, texto, urgente) values ('sistema', c,
        yo.nombre || ' se ha ido. Te quedas con: ' || array_to_string(v_pisos, ', ') || '. Si ves que no llegas, pulsa «🆘 Necesito ayuda» en Hoy.', true);
    end loop;
  end if;
  return jsonb_build_object('ok', true, 'companeros', coalesce(to_jsonb(v_comp), '[]'::jsonb), 'pisos', coalesce(to_jsonb(v_pisos), '[]'::jsonb));
end $function$
;

CREATE OR REPLACE FUNCTION privado.hora_inicio_persona(p_persona text, p_fecha date)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
  with t as (
    select x.apartamento,
           case when x.tipo = 'obra' or coalesce(x.nota, '') ~* 'LIBRE' then null
                else coalesce(privado._hhmm(x.hora_salida), time '11:00') end as libre
    from tareas_limpieza x
    where x.fecha = p_fecha and p_persona = any(x.personas) and x.tipo in ('salida', 'salida-entrada', 'obra')
      and x.origen is distinct from 'prueba'
  ), c as (
    select count(*) n, coalesce(bool_or(libre is null), false) ya, min(libre) primero,
           (array_agg(apartamento order by libre nulls first, apartamento))[1] piso,
           privado._aj('limpieza_hora_normal', '10:00')::time normal,
           make_interval(mins => privado._aj('limpieza_antes_min', '30')::int) antes
    from t
  )
  select case when n = 0 or privado._aj('hora_inicio_activo', 'true') <> 'true' then null else jsonb_build_object(
    'fecha', p_fecha,
    'hora', to_char(case when ya then least(normal, coalesce(primero - antes, normal)) else primero - antes end, 'HH24:MI'),
    'piso', piso, 'ya_libre', ya, 'libre', case when ya then null else to_char(primero, 'HH24:MI') end) end
  from c
$function$
;

CREATE OR REPLACE FUNCTION privado.hora_inicio_limpieza(p_fecha date DEFAULT (_hoy() + 1))
 RETURNS TABLE(persona text, nombre text, hora text, piso text, libre text, texto text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
  select e.id, e.nombre, s.j->>'hora', s.j->>'piso', s.j->>'libre',
         'empiezas a las ' || (s.j->>'hora') || case when (s.j->>'ya_libre')::boolean then ': ' || upper(s.j->>'piso') || ' ya está libre.'
              else ': el primer piso (' || upper(s.j->>'piso') || ') queda libre a las ' || (s.j->>'libre') || '.' end
  from equipo e cross join lateral (select privado.hora_inicio_persona(e.id, p_fecha) j) s
  where e.activo and e.rol = 'limpieza' and s.j is not null
  order by 3, 2
$function$
;

CREATE OR REPLACE FUNCTION public.mi_refuerzo(p_k text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
declare yo equipo; h date := _hoy(); r record; v_me_voy boolean := false; v_fui text; v_preg jsonb; v_ref jsonb;
  v_resp text; v_est text; v_dejo boolean;
begin
  yo := _quien(p_k);
  if privado._aj('refuerzo_activo', 'true') = 'true' and yo.rol = 'limpieza' then
    select privado._hm(v.ts) into v_fui from privado.refuerzo_eventos v
    where v.fecha = h and v.tipo = 'me_voy' and v.persona = yo.id order by v.ts desc limit 1;
    v_me_voy := yo.id = 'jose_luis' and v_fui is null
      and not exists (select 1 from jornadas j where j.persona = yo.id and j.fecha = h and j.fin is not null)
      and (exists (select 1 from jornadas j where j.persona = yo.id and j.fecha = h)
           or exists (select 1 from tareas_limpieza x where x.fecha = h and x.fin is null and yo.id = any(x.personas)));
    select jsonb_build_object('quien', e.nombre, 'pisos', v.detalle->'pisos') into v_ref
    from privado.refuerzo_eventos v join equipo e on e.id = v.otra
    where v.fecha = h and v.tipo = 'refuerzo' and v.persona = yo.id order by v.ts desc limit 1;
    select * into r from privado.riesgo_personas(now()) q where q.persona = yo.id;
    if found and r.se_pendientes > 0 and r.solo and v_ref is null then
      v_dejo := exists (select 1 from privado.refuerzo_eventos v where v.fecha = h and v.tipo = 'me_voy' and v.detalle->'companeros' ? yo.id);
      select v.detalle->>'resp', v.detalle->>'estado' into v_resp, v_est from privado.refuerzo_eventos v
      where v.fecha = h and v.tipo = 'respuesta' and v.persona = yo.id order by v.ts desc limit 1;
      if (v_dejo or r.estado in ('amarillo', 'rojo'))
         and (v_resp is null or (v_resp = 'llego' and r.estado = 'rojo' and v_est is distinct from 'rojo')) then
        v_preg := jsonb_build_object('n', r.se_pendientes, 'pisos', to_jsonb(r.pisos_se),
                    'llegada', privado._hm(r.primera_llegada), 'estado', r.estado);
      end if;
    end if;
  end if;
  return jsonb_build_object('me_voy', v_me_voy, 'me_fui', v_fui, 'pregunta', v_preg, 'refuerzo', v_ref,
    'inicio', case when yo.rol = 'limpieza' then privado.hora_inicio_persona(yo.id, h) end,
    'inicio_manana', case when yo.rol = 'limpieza' then privado.hora_inicio_persona(yo.id, h + 1) end);
end $function$
;

CREATE OR REPLACE FUNCTION public.solo_respuesta(p_k text, p_resp text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
declare yo equipo; h date := _hoy(); r record; res jsonb; v_pisos text := ''; v_est text;
begin
  yo := _quien(p_k);
  if yo.rol <> 'limpieza' or privado._aj('refuerzo_activo', 'true') <> 'true' then raise exception 'no_permitido' using errcode = 'P0001'; end if;
  if p_resp not in ('llego', 'ayuda') then raise exception 'respuesta_no_valida' using errcode = 'P0001'; end if;
  select * into r from privado.riesgo_personas(now()) q where q.persona = yo.id;
  if found then v_pisos := upper(array_to_string(r.pisos_se, ', ')); v_est := r.estado; end if;
  insert into privado.refuerzo_eventos(fecha, tipo, persona, detalle)
  values (h, 'respuesta', yo.id, jsonb_build_object('resp', p_resp, 'estado', v_est));
  if p_resp = 'llego' then
    insert into mensajes(de, para, texto) values ('sistema', 'recepcion',
      '✅ ' || yo.nombre || ' dice que llega sin ayuda' || case when v_pisos <> '' then ' (' || v_pisos || ')' else '' end || '.');
    return jsonb_build_object('ok', true);
  end if;
  res := privado.refuerzo_enviar(yo.id, null, 'lo ha pedido ' || yo.nombre);
  if not coalesce((res->>'ok')::boolean, false) then
    insert into mensajes(de, para, texto, urgente) values ('sistema', 'recepcion',
      '🆘 ' || yo.nombre || ' pide ayuda' || case when v_pisos <> '' then ' con ' || v_pisos else '' end
      || ' y ahora no hay nadie libre. Hay que mandar a alguien.', true);
  end if;
  return res;
end $function$
;

CREATE OR REPLACE FUNCTION public.rec_riesgo(p_k text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
declare yo equipo; h date := _hoy();
begin
  yo := _rec(p_k);
  if privado._aj('refuerzo_activo', 'true') <> 'true' then
    return jsonb_build_object('se_fue', '[]'::jsonb, 'personas', '[]'::jsonb, 'refuerzos', '[]'::jsonb);
  end if;
  return jsonb_build_object(
    'se_fue', coalesce((select jsonb_agg(jsonb_build_object('nombre', e.nombre, 'hora', privado._hm(v.ts)) order by v.ts)
                from privado.refuerzo_eventos v join equipo e on e.id = v.persona where v.fecha = h and v.tipo = 'me_voy'), '[]'),
    'personas', coalesce((select jsonb_agg(jsonb_build_object(
          'id', q.persona, 'nombre', q.nombre, 'estado', q.estado, 'pisos', to_jsonb(q.pisos_se), 'no_llega', to_jsonb(q.no_llega),
          'piso_actual', q.piso_actual, 'llegada', privado._hm(q.primera_llegada),
          'peor_piso', q.peor_piso, 'acaba', privado._hm(q.peor_acaba), 'limite', privado._hm(q.peor_limite),
          'propuesta', (select jsonb_build_object('id', c.id, 'nombre', c.nombre) from equipo c where c.id = privado.refuerzo_candidato(q.persona)),
          'respuesta', (select v.detalle->>'resp' from privado.refuerzo_eventos v
                        where v.fecha = h and v.tipo = 'respuesta' and v.persona = q.persona order by v.ts desc limit 1))
          order by case q.estado when 'rojo' then 0 when 'amarillo' then 1 else 2 end, q.nombre)
        from privado.riesgo_personas(now()) q
        where q.se_pendientes > 0 and q.solo
          and (q.estado in ('amarillo', 'rojo')
               or exists (select 1 from privado.refuerzo_eventos v where v.fecha = h and v.tipo = 'me_voy' and v.detalle->'companeros' ? q.persona))
          and not exists (select 1 from privado.refuerzo_eventos v where v.fecha = h and v.tipo = 'refuerzo' and v.persona = q.persona)
          and not exists (select 1 from jornadas j where j.persona = q.persona and j.fecha = h and j.fin is not null)), '[]'),
    'refuerzos', coalesce((select jsonb_agg(jsonb_build_object('quien', a.nombre, 'a', b.nombre, 'hora', privado._hm(v.ts), 'pisos', v.detalle->'pisos') order by v.ts)
                from privado.refuerzo_eventos v join equipo a on a.id = v.otra join equipo b on b.id = v.persona
                where v.fecha = h and v.tipo = 'refuerzo'), '[]'));
end $function$
;

CREATE OR REPLACE FUNCTION public.rec_refuerzo(p_k text, p_persona text, p_quien text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
declare yo equipo;
begin
  yo := _rec(p_k);
  if privado._aj('refuerzo_activo', 'true') <> 'true' then raise exception 'no_permitido' using errcode = 'P0001'; end if;
  return privado.refuerzo_enviar(p_persona, p_quien, 'lo envía ' || yo.nombre);
end $function$
;

CREATE OR REPLACE FUNCTION privado.refuerzo_reloj(p_aplicar boolean DEFAULT true, p_ahora timestamp with time zone DEFAULT now())
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
declare h date := (p_ahora at time zone 'Europe/Madrid')::date; v_hr time := (p_ahora at time zone 'Europe/Madrid')::time;
  r record; v record; c text; nc text; v_cand text; v_txt text; v_plan jsonb := '[]'::jsonb;
begin
  if privado._aj('refuerzo_activo', 'true') <> 'true' or v_hr < time '09:00' or v_hr > time '21:00' then
    return jsonb_build_object('ok', true, 'avisos', 0);
  end if;
  for r in select * from privado.riesgo_personas(p_ahora) q where q.solo and q.estado in ('amarillo', 'rojo') loop
    continue when exists (select 1 from privado.refuerzo_eventos e where e.fecha = h and e.tipo = 'refuerzo' and e.persona = r.persona);
    continue when exists (select 1 from jornadas j where j.persona = r.persona and j.fecha = h and j.fin is not null);
    continue when exists (select 1 from privado.refuerzo_eventos e where e.fecha = h and e.tipo = 'riesgo' and e.persona = r.persona
                          and (e.detalle->>'estado' = r.estado or r.estado = 'amarillo'));
    v_cand := privado.refuerzo_candidato(r.persona, p_ahora); nc := null;
    select e.nombre into nc from equipo e where e.id = v_cand;
    v_txt := case when r.estado = 'rojo' then '🔴 ' || r.nombre || ' no llega sin ayuda (' || upper(array_to_string(r.no_llega, ', ')) || ')'
                  else '🟡 ' || r.nombre || ' va muy justo (' || upper(r.peor_piso) || ')' end
             || ': ' || upper(r.peor_piso) || ' acabaría a las ' || privado._hm(r.peor_acaba) || ' y el cliente entra a las ' || privado._hm(r.peor_limite) || '. '
             || case when nc is not null then 'Propuesta: mandar a ' || nc || '. Pulsa «Enviar refuerzo» en Hoy.' else 'Ahora no hay nadie libre para ayudar.' end;
    v_plan := v_plan || jsonb_build_object('riesgo', r.persona, 'estado', r.estado, 'propuesta', v_cand, 'mensaje', v_txt);
    if p_aplicar then
      insert into mensajes(de, para, texto, urgente) values ('sistema', 'recepcion', v_txt, true);
      insert into privado.refuerzo_eventos(fecha, tipo, persona, otra, detalle)
      values (h, 'riesgo', r.persona, v_cand, jsonb_build_object('estado', r.estado, 'peor_piso', r.peor_piso));
    end if;
  end loop;
  for v in select e.* from privado.refuerzo_eventos e where e.fecha = h and e.tipo = 'me_voy'
           and jsonb_typeof(e.detalle->'pisos') = 'array' and jsonb_array_length(e.detalle->'pisos') > 0 loop
    for c in select jsonb_array_elements_text(case when jsonb_typeof(v.detalle->'companeros') = 'array' then v.detalle->'companeros' else '[]'::jsonb end) loop
      continue when exists (select 1 from tareas_limpieza x where x.fecha = h and x.fin is null and c = any(x.personas)
                            and x.tipo in ('salida', 'salida-entrada', 'obra') and x.origen is distinct from 'prueba');
      continue when exists (select 1 from privado.refuerzo_eventos e where e.fecha = h and e.tipo = 'terminado' and e.persona = c);
      select e.nombre into nc from equipo e where e.id = c;
      v_txt := nc || ' ya ha terminado, todo listo 👍';
      v_plan := v_plan || jsonb_build_object('terminado', c, 'mensaje', v_txt);
      if p_aplicar then
        if c <> 'yudi' and exists (select 1 from jornadas j where j.persona = 'yudi' and j.fecha = h and j.fin is null)
           and exists (select 1 from tareas_limpieza x where x.fecha = h and x.fin is null and 'yudi' = any(x.personas))
           and not exists (select 1 from privado.refuerzo_eventos e where e.fecha = h and e.tipo = 'refuerzo' and e.persona = c and e.otra = 'yudi') then
          insert into mensajes(de, para, texto) values ('sistema', 'yudi', v_txt);
        end if;
        insert into mensajes(de, para, texto) values ('sistema', 'recepcion', '✅ ' || nc || ' ha terminado todos sus pisos.');
        insert into privado.refuerzo_eventos(fecha, tipo, persona, detalle) values (h, 'terminado', c, '{}'::jsonb);
      end if;
    end loop;
  end loop;
  return jsonb_build_object('ok', true, 'aplicado', p_aplicar, 'avisos', jsonb_array_length(v_plan), 'plan', v_plan);
end $function$
;

create or replace view privado.riesgo_tiempo_hoy as select * from privado.riesgo_personas(now());
revoke all on privado.riesgo_tiempo_hoy from public, anon, authenticated;

revoke all on function public.me_voy(text), public.mi_refuerzo(text), public.solo_respuesta(text, text), public.rec_riesgo(text), public.rec_refuerzo(text, text, text) from public;
grant execute on function public.me_voy(text), public.mi_refuerzo(text), public.solo_respuesta(text, text), public.rec_riesgo(text), public.rec_refuerzo(text, text, text) to anon, authenticated, service_role;
revoke all on function privado.refuerzo_enviar(text, text, text, timestamptz), privado.refuerzo_reloj(boolean, timestamptz), privado.refuerzo_candidato(text, timestamptz),
  privado.riesgo_tareas(timestamptz), privado.riesgo_personas(timestamptz), privado.hora_inicio_persona(text, date), privado.hora_inicio_limpieza(date) from public, anon, authenticated;

select cron.schedule('refuerzo-reloj', '*/5 * * * *', 'select privado.refuerzo_reloj(true);');
