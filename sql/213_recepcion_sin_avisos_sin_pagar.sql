-- sql/213 · Chio 25/12: fuera los avisos «Reserva #… sin pagar» de Recepción.
-- Casi todas las reservas están pagadas (Booking, propietarios que se descuentan del rendimiento…).
-- En su lugar: el DÍA ANTES de la llegada, solo si de verdad falta el cobro, una tarea «💶 comprobar el pago»
-- con «✔ Hecho» cuando se haya llamado al cliente y gestionado el pago. Si la reserva pasa a pagada/anulada, la tarea se cierra sola.
CREATE OR REPLACE FUNCTION public.rec_agenda(p_k text, p_dias integer DEFAULT 14)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
declare yo equipo; hoy date := (now() at time zone 'Europe/Madrid')::date; dias integer := greatest(1, least(coalesce(p_dias, 14), 60));
begin
  yo := _rec(p_k);
  perform privado.interhome_llamar_sync();
  insert into privado.rec_agenda(creado_por, fecha, tipo, apartamento, titulo, detalle, origen)
  select 'Programa', t.fecha - 1, 'llamar', t.apartamento,
         'Apartamento ' || t.apartamento || ' · llamar al cliente (llega el ' || to_char(t.fecha, 'DD/MM') || ')',
         'Pídele que nos escriba por WhatsApp diciendo su nombre y a qué piso va. Así le mandamos la información de llegada.',
         'llegada:' || t.apartamento || ':' || t.fecha
    from tareas_limpieza t
   where t.apartamento in ('Emilio','Belén','Pablo','Pedro') and t.tipo = 'activar'
     and t.fecha between hoy and hoy + 21 and coalesce(t.nota, '') !~* 'propietari'
  on conflict do nothing;
  /* sql/213: cobro pendiente → tarea el día antes de llegar (no Booking/Airbnb/propietarios/equipos). */
  insert into privado.rec_agenda(creado_por, fecha, tipo, apartamento, titulo, detalle, cliente, telefono, origen)
  select 'Programa', r.llegada - 1, 'tarea', r.apartamento,
         '💶 Apartamento ' || r.apartamento || ' · comprobar el pago (llega el ' || to_char(r.llegada, 'DD/MM') || ')',
         'Total ' || r.precio_total || ' €. Llamad al cliente y gestionad el pago. Cuando esté hecho, pulsad «✔ Hecho».',
         trim(r.nombre || ' ' || coalesce(r.apellidos, '')), r.telefono, 'pago:' || r.id
    from privado.rec_reservas r
   where r.estado in ('pendiente', 'creando', 'creada', 'pago avisado')
     and r.llegada - 1 between hoy and hoy + 21
     and coalesce(r.canal, '') not in ('Booking', 'Airbnb', 'Propietario')
     and coalesce(r.nombre, '') !~* '(^prueba|propietari)' and coalesce(r.notas, '') !~* 'propietari'
     and coalesce(r.precio_total, 0) > 0
     and not privado._es_equipo(coalesce(r.notas, '') || ' ' || coalesce(r.nombre, '') || ' ' || coalesce(r.apellidos, ''))
  on conflict do nothing;
  update privado.rec_agenda a set estado = 'hecho', hecho = now(), hecho_por = 'Programa', resultado = 'Pagada o anulada'
    from privado.rec_reservas r
   where a.origen = 'pago:' || r.id and a.estado = 'pendiente' and r.estado in ('pagada', 'anulada', 'cancelada', 'cancelar');
  return jsonb_build_object(
    'hoy', hoy,
    'pendientes', coalesce((select jsonb_agg((to_jsonb(a) - 'origen') || case when a.tipo = 'llamar' and coalesce(to_jsonb(a)->>'telefono', '') = ''
        then jsonb_build_object('telefono', (select s.telefono from estancias s where s.apartamento = a.apartamento
               and s.llegada between a.fecha and a.fecha + 1 and coalesce(s.telefono, '') <> '' order by s.llegada limit 1))
        else '{}'::jsonb end order by a.fecha, a.hora nulls last, a.id)
        from privado.rec_agenda a where a.estado = 'pendiente' and a.fecha <= hoy + dias), '[]'::jsonb),
    'hechos', coalesce((select jsonb_agg(to_jsonb(a) - 'origen' order by a.hecho desc)
        from (select * from privado.rec_agenda where estado = 'hecho' and hecho > now() - interval '3 days' order by hecho desc limit 30) a), '[]'::jsonb),
    'dias', coalesce((select jsonb_agg(jsonb_build_object('fecha', d.fecha, 'entran', d.entran, 'salen', d.salen) order by d.fecha) from (
        select g::date as fecha,
          (select coalesce(jsonb_agg(z.apartamento order by z.apartamento), '[]'::jsonb) from (
              select s.apartamento from estancias s where s.llegada = g::date
              union select t.apartamento from tareas_limpieza t where t.fecha = g::date and t.tipo = 'activar' and t.apartamento in ('Emilio','Belén','Pablo','Pedro')) z) as entran,
          (select coalesce(jsonb_agg(z.apartamento order by z.apartamento), '[]'::jsonb) from (
              select s.apartamento from estancias s where s.salida = g::date
              union select t.apartamento from tareas_limpieza t where t.fecha = g::date and t.tipo = 'salida' and t.apartamento in ('Emilio','Belén','Pablo','Pedro')) z) as salen
        from generate_series(hoy, hoy + 7, interval '1 day') g) d), '[]'::jsonb),
    /* sql/213: ya no se enseñan reservas «sin pagar» en Recepción. */
    'sin_pagar', '[]'::jsonb);
end $function$;

-- sql/213: la alarma de 72 h sigue para Claude (notas y cancelación), pero ya NO manda mensajes de pago a Recepción.
do $$
declare d text; n int;
begin
  d := pg_get_functiondef('public.rec_reserva_avisos_pago'::regproc);
  n := (select count(*) from regexp_matches(d, 'insert into mensajes\(de, para, apartamento, texto, urgente\) values \(''sistema'', ''recepcion''', 'g'));
  d := regexp_replace(d, 'insert into mensajes\(de, para, apartamento, texto, urgente\) values \(''sistema'', ''recepcion''.*?, true\);', '/* sql/213: sin mensaje a Recepción */', 'g');
  if d ~ '''recepcion''' or n <> 4 then raise exception 'sql/213: no se pudo quitar bien (n=%)', n; end if;
  execute d;
end $$;
