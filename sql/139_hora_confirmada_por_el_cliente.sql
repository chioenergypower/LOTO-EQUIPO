-- 139 · Marca «hora confirmada por el cliente» en las tareas de limpieza
-- (pedido de Claude recepción PARA-CODE-HORAS-SALIDA-ENTRADA-CLIENTES, punto 3; Chio 06/12 20:11).
-- Solo base: ninguna pantalla cambia. La usa Claude recepción para saber a quién NO volver a preguntar.
--
--   update tareas_limpieza set hora_salida = '10:30', hora_salida_confirmada = true where id = <tarea>;
--   update tareas_limpieza set hora_entrada = '17:00', hora_entrada_confirmada = true where id = <tarea>;
--   -- a quién falta preguntar la hora de salida de mañana:
--   select id, apartamento, hora_salida from tareas_limpieza
--    where fecha = current_date + 1 and tipo in ('salida', 'salida-entrada') and not hora_salida_confirmada;
--
-- Las dos nacen en «false». La sincronización con ICNEA no las toca (no las nombra) y tampoco pisa
-- hora_salida / hora_entrada (comprobado el 12/12). Marcar la confirmación no cambia personas_manual.
-- Punto 4 del pedido (días en que el personal no llega): ya lo da privado.prevision_personal(dias),
-- columna «estado» (bien / sin margen / no llega), y el aviso diario de las 08:30.
--
-- Probado el 13/12 00:15 dentro de un bloque que se deshace solo: prevision_personal, riesgo_tareas,
-- horas_por_confirmar y resumen_para_claude siguen funcionando con las columnas nuevas.
--
-- DESHACER:
--   alter table public.tareas_limpieza drop column hora_salida_confirmada, drop column hora_entrada_confirmada;

alter table public.tareas_limpieza
  add column if not exists hora_salida_confirmada boolean not null default false,
  add column if not exists hora_entrada_confirmada boolean not null default false;

comment on column public.tareas_limpieza.hora_salida_confirmada is 'true = el cliente ha confirmado su hora de salida (la apunta Claude recepción); no volver a preguntar';
comment on column public.tareas_limpieza.hora_entrada_confirmada is 'true = el cliente ha confirmado su hora de llegada (la apunta Claude recepción); no volver a preguntar';
