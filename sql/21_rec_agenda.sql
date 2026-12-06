-- 21 · Agenda de Recepción (06/12/2026)
-- ESTADO: APLICADO el 06/12/2026 (migración rec_agenda_20261206). Pedido de Chio: «Construye la agenda con lo que haga falta».
-- Qué es: la lista de lo que recepción tiene que hacer hoy y los próximos días: clientes a los que hay que llamar,
-- cosas que revisar, incidencias con sus instrucciones y notas propias. La ve solo la app de Recepción (de momento, solo
-- en modo prueba). Escriben en ella: recepción (desde la app), Claude recepción (por SQL) y el programa (llamadas del día antes).
-- Qué cambia: una tabla NUEVA y privada (privado.rec_agenda) y tres funciones nuevas. No toca nada de lo que ya hay.
-- Datos personales: nombre y teléfono del cliente, solo para el aviso «📞 Llama a…» (excepción aprobada por Chio el 06/12).
-- Nunca se ven desde la app de limpieza.

create table if not exists privado.rec_agenda (
  id bigint generated always as identity primary key,
  creado timestamptz not null default now(),
  creado_por text not null,
  fecha date not null,
  hora text,
  tipo text not null default 'tarea',
  apartamento text,
  titulo text not null,
  detalle text,
  instrucciones text,
  cliente text,
  telefono text,
  estado text not null default 'pendiente',
  intentos integer not null default 0,
  ultimo_intento timestamptz,
  resultado text,
  hecho timestamptz,
  hecho_por text,
  origen text,
  constraint rec_agenda_tipo_ok check (tipo in ('llamar','tarea','revisar','incidencia','nota')),
  constraint rec_agenda_estado_ok check (estado in ('pendiente','hecho','anulado'))
);
create unique index if not exists rec_agenda_origen_uq on privado.rec_agenda(origen) where origen is not null;
create index if not exists rec_agenda_pendiente_ix on privado.rec_agenda(fecha) where estado = 'pendiente';
alter table privado.rec_agenda enable row level security;
revoke all on privado.rec_agenda from anon, authenticated;

-- Lo que ve la app: lo pendiente (también lo atrasado), lo hecho estos 3 días, entradas y salidas de los próximos 7 días
-- y las reservas cerradas desde recepción que siguen sin pagar.
create or replace function public.rec_agenda(p_k text, p_dias integer default 14)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare yo equipo; hoy date := (now() at time zone 'Europe/Madrid')::date; dias integer := greatest(1, least(coalesce(p_dias, 14), 60));
begin
  yo := _rec(p_k);
  -- Llamada del día antes en los pisos de fuera de ICNEA (Emilio, Belén, Pablo, Pedro), si no viene el propietario.
  -- El nombre y el teléfono los completa Claude recepción (los lee de TimeTree).
  insert into privado.rec_agenda(creado_por, fecha, tipo, apartamento, titulo, detalle, origen)
  select 'Programa', t.fecha - 1, 'llamar', t.apartamento,
         'Llamar al cliente de ' || t.apartamento || ' (llega el ' || to_char(t.fecha, 'DD/MM') || ')',
         'Pídele que nos escriba por WhatsApp diciendo su nombre y a qué piso va. Así le mandamos la información de llegada.',
         'llegada:' || t.apartamento || ':' || t.fecha
    from tareas_limpieza t
   where t.apartamento in ('Emilio','Belén','Pablo','Pedro') and t.tipo = 'activar'
     and t.fecha between hoy and hoy + 21 and coalesce(t.nota, '') !~* 'propietari'
  on conflict do nothing;
  return jsonb_build_object(
    'hoy', hoy,
    'pendientes', coalesce((select jsonb_agg(to_jsonb(a) - 'origen' order by a.fecha, a.hora nulls last, a.id)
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
    'sin_pagar', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'apartamento', r.apartamento, 'llegada', r.llegada, 'salida', r.salida,
          'cliente', trim(r.nombre || ' ' || coalesce(r.apellidos, '')), 'telefono', r.telefono, 'total', r.precio_total, 'creado', r.creado) order by r.creado)
        from privado.rec_reservas r where r.estado in ('pendiente', 'creando', 'creada')), '[]'::jsonb));
