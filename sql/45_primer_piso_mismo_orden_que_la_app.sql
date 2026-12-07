-- 45 · El «primer piso» del aviso de la hora de empezar sigue el MISMO orden que la app de Limpieza.
-- Aplicado el 07/12/2026 con el OK de la dueña. No toca tablas ni datos: solo cambia una función.
--
-- Antes: cuando varios pisos quedaban libres a la misma hora, el aviso elegía el primero por abecedario.
-- Ahora: igual que la app → 1) los que ya están libres, 2) el que queda libre antes,
--        3) a igual hora, el que tiene entrada de cliente ese día, 4) edificio y nombre.
-- La HORA de empezar no cambia: solo cambia qué piso se nombra.
--
-- Volver atrás: en la línea de «piso», dejar  order by libre nulls first, apartamento  y quitar el join.

create or replace function privado.hora_inicio_persona(p_persona text, p_fecha date)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public', 'privado'
as $function$
  with t as (
    select x.apartamento, a.edificio, coalesce(x.hora_entrada, '17:00') as entra,
           case x.tipo when 'salida-entrada' then 0 when 'salida' then 1 else 2 end as rango,
           case when x.tipo = 'obra' or coalesce(x.nota, '') ~* 'LIBRE' then null
                else coalesce(privado._hhmm(x.hora_salida), time '11:00') end as libre
    from tareas_limpieza x left join apartamentos a on a.id = x.apartamento
    where x.fecha = p_fecha and p_persona = any(x.personas) and x.tipo in ('salida', 'salida-entrada', 'obra')
      and x.origen is distinct from 'prueba'
  ), c as (
    select count(*) n, coalesce(bool_or(libre is null), false) ya, min(libre) primero,
           (array_agg(apartamento order by greatest(libre, time '09:30') nulls first, rango, entra, edificio, apartamento))[1] piso,
           privado._aj('limpieza_hora_normal', '10:00')::time normal,
           make_interval(mins => privado._aj('limpieza_antes_min', '30')::int) antes
    from t
  )
  select case when n = 0 or privado._aj('hora_inicio_activo', 'true') <> 'true' then null else jsonb_build_object(
    'fecha', p_fecha,
    'hora', to_char(case when ya then least(normal, coalesce(primero - antes, normal)) else primero - antes end, 'HH24:MI'),
    'piso', piso, 'ya_libre', ya, 'libre', case when ya then null else to_char(primero, 'HH24:MI') end) end
  from c
$function$;
