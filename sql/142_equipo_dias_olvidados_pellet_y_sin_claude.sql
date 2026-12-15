-- sql/142 · Chio 15/12/2026, tras 2 días sin Claude (sábado 12 → martes 15).
-- 1) privado.turnos + public.chio_equipo_dias / chio_turno / chio_tarea_nueva: en el Panel, pestaña «Días», quién trabaja cada día
--    (Limpieza sale sola de las tareas; Mantenimiento de los días de José; Recepción y extras los apunta Chio) y añadir pisos o tareas.
-- 2) privado.olvidados + public.olvidado_nuevo: «🧳 Objeto olvidado» con foto en Limpieza → Recepción y Claude recepción
--    (que avisa al cliente y le manda la foto). Claude: privado.olvidados_abiertos(), privado.olvidado_foto(id), privado.olvidado_estado(id, estado, nota).
-- 3) Pellet de Iris (ajustes.pellet_pisos): toda tarea de Iris lleva la petición «🔥 PELLET…» (2 sacos la primera limpieza desde el
--    15/12, 1 saco las siguientes) y la activación lleva «comprobar que hay pellet». Se marca como cualquier petición.
-- 4) Sin Claude, que no se pierda nada:
--    · privado.relevo_sin_claude() (cada 10 min, 08–22 h): lo que Claude recepción no atiende en 45 min pasa a Recepción (Santi) y
--      se avisa a Chio al móvil (máximo una vez cada 2 h).
--    · privado.limpiezas_sin_terminar() (cada hora, 07–21 h): una limpieza de los 3 últimos días sin terminar pasa sola a hoy
--      (si el piso no tiene cliente dentro) con su aviso.
-- Nada se borra. Deshacer: unschedule de los dos relojes, drop trigger pellet_peticion on tareas_limpieza, y drop de las funciones.

create table if not exists privado.turnos (
  id bigserial primary key,
  fecha date not null,
  persona text not null references public.equipo(id),
  area text not null check (area in ('limpieza','mantenimiento','recepcion')),
  nota text,
  creado timestamptz not null default now(),
  por text,
  unique (fecha, persona, area)
);
alter table privado.turnos enable row level security;
revoke all on privado.turnos from public, anon, authenticated;

create or replace function public.chio_equipo_dias(p_k text, p_desde date default null, p_dias int default 21)
returns jsonb language plpgsql stable security definer set search_path to 'public','privado' as $f$
declare h date := _hoy(); d1 date; n int;
begin
  perform _chio(p_k);
  d1 := greatest(coalesce(p_desde, h), h - 7); n := least(greatest(coalesce(p_dias, 21), 1), 60);
  return jsonb_build_object('desde', d1, 'dias', (select jsonb_agg(x order by (x->>'fecha')) from (
    select jsonb_build_object(
      'fecha', g.d,
      'limpieza', coalesce((select jsonb_agg(distinct e.nombre) from equipo e where e.id in (
          select unnest(t.personas) from tareas_limpieza t where t.fecha = g.d and t.tipo <> 'activar'
          union select u.persona from privado.turnos u where u.fecha = g.d and u.area = 'limpieza')), '[]'),
      'mant', coalesce((select jsonb_agg(distinct e.nombre) from equipo e where e.id in (
          select 'jose_matador' where privado.mant_jose_trabaja(g.d)
          union select u.persona from privado.turnos u where u.fecha = g.d and u.area = 'mantenimiento')), '[]'),
      'rec', coalesce((select jsonb_agg(distinct e.nombre) from equipo e where e.id in (
          select unnest(t.personas) from tareas_limpieza t where t.fecha = g.d and t.tipo = 'activar'
          union select u.persona from privado.turnos u where u.fecha = g.d and u.area = 'recepcion')), '[]'),
      'apuntados', coalesce((select jsonb_agg(jsonb_build_object('id', u.id, 'area', u.area, 'persona', u.persona, 'nombre', e.nombre, 'nota', u.nota) order by u.area, e.nombre)
          from privado.turnos u join equipo e on e.id = u.persona where u.fecha = g.d), '[]'),
      'pisos', coalesce((select jsonb_agg(jsonb_build_object('piso', t.apartamento, 'tipo', t.tipo, 'hecho', t.fin is not null or t.activado is not null) order by t.tipo, t.apartamento)
          from tareas_limpieza t where t.fecha = g.d), '[]')) x
    from (select gs::date d from generate_series(d1::timestamp, (d1 + n - 1)::timestamp, interval '1 day') gs) g) z),
    'personas', (select jsonb_agg(jsonb_build_object('id', e.id, 'nombre', e.nombre, 'rol', e.rol) order by e.rol, e.nombre) from equipo e where e.activo),
    'pisos', (select jsonb_agg(a.id order by a.id) from apartamentos a where a.id not in ('KOMODIN','Casa Chio')));
