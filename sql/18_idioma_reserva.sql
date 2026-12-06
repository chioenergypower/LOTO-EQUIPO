-- 18 · Idioma del cliente en las reservas cerradas desde Recepción (06/12/2026)
-- ESTADO: APLICADO el 06/12/2026 con el OK de Chio (migración rec_reservas_idioma_20261206).
-- Pedido de Chio (06/12, tarde): «que siempre pidas también el idioma en la reserva», porque ICNEA le escribió
-- al cliente en inglés. ICNEA admite <customer_language> (ISO 639-1: es, en, fr…). Si no se le dice, escribe en inglés.
-- Qué cambia: una columna nueva «idioma» (por defecto español), y las dos funciones que guardan y leen la reserva.
-- No se borra ni se cambia ningún dato.

alter table privado.rec_reservas add column if not exists idioma text not null default 'es';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'rec_reservas_idioma_ok') then
    alter table privado.rec_reservas add constraint rec_reservas_idioma_ok check (idioma ~ '^[a-z]{2}$');
  end if;
end $$;

create or replace function public.rec_reserva(p_k text, p jsonb)
returns bigint language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare yo equipo; nid bigint; d1 date := (p->>'llegada')::date; d2 date := (p->>'salida')::date;
  idi text := lower(trim(coalesce(p->>'idioma', '')));
begin
  yo := _rec(p_k);
  if idi !~ '^[a-z]{2}$' then idi := 'es'; end if;
  if coalesce(p->>'email','') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'falta_email' using errcode = 'P0001'; end if;
  if coalesce(p->>'nombre','') = '' or coalesce(p->>'telefono','') = '' then raise exception 'faltan_datos' using errcode = 'P0001'; end if;
  if d2 <= d1 then raise exception 'fechas_no_validas' using errcode = 'P0001'; end if;
  if (select coalesce(f.plazas_junta,0) + case when a.propio then 1 else 0 end from apartamentos_ficha f join apartamentos a on a.id=f.id where f.id = p->>'apartamento')
     < coalesce((p->>'adultos')::int,0) + coalesce((p->>'ninos')::int,0) then
    raise exception 'supera_plazas' using errcode = 'P0001'; end if;
  if exists (select 1 from estancias s where s.apartamento = p->>'apartamento' and s.llegada < d2 and s.salida > d1)
     or exists (select 1 from bloqueos b where b.apartamento = p->>'apartamento' and b.desde < d2 and b.hasta >= d1)
     or exists (select 1 from privado.rec_reservas r where r.apartamento = p->>'apartamento' and r.estado in ('pendiente','creada') and r.llegada < d2 and r.salida > d1) then
    raise exception 'no_disponible' using errcode = 'P0001'; end if;
  insert into privado.rec_reservas(creado_por, apartamento, llegada, salida, adultos, ninos, bebes, nombre, apellidos, email, telefono, precio_total, canal, notas, idioma)
  values (yo.nombre, p->>'apartamento', d1, d2, coalesce((p->>'adultos')::int,1), coalesce((p->>'ninos')::int,0), coalesce((p->>'bebes')::int,0),
          p->>'nombre', p->>'apellidos', p->>'email', p->>'telefono', (p->>'precio_total')::numeric, coalesce(p->>'canal','Teléfono'), p->>'notas', idi)
  returning id into nid;
  insert into bloqueos(apartamento, desde, hasta, motivo, tipo) values (p->>'apartamento', d1, d2 - 1, 'Reserva recepción #' || nid || ' (pendiente ICNEA)', 'recepcion');
  return nid;
end $function$;

create or replace function public.rec_reserva_icnea_tomar(p_id bigint default null::bigint, p_pisos text[] default null::text[], p_marcar boolean default false)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare r privado.rec_reservas;
begin
  if p_id is null then
    update privado.rec_reservas set estado = 'pendiente',
           error = 'CODE: se quedó a medias; mirar en ICNEA si llegó a crearse antes de hacerla a mano'
     where estado = 'creando' and creado < now() - interval '15 minutes';
  end if;
  select * into r from privado.rec_reservas x
   where case when p_id is not null then x.id = p_id
              else x.estado = 'pendiente' and coalesce(x.error, '') not like 'CODE:%'
                   and (p_pisos is null or x.apartamento = any (p_pisos))
                   and x.creado < now() - interval '15 seconds' end
   order by x.creado limit 1 for update skip locked;
  if not found then return null; end if;
  if p_marcar then
    if r.estado <> 'pendiente' then return jsonb_build_object('id', r.id, 'estado', r.estado, 'no', 'no está pendiente'); end if;
    update privado.rec_reservas set estado = 'creando' where id = r.id;
  end if;
  return jsonb_build_object('id', r.id, 'estado', r.estado, 'apartamento', r.apartamento,
    'icnea', (select a.icnea from apartamentos a where a.id = r.apartamento),
    'llegada', r.llegada, 'salida', r.salida, 'adultos', r.adultos, 'ninos', r.ninos, 'bebes', r.bebes,
    'nombre', trim(r.nombre || ' ' || coalesce(r.apellidos, '')), 'email', r.email, 'telefono', r.telefono,
    'precio_total', r.precio_total, 'notas', r.notas, 'creado_por', r.creado_por, 'icnea_id', r.icnea_id,
    'idioma', r.idioma);
end $function$;
