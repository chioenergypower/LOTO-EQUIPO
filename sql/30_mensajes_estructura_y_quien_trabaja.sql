-- 30 · Mensajes: estructura para Claude recepción, aviso a los 15 min sin leer,
--      quién está trabajando (pestaña «Mensajes» de Recepción) y hora real de ICNEA.
-- APLICADO el 06/12/2026 (migración mensajes_estructura_y_quien_trabaja_20261206).
-- OK de Chio (06/12/2026, noche): «Para Claude cambia la estructura de la base, te doy mi OK, y pasa ya a real la versión».
--
-- QUÉ CAMBIA EN LA ESTRUCTURA (solo se AÑADE; no se borra ni se cambia nada de lo que había)
--   mensajes.responde_a       id del mensaje al que contesta (se rellena solo; puede quedar vacío)
--   mensajes.revisado_claude  cuándo lo ha revisado Claude recepción (aparte de «leido», que es de la persona)
--   equipo.canal_preferido    'app' o 'whatsapp' (por dónde lee de verdad esa persona)
--   vista privado.mensajes_equipo_para_claude
--   ajustes: mensajes_aviso_activo, mensajes_aviso_min, mensajes_aviso_desde
--   cron «mensajes-sin-leer-reloj» (cada 2 min)
--
-- CÓMO APAGAR EL AVISO:  update ajustes set valor = 'false' where clave = 'mensajes_aviso_activo';
-- Datos personales: ninguno de huéspedes. Solo equipo, piso, hora y texto del mensaje interno.

-- 1) Columnas nuevas -------------------------------------------------------------------------------------------
alter table public.mensajes add column if not exists responde_a bigint references public.mensajes(id) on delete set null;
alter table public.mensajes add column if not exists revisado_claude timestamptz;
alter table public.equipo   add column if not exists canal_preferido text not null default 'app';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'equipo_canal_preferido_chk') then
    alter table public.equipo add constraint equipo_canal_preferido_chk check (canal_preferido in ('app', 'whatsapp'));
  end if;
end $$;
create index if not exists mensajes_responde_a_idx on public.mensajes(responde_a) where responde_a is not null;
create index if not exists mensajes_sin_leer_idx on public.mensajes(ts) where leido is null;

-- Julieta no mira la app (lo dice Claude recepción) y la app de mantenimiento no tiene mensajes.
update public.equipo set canal_preferido = 'whatsapp' where id in ('julieta', 'jose_matador') and canal_preferido = 'app';

insert into public.ajustes(clave, valor) values
  ('mensajes_aviso_activo', 'true'::jsonb),
  ('mensajes_aviso_min', '15'::jsonb),
  ('mensajes_aviso_desde', to_jsonb(now()))
on conflict (clave) do nothing;

-- 2) Ayudas: quién es quién en «de» y «para» -----------------------------------------------------------------
-- En «de»/«para» conviven: el id de la persona ('yudi'), su nombre ('Santi'), 'recepcion', 'sistema', 'limpieza', 'Claude…'.
create or replace function privado.msj_persona(p text) returns text
language sql stable set search_path to 'public', 'privado' as $$
  select e.id from public.equipo e where e.id = lower(trim(p)) or lower(e.nombre) = lower(trim(p)) order by (e.id = lower(trim(p))) desc limit 1
$$;

create or replace function privado.msj_rol(p text) returns text
language sql stable set search_path to 'public', 'privado' as $$
  select case
    when p is null or trim(p) = '' then 'otro'
    when lower(trim(p)) in ('sistema', 'programa', 'claude_code') then 'sistema'
    when lower(p) like '%claude%' then 'claude'
    when lower(p) like 'recepci%' then 'recepcion'
    when lower(trim(p)) = 'limpieza' then 'limpieza'
    else coalesce((select e.rol from public.equipo e where e.id = privado.msj_persona(p)), 'otro')
  end
$$;

-- Cómo se le enseña a limpieza quién le escribe: «Santi · Recepción», «Recepción», «Aviso automático».
create or replace function privado.msj_firma(p text) returns text
language sql stable set search_path to 'public', 'privado' as $$
  select case privado.msj_rol(p)
    when 'sistema' then 'Aviso automático'
    when 'recepcion' then coalesce((select e.nombre || ' · Recepción' from public.equipo e where e.id = privado.msj_persona(p)), 'Recepción')
    when 'claude' then 'Recepción'
    else coalesce((select e.nombre from public.equipo e where e.id = privado.msj_persona(p)), 'Recepción')
  end
$$;

-- Palabras que hacen urgente un mensaje del equipo (lista de Claude recepción).
create or replace function privado.msj_urgente(p text) returns boolean
language sql immutable as $$
  select coalesce(p, '') ~* '(aver[ií]a|no funciona|rot[oa]s?\M|fuga|agua|\mluz\M|llave|cajet[ií]n|no puedo entrar|cliente dentro|cuna|radiador|termo|nevera)'