end $f$;

create or replace function public.chio_turno(p_k text, p_fecha date, p_persona text, p_area text, p_quitar boolean default false, p_nota text default null)
returns jsonb language plpgsql security definer set search_path to 'public','privado' as $f$
begin
  perform _chio(p_k);
  if p_area not in ('limpieza','mantenimiento','recepcion') then raise exception 'area_no_valida'; end if;
  if not exists (select 1 from equipo where id = p_persona and activo) then raise exception 'persona_no_valida'; end if;
  if coalesce(p_quitar, false) then
    delete from privado.turnos where fecha = p_fecha and persona = p_persona and area = p_area;
  else
    insert into privado.turnos(fecha, persona, area, nota, por) values (p_fecha, p_persona, p_area, nullif(left(trim(coalesce(p_nota,'')),200),''), 'chio')
    on conflict (fecha, persona, area) do update set nota = excluded.nota;
  end if;
  return jsonb_build_object('ok', true);
end $f$;

create or replace function public.chio_tarea_nueva(p_k text, p_fecha date, p_piso text, p_tipo text, p_nota text default null)
returns jsonb language plpgsql security definer set search_path to 'public','privado' as $f$
declare v_id bigint; v_per text[]; nt text := nullif(left(trim(coalesce(p_nota,'')),500),'');
begin
  perform _chio(p_k);
  if p_fecha < _hoy() then raise exception 'fecha_pasada'; end if;
  if not exists (select 1 from apartamentos where id = p_piso) then raise exception 'piso_no_valido'; end if;
  if p_tipo not in ('salida','salida-entrada','activar','apagar','obra') then raise exception 'tipo_no_valido'; end if;
  if exists (select 1 from tareas_limpieza where fecha = p_fecha and apartamento = p_piso) then raise exception 'ya_hay_tarea'; end if;
  if p_tipo in ('activar','apagar') then
    select t.personas into v_per from tareas_limpieza t where t.tipo = 'activar' and cardinality(t.personas) > 0 order by t.fecha desc limit 1;
  else
    v_per := privado.pareja_con_menos(p_fecha, p_piso);
  end if;
  insert into tareas_limpieza(fecha, apartamento, tipo, personas, nota, origen)
  values (p_fecha, p_piso, p_tipo, coalesce(v_per, '{}'), '👑 Añadida por Chio' || coalesce(': ' || nt, ''), 'chio')
  returning id into v_id;
  insert into mensajes(de, para, apartamento, texto) values ('sistema', 'recepcion', p_piso,
    upper(p_piso) || ': 👑 Chio ha añadido ' || case p_tipo when 'activar' then 'una activación' when 'apagar' then 'un apagado' when 'obra' then 'una tarea' else 'una limpieza' end
    || ' para el ' || to_char(p_fecha, 'DD/MM') || coalesce(' (' || nt || ')', '') || '.');
  return jsonb_build_object('ok', true, 'id', v_id, 'personas', coalesce(v_per, '{}'));
end $f$;

revoke all on function public.chio_equipo_dias(text,date,int), public.chio_turno(text,date,text,text,boolean,text), public.chio_tarea_nueva(text,date,text,text,text) from public;
grant execute on function public.chio_equipo_dias(text,date,int), public.chio_turno(text,date,text,text,boolean,text), public.chio_tarea_nueva(text,date,text,text,text) to anon, authenticated;

