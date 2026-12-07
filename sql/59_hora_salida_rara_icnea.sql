-- 59 · Hora de salida rara de ICNEA (R-07.12-INTERHOME-SALIDA-11) · aplicado el 08/12/2026 ~00:25 (revisión automática de Code)
-- Pedido de Claude recepción (07/12 19:20): Bellevue 08/12 venía de ICNEA con hora de salida 17:00 y se copiaba a la limpieza.
-- Regla de Chio: las salidas son a las 11:00 (Interhome siempre). Una hora de salida de ICNEA posterior a las 12:00 es un dato raro:
-- ya NO se copia a la tarea de limpieza (se queda vacía y vale la de siempre, o la que apunte Claude recepción).
-- Solo cambia UNA línea de privado.icnea_esperado (la que calcula «hs»). No cambia tablas ni datos.
-- Prueba antes de aplicar: copia de la función con otro nombre, comparada a 35 días con la real: única diferencia,
-- Bellevue 08/12 (17:00 → vacío). Ensayo de privado.icnea_a_limpieza(false, 35) después: 0 cambios. La copia de prueba se borró.

CREATE OR REPLACE FUNCTION privado.icnea_esperado(p_desde date, p_hasta date)
 RETURNS TABLE(fecha date, apartamento text, tipo text, energia text, hora_salida text, adultos integer, ninos integer, bebes integer, propietario boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'privado'
AS $function$
  with r as (
    select * from privado.icnea_reservas
    where desaparecida is null and estado in ('confirmed','pre_paid','reminded','arrived','departed','closed') and apartamento is not null
      and salida >= p_desde - 1 and entrada <= p_hasta
  ), d as (
    select g::date as fecha, r.apartamento,
      bool_or(r.salida = g::date) as sale, bool_or(r.entrada = g::date) as entra,
      -- 59: una hora de salida de ICNEA posterior a las 12:00 es un dato raro (R-07.12-INTERHOME-SALIDA-11): no se copia a la tarea
      max(r.hora_salida) filter (where r.salida = g::date and lpad(r.hora_salida, 5, '0') <= '12:00') as hs,
      max(r.adultos) filter (where r.entrada = g::date) as ad,
      max(r.ninos) filter (where r.entrada = g::date) as ni,
      max(r.bebes) filter (where r.entrada = g::date) as be,
      coalesce(bool_or(r.propietario) filter (where r.entrada = g::date), false) as prop
    from generate_series((p_desde - 1)::timestamp, p_hasta::timestamp, interval '1 day') g
    join r on r.salida = g::date or r.entrada = g::date
    group by 1, 2
  ), ap as (   -- salidas cuya noche está bloqueada: su limpieza pasa al día siguiente
    select d.fecha, d.apartamento from d
    where d.sale and not d.entra
      and exists (select 1 from bloqueos b where b.apartamento = d.apartamento and b.tipo = 'cierre' and b.desde = d.fecha and b.hasta = d.fecha)
  ), d2 as (
    select d.fecha, d.apartamento,
      (d.sale and not exists (select 1 from ap where ap.fecha = d.fecha and ap.apartamento = d.apartamento))
        or exists (select 1 from ap where ap.fecha = d.fecha - 1 and ap.apartamento = d.apartamento) as sale,
      d.entra,
      case when exists (select 1 from ap where ap.fecha = d.fecha and ap.apartamento = d.apartamento) then null else d.hs end as hs,
      d.ad, d.ni, d.be, d.prop
    from d
    union all
    select ap.fecha + 1, ap.apartamento, true, false, null, null, null, null, false
    from ap where not exists (select 1 from d where d.fecha = ap.fecha + 1 and d.apartamento = ap.apartamento)
  )
  select d.fecha, d.apartamento,
    case when d.sale and d.entra then 'salida-entrada' when d.sale or d.apartamento = 'KOMODIN' then 'salida' else 'activar' end,
    case when (d.sale and d.entra) or d.apartamento = 'KOMODIN' then null
         when d.sale then (case when a.propio and a.edificio like 'Alpes%' then null else 'off' end)
         else 'on' end,
    d.hs, d.ad, d.ni, d.be, d.prop
  from d2 d join apartamentos a on a.id = d.apartamento
  where d.fecha between p_desde and p_hasta and (d.sale or d.entra)
    and not (d.entra and not d.sale and d.apartamento = any (array['Cielo']))  -- R-12.14: Cielo no se activa
$function$;

-- VOLVER ATRÁS: volver a crear la función con la línea de «hs» como estaba:
--   max(r.hora_salida) filter (where r.salida = g::date) as hs,
-- (el resto de la función es idéntico).
