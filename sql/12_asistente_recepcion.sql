-- 12 · Asistente de recepción (botón de mensajes): dos permisos de LECTURA (06/12/2026)
-- ✅ APLICADA el 06/12/2026 con el OK de Chio (migración asistente_recepcion_lectura_20261206). Solo añade una función de lectura y un permiso de lectura.
-- No cambia ni borra tablas, columnas ni datos.

-- 1) Hora de la última lectura BUENA de ICNEA.
--    Hasta ahora el asistente miraba cuándo cambió la última reserva (podían ser horas) y decía
--    «datos de hace 2-3 h» aunque ICNEA se hubiera leído hacía un minuto. Esto le da la hora de verdad.
--    Solo devuelve una hora; solo la puede llamar el asistente (service_role).
create or replace function public.rec_ultima_sync() returns timestamptz
language sql stable security definer set search_path = public, privado as $$
  select max(fin) from privado.icnea_sync_runs where ok
$$;
revoke all on function public.rec_ultima_sync() from public, anon, authenticated;
grant execute on function public.rec_ultima_sync() to service_role;

-- 2) Que el asistente pueda LEER los resúmenes de lo hablado con cada cliente (rec_conversaciones).
--    Chio lo pidió el 27/11 (regla R-27.11-HISTORIAL-CLIENTES), pero al asistente le faltaba el permiso
--    y respondía con un error («permission denied for table rec_conversaciones»).
--    Solo lectura y solo para el asistente; la app sigue sin poder leer esa tabla directamente.
grant select on public.rec_conversaciones to service_role;