-- 2) Objetos olvidados
create table if not exists privado.olvidados (
  id bigserial primary key,
  apartamento text not null references public.apartamentos(id),
  fecha date not null,
  descripcion text not null,
  foto text,
  por text,
  ts timestamptz not null default now(),
  estado text not null default 'por_avisar' check (estado in ('por_avisar','avisado','lo_recoge','enviado','no_lo_quiere','cerrado')),
  nota text,
  actualizado timestamptz
);
alter table privado.olvidados enable row level security;
revoke all on privado.olvidados from public, anon, authenticated;

create or replace function public.olvidado_nuevo(p_k text, p_apartamento text, p_descripcion text, p_foto text default null)
returns jsonb language plpgsql security definer set search_path to 'public','privado' as $f$
declare yo equipo; v_id bigint; de text := nullif(left(trim(coalesce(p_descripcion,'')),300),'');
begin
  yo := _quien(p_k);
  if de is null then raise exception 'falta_texto'; end if;
  if not exists (select 1 from apartamentos where id = p_apartamento) then raise exception 'piso_no_valido'; end if;
  if p_foto is not null and (length(p_foto) > 1500000 or p_foto not like 'data:image/%') then raise exception 'foto_no_valida'; end if;
  insert into privado.olvidados(apartamento, fecha, descripcion, foto, por) values (p_apartamento, _hoy(), de, p_foto, yo.nombre) returning id into v_id;
  insert into mensajes(de, para, apartamento, texto) values ('sistema', 'recepcion', p_apartamento,
    upper(p_apartamento) || ': 🧳 ' || yo.nombre || ' ha encontrado un objeto olvidado: ' || de || case when p_foto is null then ' (sin foto)' else ' (con foto)' end || '. Lo guarda en recepción/almacén.');
  insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', p_apartamento,
    '🧳 OBJETO OLVIDADO nº ' || v_id || ' · ' || upper(p_apartamento) || ': ' || de || ' (encontrado por ' || yo.nombre || '). Avisa al último cliente que salió de este piso, por su canal, y mándale la foto (select privado.olvidado_foto(' || v_id || ');). Pregúntale si lo recoge o se lo enviamos (envío a su cargo). Luego: select privado.olvidado_estado(' || v_id || ', ''avisado'' | ''lo_recoge'' | ''enviado'' | ''no_lo_quiere'' | ''cerrado'', ''nota'');', true, 'nota');
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;
revoke all on function public.olvidado_nuevo(text,text,text,text) from public;
grant execute on function public.olvidado_nuevo(text,text,text,text) to anon, authenticated;

create or replace function privado.olvidados_abiertos()
returns table(id bigint, apartamento text, fecha date, descripcion text, con_foto boolean, por text, estado text, nota text)
language sql security definer set search_path to 'public','privado' as $f$
  select o.id, o.apartamento, o.fecha, o.descripcion, o.foto is not null, o.por, o.estado, o.nota from privado.olvidados o where o.estado <> 'cerrado' order by o.ts;
$f$;
create or replace function privado.olvidado_foto(p_id bigint) returns text language sql security definer set search_path to 'public','privado' as $f$
  select foto from privado.olvidados where id = p_id;
$f$;
create or replace function privado.olvidado_estado(p_id bigint, p_estado text, p_nota text default null)
returns jsonb language plpgsql security definer set search_path to 'public','privado' as $f$
begin
  update privado.olvidados set estado = p_estado, nota = coalesce(nullif(left(trim(coalesce(p_nota,'')),300),''), nota), actualizado = now() where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no existe'); end if;
  return jsonb_build_object('ok', true);
end $f$;
revoke all on function privado.olvidados_abiertos(), privado.olvidado_foto(bigint), privado.olvidado_estado(bigint,text,text) from public, anon, authenticated;

