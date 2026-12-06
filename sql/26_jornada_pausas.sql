-- 26 · Parada («⏸ Parar» / «▶ Seguir trabajando») y «▶ Volver a trabajar» después de terminar la jornada.
-- APLICADO el 06/12/2026 (migración jornada_pausas_20261206) con el interruptor APAGADO: ajustes.pausa_activa = false.
-- Con 'false' la app de limpieza se ve y cuenta igual que antes. Se enciende con: update ajustes set valor = 'true' where clave = 'pausa_activa';
--
-- Qué hace:
--   · privado.jornada_pausas: cada rato parado de una jornada (tipo 'pausa') y el hueco entre terminar y volver a trabajar (tipo 'vuelta').
--   · privado._pausa_min: minutos parados de una persona un día (una pausa abierta cuenta hasta el final de la jornada).
--   · privado._minutos_hechos: igual que antes, pero a la jornada se le resta el tiempo parado. Sin pausas, da lo mismo que antes.
--   · jornada_pausa(p_k, 'parar' | 'seguir' | 'volver', motivo): solo limpieza. 'volver' reabre la jornada ya terminada,
--     no cuenta el hueco y avisa a recepción con el motivo (activar un piso, llevar algo, llave, lavadora…).
--   · mi_refuerzo(p_k) devuelve además: fecha, pausa_activa, pausa (abierta), pausa_min y mes (horas con el tiempo parado ya restado).
-- No se guarda ningún dato de huéspedes.

create table if not exists privado.jornada_pausas (
  id bigint generated always as identity primary key,
  persona text not null references public.equipo(id),
  fecha date not null,
  inicio timestamptz not null default now(),
  fin timestamptz,
  tipo text not null default 'pausa' check (tipo in ('pausa','vuelta')),
  motivo text
);
create index if not exists jornada_pausas_dia on privado.jornada_pausas (persona, fecha);
alter table privado.jornada_pausas enable row level security;
revoke all on privado.jornada_pausas from public, anon, authenticated;

insert into public.ajustes(clave, valor) values ('pausa_activa', 'false'::jsonb) on conflict (clave) do nothing;

CREATE OR REPLACE FUNCTION privado._pausa_min(p_persona text, p_fecha date, p_hasta timestamp with time zone)
 RETURNS numeric
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
  select coalesce(sum(greatest(0, extract(epoch from (least(coalesce(p.fin, p_hasta), p_hasta) - p.inicio)) / 60)), 0)
  from privado.jornada_pausas p where p.persona = p_persona and p.fecha = p_fecha
$function$
;

CREATE OR REPLACE FUNCTION privado._minutos_hechos(p_persona text, p_desde date, p_hasta_excl date)
 RETURNS integer
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'privado'
AS $function$
  with dias as (select g::date d from generate_series(p_desde, p_hasta_excl - 1, interval '1 day') g),
  j as (select fecha, sum(extract(epoch from (fin - inicio)) / 60 - privado._pausa_min(persona, fecha, fin)) m from jornadas
        where persona = p_persona and fin is not null and fecha >= p_desde and fecha < p_hasta_excl group by fecha),
  t as (select t.fecha, sum(privado._min_tarea(t.tipo, t.apartamento, a.minutos)) m
        from tareas_limpieza t left join apartamentos a on a.id = t.apartamento
        where p_persona = any(t.personas) and t.fecha >= p_desde and t.fecha < p_hasta_excl
          and t.origen is distinct from 'prueba' and t.tipo in ('activar', 'salida', 'salida-entrada')
        group by t.fecha)
  select coalesce(sum(coalesce(j.m, t.m, 0)), 0)::int from dias left join j on j.fecha = dias.d left join t on t.fecha = dias.d
$function$
;

