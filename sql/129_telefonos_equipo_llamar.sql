-- 129 · Teléfonos del equipo en la base + botón «📞 Llamar» en Recepción · 11/12/2026 (Chio: «sí, Claude tiene todos»)
-- Los teléfonos viven SOLO en la base (tabla privada). Nunca en el código ni en el repositorio público.
-- Solo los ve Recepción (y solo los de quien va a limpiar un piso sucio de hoy). Claude recepción los rellena
-- con privado.equipo_telefono(id, telefono). No se borra nada.

create table if not exists privado.equipo_telefonos (
  persona text primary key references public.equipo(id),
  telefono text not null check (telefono ~ '^\+?[0-9 ]{9,16}$'),
  actualizado timestamptz not null default now(),
  por text not null default 'Code'
);
alter table privado.equipo_telefonos enable row level security;
revoke all on privado.equipo_telefonos from anon, authenticated;

-- Claude recepción guarda o cambia un teléfono (solo con la llave de servicio)
create or replace function privado.equipo_telefono(p_persona text, p_telefono text, p_por text default 'Claude recepción')
returns text language plpgsql security definer set search_path = public, privado as $f$
declare v text := regexp_replace(trim(coalesce(p_telefono, '')), '[^0-9+ ]', '', 'g');
begin
  if not exists (select 1 from equipo where id = p_persona) then return 'No existe esa persona en el equipo: ' || coalesce(p_persona, '(vacío)'); end if;
  insert into privado.equipo_telefonos(persona, telefono, por) values (p_persona, v, p_por)
  on conflict (persona) do update set telefono = excluded.telefono, por = excluded.por, actualizado = now();
  return 'Guardado el teléfono de ' || p_persona;
end $f$;
revoke all on function privado.equipo_telefono(text, text, text) from public, anon, authenticated;

-- lista de llamadas para un grupo de personas: [{nombre, tel}]
create or replace function privado._tels(p text[]) returns jsonb language sql stable security definer set search_path = public, privado as $f$
  select coalesce(jsonb_agg(jsonb_build_object('nombre', coalesce(e.nombre, u.id), 'tel', t.telefono) order by u.n), '[]')
  from unnest(p) with ordinality u(id, n) left join equipo e on e.id = u.id left join privado.equipo_telefonos t on t.persona = u.id
$f$;
revoke all on function privado._tels(text[]) from public, anon, authenticated;

-- Lista de activar: el aviso de sucio trae a quién llamar (solo la app de Recepción)
create or replace function public.rec_activar_lista(p_k text, p_fecha date default null)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare yo equipo; f date := coalesce(p_fecha, (now() at time zone 'Europe/Madrid')::date);
begin
  select * into yo from equipo where clave = p_k and activo and rol = 'recepcion';
  if yo is null then raise exception 'enlace_no_valido' using errcode = 'P0001'; end if;
  return jsonb_build_object('fecha', f, 'pisos', coalesce((
    select jsonb_agg(jsonb_build_object('id', t.id, 'apartamento', t.apartamento, 'tipo', t.tipo, 'hora_entrada', t.hora_entrada,
      'energia', t.energia, 'peticiones', t.peticiones, 'limpio', t.fin, 'activado', t.activado, 'activado_por', t.activado_por,
      'sucio', (select jsonb_build_object('hora', to_char(s.creado at time zone 'Europe/Madrid', 'HH24:MI'), 'por', s.avisado_por, 'nota', s.nota,
                  'personas', privado._nombres(t.personas), 'limpio', s.limpio,
                  'llamar', case when s.limpio is null then privado._tels(t.personas) else '[]'::jsonb end,
                  'empezado', to_char(t.inicio at time zone 'Europe/Madrid', 'HH24:MI'))
                from privado.pisos_sucios s where s.tarea = t.id order by s.id desc limit 1),
      'reposiciones', (select coalesce(jsonb_agg(jsonb_build_object('objeto', r.objeto, 'precio', r.precio)), '[]') from reposiciones r
                       where r.apartamento = t.apartamento and (r.creado at time zone 'Europe/Madrid')::date = f),
      'partes', (select coalesce(jsonb_agg(jsonb_build_object('descripcion', p.descripcion, 'urgente', p.urgente, 'estado', p.estado)), '[]') from partes p
                       where p.apartamento = t.apartamento and p.cerrado is null))
      order by t.activado nulls first, t.hora_entrada nulls last, t.apartamento)
    from tareas_limpieza t where t.fecha = f and t.tipo in ('activar','entrada','salida-entrada')), '[]'));
end $f$;
