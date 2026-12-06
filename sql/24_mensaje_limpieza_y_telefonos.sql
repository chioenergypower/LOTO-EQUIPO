-- 24 · «Mensaje a limpieza» que llegue de verdad, y teléfonos de los compañeros (06/12/2026)
-- ESTADO: APLICADO el 06/12/2026 con el OK de Chio (migración rec_mensaje_limpieza_y_telefonos_20261206).
-- Qué pasaba: el botón «Mensaje a limpieza» de la app de Recepción guardaba el mensaje para «limpieza» en general,
-- y la app de limpieza solo enseña a cada persona los mensajes que van a su nombre. No lo leía nadie.
-- Qué cambia: SOLO funciones. Ninguna tabla, columna ni dato.
--   · rec_mensaje: si el destinatario es «limpieza», guarda un mensaje para cada persona activa del equipo de limpieza.
--   · rec_equipo: añade el teléfono de cada compañero, si está apuntado en privado.reglas_proyecto con la clave
--     EQUIPO-TELEFONOS (lo escribe Claude recepción). Formato del contenido, en JSON: {"yudi":"+34 600 000 000","santi":"…"}
--     Las claves son los identificadores de la tabla equipo. Solo lo ve la app de Recepción.

create or replace function public.rec_mensaje(p_k text, p_para text, p_apartamento text, p_texto text)
returns void language plpgsql security definer set search_path to 'public' as $function$
declare yo equipo;
begin
  yo := _rec(p_k);
  if p_para = 'limpieza' then
    insert into mensajes(de, para, apartamento, texto)
    select yo.nombre, e.id, nullif(p_apartamento, ''), p_texto from equipo e where e.activo and e.rol = 'limpieza';
  else
    insert into mensajes(de, para, apartamento, texto) values (yo.nombre, p_para, nullif(p_apartamento, ''), p_texto);
  end if;
end $function$;

create or replace function public.rec_equipo(p_k text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare yo equipo; tel jsonb := '{}'::jsonb;
begin
  yo := _rec(p_k);
  begin
    select contenido::jsonb into tel from privado.reglas_proyecto where clave = 'EQUIPO-TELEFONOS';
  exception when others then tel := '{}'::jsonb;
  end;
  if tel is null or jsonb_typeof(tel) <> 'object' then tel := '{}'::jsonb; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'nombre', e.nombre, 'rol', e.rol, 'lider', e.lider, 'telefono', tel ->> e.id) order by e.rol, e.nombre)
                     from equipo e where e.activo and e.id <> yo.id), '[]'::jsonb);
end $function$;