$$;

-- 3) Al enviar, se apunta solo a qué mensaje contesta -------------------------------------------------------
-- Limpieza → Recepción (la respuesta sigue yendo a 'recepcion': la ven Santi, Sete, Chio y Claude).
create or replace function public.mensaje(p_k text, p_apartamento text, p_texto text)
returns void language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare yo equipo; r bigint;
begin
  yo := _quien(p_k);
  if length(trim(coalesce(p_texto, ''))) = 0 then raise exception 'falta_texto'; end if;
  -- Contesta al último mensaje que le escribió Recepción en 24 h (primero, el del mismo piso).
  select m.id into r from mensajes m
   where m.para = yo.id and m.ts > now() - interval '24 hours' and privado.msj_rol(m.de) in ('recepcion', 'claude')
   order by ((m.apartamento = nullif(p_apartamento, '')) is true) desc, m.ts desc limit 1;
  insert into mensajes(de, para, apartamento, texto, responde_a) values (yo.id, 'recepcion', nullif(p_apartamento, ''), left(trim(p_texto), 1000), r);
end $function$;

-- Recepción → una persona (o todo limpieza).
create or replace function public.rec_mensaje(p_k text, p_para text, p_apartamento text, p_texto text)
returns void language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare yo equipo; r bigint;
begin
  yo := _rec(p_k);
  if p_para = 'limpieza' then
    insert into mensajes(de, para, apartamento, texto)
    select yo.nombre, e.id, nullif(p_apartamento, ''), p_texto from equipo e where e.activo and e.rol = 'limpieza';
  else
    -- Contesta a lo último que esa persona escribió a Recepción en 24 h (primero, lo del mismo piso).
    select m.id into r from mensajes m
     where privado.msj_persona(m.de) = p_para and privado.msj_rol(m.para) = 'recepcion' and m.ts > now() - interval '24 hours'
     order by ((m.apartamento = nullif(p_apartamento, '')) is true) desc, m.ts desc limit 1;
    insert into mensajes(de, para, apartamento, texto, responde_a) values (yo.nombre, p_para, nullif(p_apartamento, ''), p_texto, r);
  end if;
end $function$;

-- 4) Vista para Claude recepción ------------------------------------------------------------------------------
-- Mensajes entre personas en los que participa limpieza o mantenimiento. No salen los avisos automáticos.
create or replace view privado.mensajes_equipo_para_claude as
select m.id, m.ts, m.de, m.para, m.apartamento, m.texto, m.responde_a, m.leido, m.revisado_claude,
       m.urgente,
       privado.msj_rol(m.de)   as de_rol,
       privado.msj_rol(m.para) as para_rol,
       (select e.canal_preferido from public.equipo e where e.id = privado.msj_persona(m.para)) as canal_para,
       privado.msj_urgente(m.texto) as palabra_urgente,
       case when m.leido is null then round(extract(epoch from now() - m.ts) / 60)::int end as minutos_sin_leer
  from public.mensajes m
 where privado.msj_rol(m.de) <> 'sistema'
   and lower(coalesce(m.para, '')) <> 'claude'
   and (privado.msj_rol(m.de) in ('limpieza', 'mantenimiento') or privado.msj_rol(m.para) in ('limpieza', 'mantenimiento'));
revoke all on privado.mensajes_equipo_para_claude from public, anon, authenticated;

-- Claude marca lo que ya ha revisado (no toca «leido»).
create or replace function privado.mensajes_revisar(p_ids bigint[]) returns integer
language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare n integer;
begin
  update public.mensajes set revisado_claude = now() where id = any(p_ids) and revisado_claude is null;
  get diagnostics n = row_count;
  return n;
end $function$;
revoke all on function privado.mensajes_revisar(bigint[]) from public, anon, authenticated;