-- 3) Pellet de Iris
insert into ajustes(clave, valor) values ('pellet_pisos', '{"Iris": {"desde": "2026-12-15", "sacos_primera": 2, "sacos": 1}}'::jsonb)
on conflict (clave) do nothing;

create or replace function privado.pellet_peticion() returns trigger language plpgsql security definer set search_path to 'public','privado' as $f$
declare c jsonb; n int; txt text; arr jsonb;
begin
  if new.fin is not null or new.fecha < _hoy() then return new; end if;
  select valor -> new.apartamento into c from ajustes where clave = 'pellet_pisos';
  if c is null then return new; end if;
  if new.tipo in ('activar') then
    txt := '🔥 PELLET: comprueba que hay saco de pellet arriba. Si no hay, súbelo: está en la plaza de parking de Copo (llave del parking de Copo con etiqueta AZUL; si no está, cuartito 1 de las sábanas limpias → cajetín NEGRO de llaves → llaves de Copo con etiqueta VERDE).';
  elsif new.tipo in ('salida','salida-entrada','entrada') then
    select case when exists (select 1 from tareas_limpieza t where t.apartamento = new.apartamento and t.id is distinct from new.id
                and t.tipo in ('salida','salida-entrada','entrada') and t.fecha >= (c->>'desde')::date and t.fecha < new.fecha)
           then coalesce((c->>'sacos')::int, 1) else coalesce((c->>'sacos_primera')::int, 2) end into n;
    txt := '🔥 PELLET: subir ' || n || case when n = 1 then ' saco' else ' sacos' end || ' de pellet al piso. Están en la plaza de parking de Copo (llave del parking de Copo con etiqueta AZUL; si no está, cuartito 1 de las sábanas limpias → cajetín NEGRO de llaves → llaves de Copo con etiqueta VERDE). Márcalo cuando estén arriba.';
  else
    return new;
  end if;
  arr := coalesce((select jsonb_agg(x) from jsonb_array_elements(coalesce(new.peticiones,'[]'::jsonb)) x where x #>> '{}' not like '🔥 PELLET%'), '[]'::jsonb);
  new.peticiones := arr || to_jsonb(txt);
  return new;
end $f$;
drop trigger if exists pellet_peticion on public.tareas_limpieza;
create trigger pellet_peticion before insert or update on public.tareas_limpieza for each row execute function privado.pellet_peticion();
update public.tareas_limpieza set fecha = fecha where apartamento in (select jsonb_object_keys(valor) from ajustes where clave = 'pellet_pisos') and fecha >= _hoy() and fin is null;

-- 4) Sin Claude, que no se pierda nada
create table if not exists privado.relevo_humano (
  origen text not null, ref_id bigint not null, ts timestamptz not null default now(), primary key (origen, ref_id));
alter table privado.relevo_humano enable row level security;
revoke all on privado.relevo_humano from public, anon, authenticated;

create or replace function privado.relevo_sin_claude() returns jsonb language plpgsql security definer set search_path to 'public','privado' as $f$
declare r record; n int := 0; hora int := extract(hour from now() at time zone 'Europe/Madrid');
begin
  if hora < 8 or hora >= 22 then return jsonb_build_object('ok', true, 'fuera_de_hora', true); end if;
  for r in select x.id, x.apartamento, x.texto, x.ts from rec_notas x
            where x.para ilike 'claude%' and x.hecho is null and x.de <> 'Code'
              and x.ts < now() - interval '45 minutes' and x.ts > now() - interval '3 days'
              and (x.importante or x.texto like '📩%' or x.texto like '📬%')
              and not exists (select 1 from privado.relevo_humano h where h.origen = 'rec_nota' and h.ref_id = x.id)
            order by x.ts limit 20 loop
    insert into privado.relevo_humano(origen, ref_id) values ('rec_nota', r.id);
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
      '🤖➡️👤 Claude no lo ha atendido (desde las ' || to_char(r.ts at time zone 'Europe/Madrid', 'HH24:MI') || '). Atiéndelo tú: '
      || left(regexp_replace(split_part(split_part(r.texto, ' Léelo entero', 1), ' select ', 1), '\s+', ' ', 'g'), 300), true);
    n := n + 1;
  end loop;
  if n > 0 and not exists (select 1 from privado.relevo_humano where origen = 'aviso_chio' and ts > now() - interval '2 hours') then
    insert into privado.relevo_humano(origen, ref_id) values ('aviso_chio', extract(epoch from now())::bigint);
    perform privado.avisar('chio', '🤖 Claude recepción no está atendiendo: ' || n || case when n = 1 then ' aviso pasado' else ' avisos pasados' end || ' a la app de Recepción para que los atienda Santi.', false);
  end if;
  return jsonb_build_object('ok', true, 'pasados', n);