CREATE OR REPLACE FUNCTION public.jornada_pausa(p_k text, p_accion text, p_motivo text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
declare yo equipo; h date := _hoy(); j jornadas; v_motivo text := nullif(left(trim(coalesce(p_motivo, '')), 120), '');
begin
  yo := _quien(p_k);
  if yo.rol <> 'limpieza' or privado._aj('pausa_activa', 'false') <> 'true' then raise exception 'no_permitido' using errcode = 'P0001'; end if;
  select * into j from jornadas where persona = yo.id and fecha = h;
  if not found then raise exception 'sin_jornada' using errcode = 'P0001'; end if;
  if p_accion = 'parar' then
    if j.fin is not null then raise exception 'sin_jornada' using errcode = 'P0001'; end if;
    if not exists (select 1 from privado.jornada_pausas p where p.persona = yo.id and p.fecha = h and p.fin is null) then
      insert into privado.jornada_pausas(persona, fecha, tipo, motivo) values (yo.id, h, 'pausa', v_motivo);
    end if;
  elsif p_accion = 'seguir' then
    update privado.jornada_pausas p set fin = least(now(), coalesce(j.fin, now())) where p.persona = yo.id and p.fecha = h and p.fin is null;
  elsif p_accion = 'volver' then
    if j.fin is null then return jsonb_build_object('ok', true, 'ya', true); end if;
    update privado.jornada_pausas p set fin = j.fin where p.persona = yo.id and p.fecha = h and p.fin is null;
    insert into privado.jornada_pausas(persona, fecha, inicio, fin, tipo, motivo) values (yo.id, h, j.fin, now(), 'vuelta', v_motivo);
    update jornadas set fin = null where persona = yo.id and fecha = h;
    insert into mensajes(de, para, texto) values ('sistema', 'recepcion',
      '▶ ' || yo.nombre || ' vuelve a trabajar a las ' || privado._hm(now()) || coalesce(': ' || v_motivo, '') || '.');
  else raise exception 'accion_no_valida' using errcode = 'P0001'; end if;
  return jsonb_build_object('ok', true);
end $function$
;

CREATE OR REPLACE FUNCTION public.mi_refuerzo(p_k text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
declare yo equipo; h date := _hoy(); r record; v_me_voy boolean := false; v_fui text; v_preg jsonb; v_ref jsonb;
  v_resp text; v_est text; v_dejo boolean; v_pausa jsonb; v_pmin numeric := 0; v_mes jsonb;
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
  -- Paradas de hoy y horas del mes con las paradas descontadas
  select jsonb_build_object('desde', p.inicio) into v_pausa from privado.jornada_pausas p
  where p.persona = yo.id and p.fecha = h and p.fin is null order by p.inicio desc limit 1;
  select coalesce(sum(greatest(0, extract(epoch from (p.fin - p.inicio)) / 60)), 0) into v_pmin
  from privado.jornada_pausas p where p.persona = yo.id and p.fecha = h and p.fin is not null;
  select coalesce(jsonb_agg(jsonb_build_object('fecha', j.fecha, 'minutos',
           round(extract(epoch from (coalesce(j.fin, now()) - j.inicio)) / 60 - privado._pausa_min(j.persona, j.fecha, coalesce(j.fin, now()))))
           order by j.fecha desc), '[]') into v_mes
  from jornadas j where j.persona = yo.id and date_trunc('month', j.fecha) = date_trunc('month', h);
  return jsonb_build_object('me_voy', v_me_voy, 'me_fui', v_fui, 'pregunta', v_preg, 'refuerzo', v_ref,
    'inicio', case when yo.rol = 'limpieza' then privado.hora_inicio_persona(yo.id, h) end,
    'inicio_manana', case when yo.rol = 'limpieza' then privado.hora_inicio_persona(yo.id, h + 1) end,
    'fecha', h, 'pausa_activa', (privado._aj('pausa_activa', 'false') = 'true' and yo.rol = 'limpieza'),
    'pausa', v_pausa, 'pausa_min', round(v_pmin), 'mes', v_mes);
end $function$
;

revoke all on function public.jornada_pausa(text, text, text) from public;
grant execute on function public.jornada_pausa(text, text, text) to anon, authenticated, service_role;
revoke all on function privado._pausa_min(text, date, timestamptz) from public, anon, authenticated;