-- 5) Aviso a Claude: mensaje del equipo sin leer a los 15 min ------------------------------------------------
-- Escribe en «mensajes» con de='sistema', para='claude', urgente=true y responde_a = el mensaje sin leer.
-- · Recepción → limpieza: «leido» vacío (la persona no ha abierto su pestaña de mensajes).
-- · Limpieza/mantenimiento → Recepción: «leido» y «revisado_claude» vacíos y nadie le ha contestado después.
-- · De 8:00 a 21:00; fuera de ese horario solo si lleva una palabra urgente.
-- · Un solo aviso por mensaje. No avisa de pruebas ni de los «cambios de última hora» (tienen su propio aviso).
create or replace function privado.mensajes_sin_leer_reloj() returns integer
language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare n integer := 0; v_min integer; v_desde timestamptz; v_hora integer;
begin
  if privado._aj('mensajes_aviso_activo', 'false') <> 'true' then return 0; end if;
  v_min := greatest(5, coalesce(nullif(privado._aj('mensajes_aviso_min', '15'), '')::integer, 15));
  begin v_desde := privado._aj('mensajes_aviso_desde', null)::timestamptz; exception when others then v_desde := null; end;
  v_desde := coalesce(v_desde, now() - interval '12 hours');
  v_hora := extract(hour from now() at time zone 'Europe/Madrid');

  with c as (
    select m.*, privado.msj_rol(m.de) as dr, privado.msj_rol(m.para) as pr,
           privado.msj_persona(m.de) as dp, privado.msj_persona(m.para) as pp,
           privado.msj_urgente(m.texto) as urg
      from public.mensajes m
     where m.leido is null and not m.urgente
       and m.ts < now() - make_interval(mins => v_min)
       and m.ts > greatest(now() - interval '12 hours', v_desde)
       and m.texto !~* '(prueba|🧪)'
  ), s as (
    select c.*,
           case when c.dr in ('recepcion', 'claude') and c.pr in ('limpieza', 'mantenimiento') and c.pp is not null then 'a_equipo'
                when c.dr in ('limpieza', 'mantenimiento') and c.pr = 'recepcion' and c.revisado_claude is null
                     and not exists (select 1 from public.mensajes r where r.ts > c.ts and privado.msj_persona(r.para) = c.dp
                                       and privado.msj_rol(r.de) in ('recepcion', 'claude')) then 'a_recepcion' end as sentido
      from c
  ), ins as (
    insert into public.mensajes(de, para, apartamento, texto, urgente, responde_a)
    select 'sistema', 'claude', s.apartamento,
           case s.sentido
             when 'a_equipo' then '⏰ ' || (select e.nombre from public.equipo e where e.id = s.pp) || ' lleva '
                  || round(extract(epoch from now() - s.ts) / 60)::int || ' min sin leer el mensaje de ' || privado.msj_firma(s.de)
                  || coalesce(' (' || s.apartamento || ')', '') || ': «' || left(s.texto, 160) || '»'
                  || case when (select e.canal_preferido from public.equipo e where e.id = s.pp) = 'whatsapp' then ' · Lee por WhatsApp, no por la app.' else '' end
                  || case when exists (select 1 from public.jornadas j where j.persona = s.pp and j.fecha = _hoy() and j.fin is null) then ' · Está trabajando ahora.' else ' · Ahora no tiene la jornada en marcha.' end
             else '⏰ Mensaje de ' || privado.msj_firma(s.de) || ' a Recepción sin atender desde hace '
                  || round(extract(epoch from now() - s.ts) / 60)::int || ' min' || coalesce(' (' || s.apartamento || ')', '') || ': «' || left(s.texto, 160) || '»'
           end || case when s.urg then ' · 🔴 Lleva palabra urgente.' else '' end,
           true, s.id
      from s
     where s.sentido is not null
       and (s.urg or v_hora between 8 and 20)
       and not exists (select 1 from public.mensajes a where a.responde_a = s.id and a.de = 'sistema' and a.para = 'claude')
    returning 1
  )
  select count(*) into n from ins;
  return n;
end $function$;
revoke all on function privado.mensajes_sin_leer_reloj() from public, anon, authenticated;

do $$ begin
  if exists (select 1 from cron.job where jobname = 'mensajes-sin-leer-reloj') then perform cron.unschedule('mensajes-sin-leer-reloj'); end if;
  perform cron.schedule('mensajes-sin-leer-reloj', '*/2 * * * *', 'select privado.mensajes_sin_leer_reloj();');
end $$;

