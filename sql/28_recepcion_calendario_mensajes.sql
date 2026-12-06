-- 28 · App de Recepción: calendario de la agenda, pestaña «Mensajes» y título del aviso de llamada
-- APLICADO el 06/12/2026 (migración recepcion_calendario_mensajes_20261206).
-- Pedido de Chio (06/12/2026, noche). Solo FUNCIONES: no se crea ni se cambia ninguna tabla ni columna.
--
--   · rec_calendario(p_k, desde, hasta): entradas, salidas y apuntes de la agenda día a día (para pintar el mes).
--   · rec_mensajes(p_k, días): compañeros + todos los mensajes de los últimos días (antes la app solo recibía 40).
--     NO toca mensajes.leido: lo «visto» por recepción se guarda en el propio móvil.
--   · rec_agenda: el aviso de llamada de los pisos externos pasa a titularse
--     «Apartamento Belén · llamar al cliente (llega el 25/12)», para no confundir el piso con el nombre de la persona.

create or replace function public.rec_calendario(p_k text, p_desde date default null, p_hasta date default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'privado'
as $function$
declare yo equipo; hoy date := (now() at time zone 'Europe/Madrid')::date; d1 date; d2 date;
begin
  yo := _rec(p_k);
  d1 := greatest(coalesce(p_desde, hoy), hoy - 62);
  d2 := least(coalesce(p_hasta, d1 + 41), d1 + 45);
  if d2 < d1 then d2 := d1; end if;
  return jsonb_build_object(
    'hoy', hoy, 'desde', d1, 'hasta', d2,
    'dias', coalesce((select jsonb_agg(jsonb_build_object('fecha', d.fecha, 'entran', d.entran, 'salen', d.salen) order by d.fecha) from (
        select g::date as fecha,
          (select coalesce(jsonb_agg(z.apartamento order by z.apartamento), '[]'::jsonb) from (
              select s.apartamento from estancias s where s.llegada = g::date
              union select t.apartamento from tareas_limpieza t where t.fecha = g::date and t.tipo = 'activar' and t.apartamento in ('Emilio','Belén','Pablo','Pedro')) z) as entran,
          (select coalesce(jsonb_agg(z.apartamento order by z.apartamento), '[]'::jsonb) from (
              select s.apartamento from estancias s where s.salida = g::date
              union select t.apartamento from tareas_limpieza t where t.fecha = g::date and t.tipo = 'salida' and t.apartamento in ('Emilio','Belén','Pablo','Pedro')) z) as salen
        from generate_series(d1, d2, interval '1 day') g) d), '[]'::jsonb),
    'apuntes', coalesce((select jsonb_agg(to_jsonb(a) - 'origen' order by a.fecha, a.hora nulls last, a.id)
        from privado.rec_agenda a where a.fecha between d1 and d2 and a.estado in ('pendiente', 'hecho')), '[]'::jsonb));
end $function$;

create or replace function public.rec_mensajes(p_k text, p_dias integer default 3)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'privado'
as $function$
declare yo equipo; d integer := greatest(1, least(coalesce(p_dias, 3), 14)); tel jsonb := '{}'::jsonb;
begin
  yo := _rec(p_k);
  begin
    select contenido::jsonb into tel from privado.reglas_proyecto where clave = 'EQUIPO-TELEFONOS';
  exception when others then tel := '{}'::jsonb;
  end;
  if tel is null or jsonb_typeof(tel) <> 'object' then tel := '{}'::jsonb; end if;
  return jsonb_build_object(
    'yo', jsonb_build_object('id', yo.id, 'nombre', yo.nombre),
    'ahora', now(), 'dias', d,
    'equipo', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'nombre', e.nombre, 'rol', e.rol, 'lider', e.lider, 'telefono', tel ->> e.id) order by e.rol, e.nombre)
        from equipo e where e.activo and e.id <> yo.id), '[]'::jsonb),
    'mensajes', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'ts', m.ts, 'de', m.de, 'para', m.para, 'apartamento', m.apartamento,
          'texto', m.texto, 'leido', m.leido, 'urgente', m.urgente) order by m.ts, m.id)
        from (select * from mensajes where ts > now() - make_interval(days => d) order by ts desc limit 500) m), '[]'::jsonb));
end $function$;

revoke all on function public.rec_calendario(text, date, date), public.rec_mensajes(text, integer) from public;
grant execute on function public.rec_calendario(text, date, date), public.rec_mensajes(text, integer) to anon, authenticated, service_role;

-- Título del aviso de llamada: primero el apartamento, después «llamar al cliente».
do $cambio$
declare def text; viejo text := $v$'Llamar al cliente de ' || t.apartamento || ' (llega el ' || to_char(t.fecha, 'DD/MM') || ')'$v$;
        nuevo text := $n$'Apartamento ' || t.apartamento || ' · llamar al cliente (llega el ' || to_char(t.fecha, 'DD/MM') || ')'$n$;
begin
  select pg_get_functiondef(p.oid) into def from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'rec_agenda';
  if position(viejo in def) > 0 then execute replace(def, viejo, nuevo);
  elsif position(nuevo in def) = 0 then raise exception 'rec_agenda no tiene el texto esperado';
  end if;
end $cambio$;

-- Los avisos ya creados y todavía pendientes toman el título nuevo.
update privado.rec_agenda
   set titulo = 'Apartamento ' || apartamento || ' · llamar al cliente (llega el ' || to_char(split_part(origen, ':', 3)::date, 'DD/MM') || ')'
 where origen like 'llegada:%' and estado = 'pendiente' and titulo like 'Llamar al cliente de %';

notify pgrst, 'reload schema';
