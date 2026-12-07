-- 47 · 07/12/2026 (revisión automática de Code, 18:00)
-- Pedido de Claude recepción (07/12 12:32 y 17:45): el botón 💬 de Recepción decía la hora de la limpieza una hora
-- antes (la leía en UTC) y «no me consta quién limpia», aunque la tarea tenía personas.
-- Causa: public._estado_piso (lo que lee rec_panel y, de ahí, el asistente) no daba quién limpia y solo daba la hora
-- como marca de tiempo UTC.
-- Cambio: SOLO se AÑADEN datos al bloque «limpieza»: quien_limpia (nombres), empezo_a_las y termino_a_las (hora de
-- Madrid, HH:MM) y hora_entrada (la hora de llegada apuntada en la tarea). Lo que ya había no cambia, así que la app
-- de Recepción sigue igual. No hay tablas ni columnas nuevas.
-- CÓMO DESHACERLO: volver a ejecutar la función sin las 4 líneas marcadas con «-- 47».

create or replace function public._estado_piso(p_apto text, p_f date)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  with e as (
    select
      exists(select 1 from estancias s where s.apartamento = p_apto and s.llegada <= p_f and s.salida > p_f) ocupado_noche,
      exists(select 1 from estancias s where s.apartamento = p_apto and s.llegada = p_f) llega,
      exists(select 1 from estancias s where s.apartamento = p_apto and s.salida = p_f) sale,
      (select s.hora_entrada from estancias s where s.apartamento = p_apto and s.llegada = p_f limit 1) hora_llegada,
      (select b.motivo from bloqueos b where b.apartamento = p_apto and b.desde <= p_f and b.hasta >= p_f limit 1) bloqueo,
      (select t.tipo from tareas_limpieza t where t.apartamento = p_apto and t.fecha = p_f order by t.id limit 1) t_tipo,
      (select t.inicio from tareas_limpieza t where t.apartamento = p_apto and t.fecha = p_f order by t.id limit 1) t_inicio,
      (select t.fin from tareas_limpieza t where t.apartamento = p_apto and t.fecha = p_f order by t.id limit 1) t_fin,
      (select t.hora_salida from tareas_limpieza t where t.apartamento = p_apto and t.fecha = p_f order by t.id limit 1) t_hs,
      (select t.nota from tareas_limpieza t where t.apartamento = p_apto and t.fecha = p_f order by t.id limit 1) t_nota,
      (select t.hora_entrada from tareas_limpieza t where t.apartamento = p_apto and t.fecha = p_f order by t.id limit 1) t_he, -- 47
      (select (select string_agg(coalesce(q.nombre, u.id), ' y ' order by u.n)
                 from unnest(t.personas) with ordinality u(id, n) left join equipo q on q.id = u.id)
         from tareas_limpieza t where t.apartamento = p_apto and t.fecha = p_f order by t.id limit 1) t_quien, -- 47
      (select count(*) from partes p where p.apartamento = p_apto and p.estado not in ('hecho','cerrado','terminado','anulado')) partes
  )
  select jsonb_build_object(
    'apartamento', p_apto,
    'ocupado', ocupado_noche, 'llega', llega, 'sale', sale, 'hora_llegada', hora_llegada,
    'bloqueo', bloqueo, 'partes_abiertos', partes,
    'limpieza', case when t_tipo is null then null else jsonb_build_object(
        'tipo', t_tipo, 'inicio', t_inicio, 'fin', t_fin, 'hora_salida', t_hs, 'nota', t_nota,
        'hora_entrada', t_he, 'quien_limpia', t_quien, -- 47
        'empezo_a_las', to_char(t_inicio at time zone 'Europe/Madrid', 'HH24:MI'), -- 47 (hora de Madrid)
        'termino_a_las', to_char(t_fin at time zone 'Europe/Madrid', 'HH24:MI')) end, -- 47 (hora de Madrid)
    'estado', case
      when bloqueo is not null and not ocupado_noche then 'bloqueado'
      when t_tipo is not null and t_fin is not null then 'limpio'
      when t_tipo is not null and t_inicio is not null then 'limpiando'
      when sale and t_tipo is not null then 'por_limpiar'
      when ocupado_noche and not llega then 'ocupado'
      when llega then 'listo_para_entrar'
      else 'libre' end
  ) from e
$function$;