end $f$;

create or replace function privado.limpiezas_sin_terminar() returns jsonb language plpgsql security definer set search_path to 'public','privado' as $f$
declare r record; h date := _hoy(); n int := 0; v_id bigint; ocupado boolean;
begin
  for r in select t.* from tareas_limpieza t
            where t.fecha between h - 3 and h - 1 and t.fecha >= '2026-12-12'
              and t.tipo in ('salida','salida-entrada','entrada','obra') and t.fin is null
              and not exists (select 1 from tareas_limpieza z where z.apartamento = t.apartamento and z.fecha > t.fecha and z.fecha <= h and (z.fin is not null or z.fecha = h))
              and not exists (select 1 from privado.relevo_humano x where x.origen = 'arrastre' and x.ref_id = t.id) loop
    insert into privado.relevo_humano(origen, ref_id) values ('arrastre', r.id);
    select exists (select 1 from estancias s where s.apartamento = r.apartamento and s.llegada > r.fecha and s.llegada <= h and s.salida > h) into ocupado;
    if ocupado then
      insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
        upper(r.apartamento) || ': ⚠️ la limpieza del ' || to_char(r.fecha, 'DD/MM') || ' no se marcó como terminada y ya hay cliente dentro. Comprueba que el piso estaba limpio.', true);
    else
      insert into tareas_limpieza(fecha, apartamento, tipo, personas, nota, origen)
      values (h, r.apartamento, 'salida', coalesce(privado.pareja_con_menos(h, r.apartamento), '{}'),
              '⚠️ Pendiente del ' || to_char(r.fecha, 'DD/MM') || ': no se marcó como terminada. Si ya está limpio, pulsa Empiezo y Terminado y díselo a Recepción.', 'arrastre')
      returning id into v_id;
      insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
        upper(r.apartamento) || ': ⚠️ la limpieza del ' || to_char(r.fecha, 'DD/MM') || ' quedó sin terminar: pasada sola a hoy. Si ya está limpio, que lo marquen.', true);
    end if;
    n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'pasadas', n);
end $f$;

revoke all on function privado.relevo_sin_claude(), privado.limpiezas_sin_terminar(), privado.pellet_peticion() from public, anon, authenticated;

-- Copo 13/12: lo limpió Yudi el 14/12 (10:00–11:07, «Copo esta listo»); se deja apuntado donde y cuando pasó, para que no salga como sucio.
update public.tareas_limpieza set fecha = '2026-12-14', personas = '{yudi}', personas_manual = true,
       inicio = timestamptz '2026-12-14 10:00 Europe/Madrid', fin = timestamptz '2026-12-14 11:07 Europe/Madrid',
       nota = coalesce(nota, '') || ' · 15/12 Code: el 13/12 no se pudo (mantenimiento poniendo lámparas); lo limpió Yudi el 14/12 10:00–11:07 («Copo esta listo»), sin marcarlo en la app.'
 where id = 98 and fin is null and not exists (select 1 from public.tareas_limpieza where apartamento = 'Copo' and fecha = '2026-12-14');

select cron.schedule('relevo-sin-claude', '*/10 * * * *', 'select privado.relevo_sin_claude()');
select cron.schedule('limpiezas-sin-terminar', '5 6-20 * * *', 'select privado.limpiezas_sin_terminar()');
