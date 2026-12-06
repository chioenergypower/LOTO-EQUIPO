-- 23 · Buscador de reservas por nombre, instrucciones de llegada en «Apartamentos» y lista del equipo (06/12/2026)
-- ESTADO: APLICADO el 06/12/2026 (migración rec_buscar_reserva_20261206).
-- Para qué: el cliente llama, dice su nombre y no sabe en qué piso está. Recepción escribe el nombre y sale el piso,
-- las fechas y si está alojado, llega hoy o es una reserva futura.
-- Qué cambia: SOLO funciones (dos nuevas y un dato más en rec_apartamentos). Ninguna tabla, columna ni dato.
-- Quién lo ve: solo la app de Recepción (hace falta la clave de recepción). Nunca la app de limpieza.

create or replace function public.rec_buscar_reserva(p_k text, p_q text, p_dias integer default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare yo equipo; hoy date := (now() at time zone 'Europe/Madrid')::date;
  de text := 'áéíóúüàèìòùñ'; a text := 'aeiouuaeioun';
  q text := translate(lower(trim(replace(replace(coalesce(p_q, ''), '%', ''), '_', ' '))), de, a);
  w text[]; res jsonb; mas integer;
begin
  yo := _rec(p_k);
  if length(q) < 2 then return jsonb_build_object('reservas', '[]'::jsonb, 'mas', 0); end if;
  w := regexp_split_to_array(q, '\s+');
  with base as (
    select s.apartamento, s.llegada, s.salida, s.cliente, s.reserva, s.hora_entrada, null::bigint as rec_id
      from estancias s where s.salida >= hoy
    union all
    -- reservas cerradas en la app que todavía no han llegado a ICNEA
    select r.apartamento, r.llegada, r.salida, trim(r.nombre || ' ' || coalesce(r.apellidos, '')), null, null, r.id
      from privado.rec_reservas r where r.salida >= hoy and r.estado in ('pendiente', 'creando')
  ), m as (
    select b.*, ap.edificio, ap.planta, ap.puerta, ap.propio,
           case when b.llegada < hoy and b.salida > hoy then 'alojado' when b.salida = hoy and b.llegada < hoy then 'sale_hoy'
                when b.llegada = hoy then 'llega_hoy' else 'futura' end as situacion
      from base b left join apartamentos ap on ap.id = b.apartamento
     where not exists (select 1 from unnest(w) x
                        where translate(lower(coalesce(b.cliente, '') || ' ' || b.apartamento || ' ' || coalesce(b.reserva, '')), de, a) not like '%' || x || '%')
  )
  select coalesce((select jsonb_agg(to_jsonb(z) order by z.orden, z.llegada, z.apartamento) from (
            select m.*, case m.situacion when 'alojado' then 1 when 'sale_hoy' then 2 when 'llega_hoy' then 3 else 4 end as orden,
                   (m.salida - m.llegada) as noches
              from m where p_dias is null or m.llegada <= hoy + p_dias
             order by case m.situacion when 'alojado' then 1 when 'sale_hoy' then 2 when 'llega_hoy' then 3 else 4 end, m.llegada limit 40) z), '[]'::jsonb),
         (select count(*) from m where p_dias is not null and m.llegada > hoy + p_dias)
    into res, mas;
  return jsonb_build_object('hoy', hoy, 'reservas', res, 'mas', mas);
end $function$;

-- Apartamentos: se añade el texto de «cómo llegar» de cada piso (antes solo venía en los que entran hoy).
create or replace function public.rec_apartamentos(p_k text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare yo equipo;
begin
  yo := _rec(p_k);
  return coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'edificio',a.edificio,'portal',a.portal,'planta',a.planta,'puerta',a.puerta,'parking',a.parking,'propio',a.propio,
    'cajetin',a.cajetin,'codigo',a.codigo,
    'plazas',coalesce(f.plazas_junta,f.capacidad_icnea),'plazas_reales',f.plazas_reales,'camas',coalesce(f.plazas_reales_nota,f.camas),'camas_ficha',coalesce(f.camas,''),'dormitorios',f.dormitorios,'altillo',f.altillo,'mascotas',f.mascotas,'wifi',f.wifi_datos,
    'instrucciones',f.instrucciones_llegada)
    order by a.edificio, a.id) from apartamentos a left join apartamentos_ficha f on f.id=a.id),'[]'::jsonb);
end $function$;

-- Compañeros a los que recepción puede escribir desde la app (identificador, nombre y puesto; nunca claves).
-- (El identificador se añadió con la migración rec_equipo_con_id_20261206: es el que usa su app para recibir mensajes.)
create or replace function public.rec_equipo(p_k text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare yo equipo;
begin
  yo := _rec(p_k);
  return coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'nombre', e.nombre, 'rol', e.rol, 'lider', e.lider) order by e.rol, e.nombre)
                     from equipo e where e.activo and e.id <> yo.id), '[]'::jsonb);
end $function$;
