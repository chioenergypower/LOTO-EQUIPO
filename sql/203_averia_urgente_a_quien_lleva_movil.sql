-- 203 · 23/12/2026 · Pedido 1658 de Claude recepción.
-- «AVERÍA URGENTE» (incidencia_v2) iba siempre a 'santi'. Ahora va a sete y a QUIEN LLEVA EL MÓVIL ese día (privado.recepcion_movil).
-- Deshacer: volver a poner  e.id in ('sete','santi')  en las dos consultas de incidencia_v2.
create or replace function public.incidencia_v2(p_k text, p_apartamento text, p_descripcion text, p_urgente boolean)
 returns bigint language plpgsql security definer set search_path to 'public'
as $function$
declare yo equipo; obrero text; nid bigint; txt text; es_urg boolean; act boolean; tec text; tecn text;
begin
  if privado._parte_sin_fotos_bloqueado() then raise exception 'faltan_2_fotos' using errcode = 'P0001'; end if;
  yo := _quien(p_k);
  if length(trim(coalesce(p_descripcion, ''))) = 0 then raise exception 'falta_descripcion'; end if;
  select case when count(*) = 1 then min(id) end into obrero from equipo where rol = 'mantenimiento' and activo;
  insert into partes(apartamento, descripcion, urgente, reporta, asignado, estado)
  values (p_apartamento, left(trim(p_descripcion), 600), coalesce(p_urgente, false), yo.nombre, obrero,
          case when obrero is null then 'pendiente' else 'asignado' end)
  returning id into nid;
  act := privado._aj('partes_urgentes_activo', 'false') = 'true';
  select urgente into es_urg from partes where id = nid;
  if act and es_urg then
    tec := privado.mant_tecnico_dia(_hoy());
    select nombre into tecn from equipo where id = tec and activo;
    txt := upper(coalesce(nullif(p_apartamento,''),'SIN PISO')) || ': 🔴 AVERÍA URGENTE (parte ' || nid || '). ' || left(trim(p_descripcion), 400) || ' · Avisa: ' || yo.nombre;
    insert into mensajes(de, para, apartamento, texto, urgente)
    select 'sistema', e.id, p_apartamento, txt, true from equipo e
     where e.activo and ((e.rol = 'mantenimiento' and privado.mant_jose_trabaja(_hoy())) or e.id in ('sete', privado.recepcion_movil(_hoy())));
    if yo.id is distinct from tec then
      insert into mensajes(de, para, apartamento, texto) values ('recepcion', yo.id, p_apartamento,
        'Aviso urgente recibido ✅. Ya hemos avisado a ' || coalesce(tecn, 'mantenimiento') || '. Enseguida te digo si va y a qué hora.');
    end if;
  elsif not act and coalesce(p_urgente, false) then
    txt := upper(coalesce(nullif(p_apartamento,''),'SIN PISO')) || ': 🔴 AVERÍA URGENTE (parte ' || nid || '). ' || left(trim(p_descripcion), 400) || ' · Avisa: ' || yo.nombre;
    insert into mensajes(de, para, apartamento, texto, urgente)
    select 'sistema', e.id, p_apartamento, txt, true from equipo e where e.activo and (e.rol = 'mantenimiento' or e.id in ('sete', privado.recepcion_movil(_hoy())));
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', p_apartamento, txt || ' → CONFIRMAR con José si va y contestar a ' || yo.nombre, true);
    insert into mensajes(de, para, apartamento, texto) values ('recepcion', yo.id, p_apartamento,
      'Aviso urgente recibido ✅. Ya hemos avisado a José (mantenimiento). Enseguida te digo si va y a qué hora.');
  end if;
  return nid;
end $function$;