-- 6) Recepción · pestaña «Mensajes»: quién está trabajando hoy y desde cuándo -------------------------------
-- Añade a rec_mensajes: «trabajo» (jornada de hoy de limpieza y mantenimiento), «canal» de cada persona y «responde_a».
-- Mantenimiento cuenta como «trabajando» solo si tiene un parte EMPEZADO HOY (un parte viejo sin cerrar no cuenta).
create or replace function public.rec_mensajes(p_k text, p_dias integer default 3)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare yo equipo; d integer := greatest(1, least(coalesce(p_dias, 3), 14)); tel jsonb := '{}'::jsonb; h date := _hoy();
begin
  yo := _rec(p_k);
  begin
    select contenido::jsonb into tel from privado.reglas_proyecto where clave = 'EQUIPO-TELEFONOS';
  exception when others then tel := '{}'::jsonb;
  end;
  if tel is null or jsonb_typeof(tel) <> 'object' then tel := '{}'::jsonb; end if;
  return jsonb_build_object(
    'yo', jsonb_build_object('id', yo.id, 'nombre', yo.nombre),
    'ahora', now(), 'dias', d,
    'equipo', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'nombre', e.nombre, 'rol', e.rol, 'lider', e.lider, 'telefono', tel ->> e.id,
          'canal', e.canal_preferido) order by e.rol, e.nombre)
        from equipo e where e.activo and e.id <> yo.id), '[]'::jsonb),
    'trabajo', coalesce((select jsonb_agg(x.j order by x.ini nulls last, x.nombre) from (
        select e.nombre, coalesce(j.inicio, pa.inicio) as ini,
               jsonb_build_object('id', e.id, 'nombre', e.nombre, 'rol', e.rol,
                 'inicio', j.inicio, 'fin', j.fin,
                 'pausa', (select jsonb_build_object('desde', p.inicio, 'motivo', p.motivo) from privado.jornada_pausas p
                            where p.persona = e.id and p.fecha = h and p.fin is null order by p.inicio desc limit 1),
                 'piso', (select t.apartamento from tareas_limpieza t
                           where t.fecha = h and e.id = any(t.personas) and t.inicio is not null and t.fin is null
                             and t.origen is distinct from 'prueba' order by t.inicio desc limit 1),
                 'pisos', tt.total, 'hechos', tt.hechos,
                 'parte', case when pa.id is not null then jsonb_build_object('apartamento', pa.apartamento, 'desde', pa.inicio) end) as j
          from equipo e
          left join jornadas j on j.persona = e.id and j.fecha = h
          left join lateral (select count(*) as total, count(*) filter (where t.fin is not null) as hechos from tareas_limpieza t
                              where t.fecha = h and e.id = any(t.personas) and t.origen is distinct from 'prueba') tt on true
          left join lateral (select p.id, p.apartamento, p.inicio from partes p
                              where p.asignado = e.id and p.estado = 'en_curso' and (p.inicio at time zone 'Europe/Madrid')::date = h
                              order by p.inicio desc limit 1) pa on true
         where e.activo and e.rol in ('limpieza', 'mantenimiento')
           and (j.persona is not null or tt.total > 0 or pa.id is not null)) x), '[]'::jsonb),
    'mensajes', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'ts', m.ts, 'de', m.de, 'para', m.para, 'apartamento', m.apartamento,
          'texto', m.texto, 'leido', m.leido, 'urgente', m.urgente, 'responde_a', m.responde_a) order by m.ts, m.id)
        from (select * from mensajes where ts > now() - make_interval(days => d) and lower(coalesce(para, '')) <> 'claude' order by ts desc limit 500) m), '[]'::jsonb));
end $function$;

-- 7) Retoques pequeños en dos funciones grandes (se cambia solo la línea que hace falta) -------------------
-- a) Limpieza (mi_dia): cada mensaje dice quién lo escribe («de»).
do $$ declare d text; n text;
begin
  select pg_get_functiondef('public.mi_dia(text)'::regprocedure) into d;
  if position($q$'de', privado.msj_firma(m.de)$q$ in d) = 0 then
    n := replace(d, $q$'mio', m.de = yo.id, 'apartamento'$q$, $q$'mio', m.de = yo.id, 'de', privado.msj_firma(m.de), 'apartamento'$q$);
    if n = d then raise exception 'mi_dia: no encuentro la línea de los mensajes'; end if;
    execute n;
  end if;
end $$;

-- b) Recepción (rec_panel): «ICNEA sincronizado» enseña la última vez que el programa habló con ICNEA
--    (antes enseñaba la última vez que CAMBIÓ una reserva, y parecía que llevaba una hora sin actualizar);
--    y los avisos internos para Claude no ocupan sitio en la lista de mensajes del equipo.
do $$ declare d text; n text;
begin
  select pg_get_functiondef('public.rec_panel(text, date)'::regprocedure) into d;
  n := d;
  if position('privado.icnea_sync_runs' in n) = 0 then
    n := replace(n, $q$'ultima_sync', (select max(actualizado) from estancias)$q$,
                    $q$'ultima_sync', greatest((select max(actualizado) from estancias), (select max(s.fin) from privado.icnea_sync_runs s where s.ok))$q$);
    if n = d then raise exception 'rec_panel: no encuentro ultima_sync'; end if;
  end if;
  if position($q$lower(coalesce(m.para, '')) <> 'claude'$q$ in n) = 0 then
    d := n;
    n := replace(n, $q$from mensajes m where m.ts > now() - interval '3 days' order by$q$,
                    $q$from mensajes m where m.ts > now() - interval '3 days' and lower(coalesce(m.para, '')) <> 'claude' order by$q$);
    if n = d then raise exception 'rec_panel: no encuentro la lista de mensajes'; end if;
  end if;
  execute n;
end $$;