end $function$;

-- Apuntar algo nuevo desde la app.
create or replace function public.rec_agenda_nueva(p_k text, p jsonb)
returns bigint language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare yo equipo; nid bigint; hoy date := (now() at time zone 'Europe/Madrid')::date; t text := coalesce(nullif(p->>'tipo', ''), 'tarea');
begin
  yo := _rec(p_k);
  if coalesce(trim(p->>'titulo'), '') = '' then raise exception 'falta_titulo' using errcode = 'P0001'; end if;
  if t not in ('llamar','tarea','revisar','incidencia','nota') then t := 'tarea'; end if;
  insert into privado.rec_agenda(creado_por, fecha, hora, tipo, apartamento, titulo, detalle, instrucciones, cliente, telefono)
  values (yo.nombre, coalesce(nullif(p->>'fecha', '')::date, hoy), nullif(p->>'hora', ''), t, nullif(p->>'apartamento', ''),
          left(trim(p->>'titulo'), 200), nullif(left(p->>'detalle', 1000), ''), nullif(left(p->>'instrucciones', 2000), ''),
          nullif(left(p->>'cliente', 120), ''), nullif(left(p->>'telefono', 30), ''))
  returning id into nid;
  return nid;
end $function$;

-- Botones de cada apunte: hecho, contactado, no_contesta, posponer, quitar, reabrir.
create or replace function public.rec_agenda_marcar(p_k text, p_id bigint, p_accion text, p_texto text default null, p_fecha date default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare yo equipo; a privado.rec_agenda; hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  yo := _rec(p_k);
  select * into a from privado.rec_agenda where id = p_id for update;
  if not found then raise exception 'no_existe' using errcode = 'P0001'; end if;
  if p_accion = 'hecho' then
    update privado.rec_agenda set estado = 'hecho', hecho = now(), hecho_por = yo.nombre, resultado = coalesce(nullif(trim(p_texto), ''), resultado) where id = p_id;
  elsif p_accion = 'contactado' then
    update privado.rec_agenda set estado = 'hecho', hecho = now(), hecho_por = yo.nombre,
           resultado = coalesce(nullif(trim(p_texto), ''), 'Contactado: va a escribir por WhatsApp') where id = p_id;
    -- Claude recepción queda avisado para mandarle la información en cuanto escriba (no en las pruebas).
    if coalesce(a.cliente, '') !~* '^PRUEBA' then
      insert into rec_notas(de, para, apartamento, texto, importante, tipo, telefono)
      values (yo.nombre, 'Claude', a.apartamento,
              '📞 CONTACTADO · ' || coalesce(a.cliente, 'cliente') || coalesce(' · ' || a.apartamento, '') || ': ' || yo.nombre ||
              ' ha hablado con él y va a escribir por WhatsApp. En cuanto escriba, envíale la información que le toca. (' || a.titulo || ')',
              true, 'contacto', a.telefono);
    end if;
  elsif p_accion = 'no_contesta' then
    update privado.rec_agenda set intentos = intentos + 1, ultimo_intento = now(),
           resultado = 'No contesta (' || (intentos + 1) || ' ' || case when intentos + 1 = 1 then 'intento' else 'intentos' end || ', último ' ||
                       to_char(now() at time zone 'Europe/Madrid', 'DD/MM HH24:MI') || ' · ' || yo.nombre || ')' where id = p_id;
  elsif p_accion = 'posponer' then
    update privado.rec_agenda set fecha = coalesce(p_fecha, greatest(fecha, hoy) + 1) where id = p_id;
  elsif p_accion = 'quitar' then
    update privado.rec_agenda set estado = 'anulado', hecho = now(), hecho_por = yo.nombre where id = p_id;
  elsif p_accion = 'reabrir' then
    update privado.rec_agenda set estado = 'pendiente', hecho = null, hecho_por = null where id = p_id;
  else
    raise exception 'accion_desconocida' using errcode = 'P0001';
  end if;
  return jsonb_build_object('ok', true);
end $function$;
