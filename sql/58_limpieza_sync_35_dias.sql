-- 58 · 07/12/2026 22:10 (Madrid) · Revisión automática de Code
-- Pedido de Claude recepción (07/12 20:47 y 20:51): entró una reserva de Terralta 25→27/12 y la
-- limpieza no cambió sola («activar» del 27/12 debía pasar a «salida-entrada» y faltaba «activar» el 25/12).
-- CAUSA: el reloj de cada 5 min (icnea-a-limpieza) solo miraba los próximos 14 días; esa reserva caía
-- a 18 días. No era un fallo de la función: lo de más de 14 días solo se recalculaba en la pasada larga
-- de la mañana. (El caso de HAMSA sí cambió solo a las 17:05: estaba dentro de los 14 días.)
-- CAMBIO: el reloj pasa a mirar 35 días (lo mismo que ya cubría la pasada larga: hay tareas hasta el 11/01).
-- La función privado.icnea_a_limpieza NO cambia. Ensayo antes de aplicar: 24 ms, 2 cambios previstos
-- (Dúplex de Valsaín 01/01 salida → salida-entrada y salida nueva el 04/01), los mismos que haría la pasada larga.

select cron.alter_job(
  (select jobid from cron.job where jobname = 'icnea-a-limpieza'),
  command := 'select privado.icnea_a_limpieza(true, 35); select privado.icnea_obs_a_limpieza(true); select privado.vigia_limpieza(true);'
);

-- Dato suelto: la tarea «activar» de Terralta del 25/12 (creada a mano, sin empezar) tenía la energía vacía.
update tareas_limpieza set energia = 'on'
 where id = 648 and tipo = 'activar' and energia is null and inicio is null and activado is null;

-- VOLVER ATRÁS (deja el reloj como estaba, 14 días):
-- select cron.alter_job(
--   (select jobid from cron.job where jobname = 'icnea-a-limpieza'),
--   command := 'select privado.icnea_a_limpieza(true); select privado.icnea_obs_a_limpieza(true); select privado.vigia_limpieza(true);'
-- );
