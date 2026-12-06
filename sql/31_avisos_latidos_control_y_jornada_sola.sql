-- 31 · Avisos automáticos, latidos, panel «Control», resumen del mes, jornada que empieza sola,
--      parejas a la par y cajetín en todos los partes de José Luis.
--
-- OK de Chio (06/12/2026, por voz): «Sí, ponle el código de cajetín en todos», «si le da a empezar un piso,
-- que automáticamente empiece también su jornada», «con que una lo pulse ya se cierra en ambos»,
-- «si no utiliza la aplicación, que se le envíe un mensaje… y también a su compañero», «que todas esas horas…
-- se recojan en administración, para a final de mes sacar todo», «Sí, hazlo lo que te pide Claude»
-- (pedido PARA-CODE-AVISOS-AUTOMATICOS-Y-PANEL: tablas privado.avisos y privado.latidos).
--
-- Solo AÑADE. No borra ni cambia datos. Tablas nuevas: privado.latidos, privado.avisos.
-- La migración deja los dos interruptores APAGADOS; se encienden después de los ensayos:
--   update ajustes set valor = 'true' where clave in ('avisos_activo', 'jornada_sola');   update ajustes set valor = to_jsonb(now()) where clave = 'avisos_desde';
-- Apagar: update ajustes set valor = 'false' where clave = 'avisos_activo';   (avisos)
--         update ajustes set valor = 'false' where clave = 'jornada_sola';    (jornada que empieza sola)

-- ───────────────────────── 1. Tablas ─────────────────────────
create table if not exists privado.latidos (
  tarea      text primary key,
  ultima_vez timestamptz not null default now(),
  estado     text not null default 'ok',
  detalle    jsonb,
  cada_min   integer
);
alter table privado.latidos enable row level security;
revoke all on privado.latidos from public, anon, authenticated;
comment on table privado.latidos is 'Última vez que corrió cada tarea programada (las escribe Claude recepción con privado.latido), sesiones (sesion:…) y uso de las apps (app:<app>:<persona>).';

create table if not exists privado.avisos (
  id           bigint generated always as identity primary key,
  ts           timestamptz not null default now(),
  tipo         text not null,
  clave        text not null unique,
  apartamento  text,
  fecha        date,
  para         text[] not null default '{}',
  texto        text not null,
  escalar_en   timestamptz,
  escalado     timestamptz,
  atendido     timestamptz,
  atendido_por text,
  detalle      jsonb not null default '{}'::jsonb
);
create index if not exists avisos_ts_idx on privado.avisos (ts desc);
create index if not exists avisos_abiertos_idx on privado.avisos (escalar_en) where atendido is null;
alter table privado.avisos enable row level security;
revoke all on privado.avisos from public, anon, authenticated;
comment on table privado.avisos is 'Avisos automáticos de la base (uno por «clave»). Sin datos de huéspedes: solo piso, fecha y texto.';

insert into public.ajustes(clave, valor) values
  ('avisos_activo', 'false'::jsonb),
  ('avisos_desde', to_jsonb(now())),
  ('sin_app_min', '20'::jsonb),
  ('latido_rojo_min', '40'::jsonb),
  ('jornada_sola', 'false'::jsonb)
on conflict (clave) do nothing;

-- ───────────────────────── 2. Latidos ─────────────────────────
-- Claude recepción: select privado.latido('correo-reservas', 'ok', '{"nota":"3 correos"}', 30);
create or replace function privado.latido(p_tarea text, p_estado text default 'ok', p_detalle jsonb default null, p_cada_min integer default null)
 returns void language sql security definer set search_path to 'public', 'privado'
as $function$
  insert into privado.latidos as l (tarea, ultima_vez, estado, detalle, cada_min)
  values (p_tarea, now(), coalesce(nullif(p_estado, ''), 'ok'), p_detalle, p_cada_min)
  on conflict (tarea) do update set ultima_vez = now(), estado = excluded.estado, detalle = excluded.detalle,
         cada_min = coalesce(excluded.cada_min, l.cada_min);
$function$;

-- Uso de las apps: una fila por persona y app; «dia», «primera» (primera vez de hoy) y «cargas».
create or replace function privado.app_latido(p_persona text, p_app text)
 returns void language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare h date := _hoy();
begin
  insert into privado.latidos as l (tarea, ultima_vez, estado, detalle)
  values ('app:' || p_app || ':' || p_persona, now(), 'ok', jsonb_build_object('dia', h, 'primera', now(), 'cargas', 1))
  on conflict (tarea) do update set ultima_vez = now(),
         detalle = case when l.detalle ->> 'dia' = h::text
                        then jsonb_set(l.detalle, '{cargas}', to_jsonb(coalesce((l.detalle ->> 'cargas')::int, 0) + 1))
                        else jsonb_build_object('dia', h, 'primera', now(), 'cargas', 1) end
   where l.ultima_vez < now() - interval '50 seconds' or l.detalle ->> 'dia' is distinct from h::text;
exception when others then null;  -- nunca romper una app por apuntar esto
end $function$;

revoke all on function privado.latido(text, text, jsonb, integer), privado.app_latido(text, text) from public, anon, authenticated;

-- Las tres apps apuntan su uso al cargar (se retoca la definición, no se reescribe).
do $do$
declare r record; d text; n text; s text;
begin
  for r in select * from (values
      ('public.mi_dia(text)',     'yo := _quien(p_k);', 'limpieza'),
      ('public.mis_partes(text)', 'yo := _quien(p_k);', 'mantenimiento'),
      ('public.rec_panel(text,date)', 'yo := _rec(p_k);', 'recepcion')) v(fn, ancla, app) loop
    d := pg_get_functiondef(r.fn::regprocedure);
    if position('privado.app_latido' in d) > 0 then continue; end if;
    if (length(d) - length(replace(d, r.ancla, ''))) / length(r.ancla) <> 1 then raise exception 'ancla_no_unica %', r.fn; end if;
    n := replace(d, r.ancla, r.ancla || ' perform privado.app_latido(yo.id, ''' || r.app || ''');');
    execute n;
  end loop;
end $do$;

-- ───────────────────────── 3. Jornada que empieza sola y parejas a la par ─────────────────────────
create or replace function privado.jornada_asegurar(p_persona text, p_inicio timestamptz default null, p_por text default null, p_apartamento text default null)
 returns boolean language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare h date := _hoy(); n int; nom text; quien text;
begin
  if privado._aj('jornada_sola', 'false') <> 'true' then return false; end if;
  insert into jornadas(persona, fecha, inicio)
  select e.id, h, least(coalesce(p_inicio, now()), now()) from equipo e
   where e.id = p_persona and e.activo and e.rol in ('limpieza', 'mantenimiento')
  on conflict do nothing;
  get diagnostics n = row_count;
  if n = 0 then return false; end if;   -- ya tenía jornada hoy (abierta o cerrada): no se toca
  select nombre into nom from equipo where id = p_persona;
  select nombre into quien from equipo where id = p_por;
  insert into privado.avisos(tipo, clave, apartamento, fecha, texto, atendido, atendido_por, detalle)
  values ('jornada_sola', 'jornada_sola:' || p_persona || ':' || h, p_apartamento, h,
          nom || ': jornada empezada sola ' || case when p_por is null or p_por = p_persona then 'al empezar un piso o un parte'
                                                   else 'porque ' || coalesce(quien, p_por) || ' empezó el piso que comparten' end || '.',
          now(), 'auto', jsonb_build_object('persona', p_persona, 'por', coalesce(p_por, p_persona)))
  on conflict (clave) do nothing;
  return true;
exception when others then return false;  -- nunca impedir empezar un piso por esto
end $function$;
revoke all on function privado.jornada_asegurar(text, timestamptz, text, text) from public, anon, authenticated;

create or replace function public.tarea(p_k text, p_id bigint, p_accion text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare yo equipo; t tareas_limpieza; ini timestamptz;
begin
  yo := _quien(p_k);
  select * into t from tareas_limpieza where id = p_id and fecha = _hoy()
     and (yo.id = any(personas) or yo.id = any(solo_camas));
  if not found then raise exception 'tarea_no_asignada'; end if;
  if p_accion = 'empezar' then update tareas_limpieza set inicio = coalesce(inicio, now()) where id = p_id;
  elsif p_accion = 'terminar' then update tareas_limpieza set fin = now(), inicio = coalesce(inicio, now()),
           activado = case when tipo = 'activar' then coalesce(activado, now()) else activado end,
           activado_por = case when tipo = 'activar' then coalesce(activado_por, yo.id) else activado_por end where id = p_id;
  elsif p_accion = 'reiniciar' then update tareas_limpieza set inicio = null, fin = null,
           activado = case when tipo = 'activar' then null else activado end,
           activado_por = case when tipo = 'activar' then null else activado_por end where id = p_id;
  elsif p_accion = 'camas' then update tareas_limpieza set camas_hechas = true where id = p_id;
  else raise exception 'accion_no_valida'; end if;
  -- Empezar (o terminar) un piso pone en marcha la jornada de quien pulsa y la de su pareja en ese piso.
  -- Si ya tenían jornada hoy (abierta o cerrada) no se toca.
  if p_accion in ('empezar', 'terminar') and t.origen is distinct from 'prueba' and privado._aj('jornada_sola', 'false') = 'true' then
    ini := coalesce(t.inicio, now());
    perform privado.jornada_asegurar(yo.id, ini, yo.id, t.apartamento);
    if yo.id = any(t.personas) then
      perform privado.jornada_asegurar(x, ini, yo.id, t.apartamento) from unnest(t.personas) x where x <> yo.id;
    end if;
  end if;
end $function$;

create or replace function public.jornada(p_k text, p_accion text)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare yo equipo; h date := _hoy();
begin
  yo := _quien(p_k);
  if p_accion = 'empezar' then
    insert into jornadas(persona, fecha) values (yo.id, h) on conflict do nothing;
  elsif p_accion = 'terminar' then
    update jornadas set fin = now() where persona = yo.id and fecha = h and fin is null;
    -- A la par: si su pareja de hoy no ha abierto la app y ya no le queda ningún piso, su jornada se cierra a la vez.
    if found and privado._aj('jornada_sola', 'false') = 'true' then
      update jornadas j set fin = now()
       where j.fecha = h and j.fin is null and j.persona <> yo.id
         and exists (select 1 from tareas_limpieza t where t.fecha = h and yo.id = any(t.personas) and j.persona = any(t.personas)
                       and t.origen is distinct from 'prueba')
         and not exists (select 1 from tareas_limpieza t where t.fecha = h and j.persona = any(t.personas) and t.fin is null
                           and t.origen is distinct from 'prueba' and t.tipo in ('salida', 'salida-entrada'))
         and not exists (select 1 from privado.latidos l where l.tarea = 'app:limpieza:' || j.persona and l.detalle ->> 'dia' = h::text);
    end if;
  else raise exception 'accion_no_valida'; end if;
end $function$;

-- «Voy» (José Luis) y «Empezar» un parte (mantenimiento) también ponen en marcha la jornada.
-- José Luis ve cómo entrar (cajetín, código, acceso) en TODOS los pisos con parte abierto, sin pulsar «Voy».
do $do$
declare d text; n text;
begin
  d := pg_get_functiondef('public.mant_responder(text,bigint,text,text)'::regprocedure);
  if position('jornada_asegurar' in d) = 0 then
    n := replace(d, $q$if p_accion = 'voy' then$q$, $q$if p_accion = 'voy' then
    perform privado.jornada_asegurar(yo.id, now(), yo.id, p.apartamento);$q$);
    if n = d then raise exception 'mant_responder_sin_cambio'; end if;
    execute n;
  end if;
  d := pg_get_functiondef('public.parte_empezar(text,bigint)'::regprocedure);
  if position('jornada_asegurar' in d) = 0 then
    n := replace(d, $q$perform _puede_mant(yo);$q$, $q$perform _puede_mant(yo);
  perform privado.jornada_asegurar(yo.id, now(), yo.id, (select apartamento from partes where id = p_id));$q$);
    if n = d then raise exception 'parte_empezar_sin_cambio'; end if;
    execute n;
  end if;
  d := pg_get_functiondef('public.mant_partes(text)'::regprocedure);
  if position('case when v.mio then a.cajetin end' in d) > 0 then
    n := replace(d, $q$'cajetin', case when v.mio then a.cajetin end, 'codigo', case when v.mio then a.codigo end,$q$,
                    $q$'cajetin', a.cajetin, 'codigo', a.codigo,$q$);
    n := replace(n, $q$'acceso', case when v.mio then a.acceso end, 'acceso_edificio', case when v.mio then e.acceso end)$q$,
                    $q$'acceso', a.acceso, 'acceso_edificio', e.acceso)$q$);
    if position('v.mio then' in n) > 0 then raise exception 'mant_partes_sin_cambio'; end if;
    execute n;
  end if;
end $do$;

-- ───────────────────────── 4. Avisos automáticos ─────────────────────────
-- El reloj admite una hora de ensayo: select privado.avisos_reloj('2026-12-07 16:40+01');  (sin nada = ahora)
create or replace function privado.aviso_crear(p_tipo text, p_clave text, p_texto text, p_apartamento text default null, p_fecha date default null,
    p_para text[] default '{}', p_escalar_min integer default null, p_detalle jsonb default '{}'::jsonb, p_texto_claude text default null)
 returns bigint language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare nid bigint; d text;
begin
  if p_texto ~* '(prueba|🧪)' or coalesce(p_apartamento, '') ~* '(prueba|🧪)' then return null; end if;  -- las pruebas no avisan
  insert into privado.avisos(tipo, clave, apartamento, fecha, para, texto, escalar_en, detalle)
  values (p_tipo, p_clave, p_apartamento, p_fecha, coalesce(p_para, '{}'), p_texto,
          case when p_escalar_min is not null then now() + make_interval(mins => greatest(p_escalar_min, 1)) end, coalesce(p_detalle, '{}'::jsonb))
  on conflict (clave) do nothing returning id into nid;
  if nid is null then return null; end if;   -- ya estaba avisado
  foreach d in array coalesce(p_para, '{}') loop
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', d, p_apartamento, p_texto, true);
  end loop;
  insert into mensajes(de, para, apartamento, texto, urgente)
  values ('sistema', 'claude', p_apartamento, '🔔 [' || p_tipo || '] ' || coalesce(p_texto_claude, p_texto), true);
  return nid;
end $function$;

create or replace function privado.aviso_atender(p_id bigint, p_por text default 'claude')
 returns boolean language sql security definer set search_path to 'public', 'privado'
as $function$
  with u as (update privado.avisos set atendido = now(), atendido_por = coalesce(nullif(p_por, ''), 'claude')
              where id = p_id and atendido is null returning 1)
  select exists (select 1 from u);
$function$;

create or replace function privado.avisos_reloj(p_ahora timestamptz default null)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare ahora timestamptz := coalesce(p_ahora, now()); h date := (coalesce(p_ahora, now()) at time zone 'Europe/Madrid')::date;
        hl time := (coalesce(p_ahora, now()) at time zone 'Europe/Madrid')::time;
        desde timestamptz; sinapp int; r record; nid bigint; nuevos int := 0; esc int := 0; err text := '';
        min10 int; comp text[]; nombres text;
begin
  if privado._aj('avisos_activo', 'false') <> 'true' then return jsonb_build_object('activo', false); end if;
  desde := coalesce(nullif(privado._aj('avisos_desde', ''), '')::timestamptz, ahora);
  sinapp := coalesce(nullif(privado._aj('sin_app_min', ''), '')::int, 20);
  -- De madrugada no se escala a los 10 min: se espera a las 8:10.
  min10 := case when hl < time '08:00' then greatest(10, (extract(epoch from (time '08:10' - hl)) / 60)::int) else 10 end;

  -- 1) Reserva nueva que entra HOY.
  begin
    for r in select distinct on (c.apartamento) c.apartamento from privado.icnea_cambios c
              where c.accion = 'estancia_nueva' and c.fecha = h and c.ts > greatest(desde, ahora - interval '3 hours')
                and exists (select 1 from estancias s where s.apartamento = c.apartamento and s.llegada = h and s.llegado is null)
              order by c.apartamento loop
      nid := privado.aviso_crear('entra_hoy', 'entra_hoy:' || r.apartamento || ':' || h,
             upper(r.apartamento) || ': 🔔 Reserva NUEVA que entra HOY. Hay que preparar y activar el piso ya.',
             r.apartamento, h, array['recepcion'], min10);
      if nid is not null then nuevos := nuevos + 1; end if;
    end loop;
  exception when others then err := err || ' entra_hoy:' || sqlerrm; end;

  -- 2) Reserva nueva para MAÑANA que entra después de las 20:00.
  begin
    for r in select distinct on (c.apartamento) c.apartamento from privado.icnea_cambios c
              where c.accion = 'estancia_nueva' and c.fecha = h + 1 and c.ts > greatest(desde, ahora - interval '3 hours')
                and (c.ts at time zone 'Europe/Madrid')::time >= time '20:00'
                and exists (select 1 from estancias s where s.apartamento = c.apartamento and s.llegada = h + 1)
              order by c.apartamento loop
      nid := privado.aviso_crear('manana_tarde', 'manana_tarde:' || r.apartamento || ':' || (h + 1),
             upper(r.apartamento) || ': 🔔 Reserva nueva para MAÑANA (ha entrado después de las 20:00). Revisad la limpieza y la activación de mañana.',
             r.apartamento, h + 1, array['recepcion'], null);
      if nid is not null then nuevos := nuevos + 1; end if;
    end loop;
  exception when others then err := err || ' manana_tarde:' || sqlerrm; end;

  -- 3) Cancelación de una entrada de hoy o de mañana → recepción, quien tenga ese piso y Claude.
  begin
    for r in select distinct on (c.apartamento, c.fecha) c.apartamento, c.fecha from privado.icnea_cambios c
              where c.accion = 'estancia_quitada' and c.fecha in (h, h + 1) and c.ts > greatest(desde, ahora - interval '3 hours')
                and not exists (select 1 from estancias s where s.apartamento = c.apartamento and s.llegada = c.fecha)
              order by c.apartamento, c.fecha loop
      select coalesce(array_agg(distinct p.x), '{}') into comp
        from tareas_limpieza t cross join lateral unnest(t.personas) p(x) join equipo e on e.id = p.x and e.rol = 'limpieza' and e.activo
       where t.apartamento = r.apartamento and t.fecha = r.fecha and t.fin is null and t.origen is distinct from 'prueba';
      nid := privado.aviso_crear('cancelada', 'cancelada:' || r.apartamento || ':' || r.fecha,
             upper(r.apartamento) || ': ❌ Ya no entra nadie ' || case when r.fecha = h then 'HOY' else 'MAÑANA' end
             || ': la reserva se ha cancelado o ha cambiado de fechas. Mirad la app: la tarea de ese piso puede haber cambiado.',
             r.apartamento, r.fecha, array['recepcion'] || comp, null);
      if nid is not null then nuevos := nuevos + 1; end if;
    end loop;
  exception when others then err := err || ' cancelada:' || sqlerrm; end;

  -- 4) Salida-entrada en rojo (no se llega a tiempo). Al equipo ya le avisa el refuerzo: aquí, a Claude y al panel.
  begin
    for r in select v.nombre, p.x as apartamento from privado.riesgo_tiempo_hoy v cross join lateral unnest(v.no_llega) p(x) where v.estado = 'rojo' loop
      nid := privado.aviso_crear('riesgo', 'riesgo:' || r.apartamento || ':' || h,
             upper(r.apartamento) || ': 🔴 Salida-entrada en riesgo: ' || r.nombre || ' no llega a tiempo a este piso.', r.apartamento, h, '{}', null);
      if nid is not null then nuevos := nuevos + 1; end if;
    end loop;
  exception when others then err := err || ' riesgo:' || sqlerrm; end;

  -- 5) Piso que entra hoy y a las 16:30 sigue sin activar (a las 17:00 → Chio).
  begin
    if hl >= time '16:30' then
      for r in select s.apartamento from estancias s
                where s.llegada = h and s.llegado is null
                  and not exists (select 1 from tareas_limpieza t where t.apartamento = s.apartamento and t.fecha = h and t.activado is not null)
                group by s.apartamento loop
        nid := privado.aviso_crear('sin_activar', 'sin_activar:' || r.apartamento || ':' || h,
               upper(r.apartamento) || ': ⚠️ Entra HOY y a las 16:30 sigue sin activar.', r.apartamento, h, array['recepcion'],
               greatest(5, (extract(epoch from (time '17:00' - hl)) / 60)::int));
        if nid is not null then nuevos := nuevos + 1; end if;
      end loop;
    end if;
  exception when others then err := err || ' sin_activar:' || sqlerrm; end;

  -- 6) Reserva hecha desde Recepción con error o sin crear en ICNEA (a los 30 min → Chio).
  begin
    for r in select q.id, q.apartamento, q.llegada, (q.error is not null) as con_error from privado.rec_reservas q
              where q.creado > greatest(desde, ahora - interval '3 days') and q.creado < ahora - interval '3 minutes'
                and coalesce(q.estado, '') not in ('anulada', 'cancelar', 'cancelando')
                and (q.error is not null or q.icnea_id is null) loop
      nid := privado.aviso_crear('reserva_error', 'reserva_error:' || r.id,
             upper(r.apartamento) || ': ⚠️ La reserva hecha desde Recepción (entrada ' || to_char(r.llegada, 'DD/MM') || ') '
             || case when r.con_error then 'ha dado ERROR en ICNEA' else 'sigue SIN crearse en ICNEA' end || '. Hay que revisarla en ICNEA.',
             r.apartamento, r.llegada, array['recepcion'], 30, jsonb_build_object('rec_reserva', r.id));
      if nid is not null then nuevos := nuevos + 1; end if;
    end loop;
  exception when others then err := err || ' reserva_error:' || sqlerrm; end;

  -- 7) Alguien de limpieza no usa su app: su pareja ya ha empezado un piso (o son las 12:30 y nadie ha empezado) y ella no la ha abierto hoy.
  --    → mensaje a su pareja en la app + aviso a Claude para que le escriba por WhatsApp.
  begin
    if hl between time '08:00' and time '20:00' and h > (desde at time zone 'Europe/Madrid')::date then
      for r in select e.id, e.nombre,
                      (select min(t.inicio) from tareas_limpieza t where t.fecha = h and e.id = any(t.personas) and t.origen is distinct from 'prueba') as ini
                 from equipo e
                where e.activo and e.rol = 'limpieza'
                  and exists (select 1 from tareas_limpieza t where t.fecha = h and e.id = any(t.personas) and t.fin is null
                                and t.origen is distinct from 'prueba' and t.tipo in ('salida', 'salida-entrada'))
                  and not exists (select 1 from privado.latidos l where l.tarea = 'app:limpieza:' || e.id and l.detalle ->> 'dia' = h::text) loop
        continue when not ((r.ini is not null and r.ini < ahora - make_interval(mins => sinapp)) or (r.ini is null and hl >= time '12:30'));
        select coalesce(array_agg(distinct p.x), '{}'), string_agg(distinct q.nombre, ' y ') into comp, nombres
          from tareas_limpieza t cross join lateral unnest(t.personas) p(x) join equipo q on q.id = p.x and q.rol = 'limpieza' and q.activo
         where t.fecha = h and r.id = any(t.personas) and p.x <> r.id and t.origen is distinct from 'prueba';
        nid := privado.aviso_crear('sin_app', 'sin_app:' || r.id || ':' || h,
               r.nombre || ' no está usando su aplicación hoy: no empieza ni termina los pisos ni marca nada. Es necesario que cada persona lo marque en su móvil. Díselo, por favor.',
               null, h, coalesce(comp, '{}'), null, jsonb_build_object('persona', r.id),
               r.nombre || ' no ha abierto hoy su app de limpieza'
               || case when r.ini is not null then ' y su piso ya está empezado desde las ' || to_char(r.ini at time zone 'Europe/Madrid', 'HH24:MI')
                       else ' y a las 12:30 no ha empezado ningún piso' end
               || case when nombres is not null then ' (va con ' || nombres || ', que ya tiene el aviso en su app)' else '' end
               || '. Chio pide escribirle por WhatsApp para que use la app.');
        if nid is not null then nuevos := nuevos + 1; end if;
      end loop;
    end if;
  exception when others then err := err || ' sin_app:' || sqlerrm; end;

  -- 8) Lo que se ha resuelto solo.
  begin
    update privado.avisos a set atendido = ahora, atendido_por = 'auto'
     where a.atendido is null and a.ts > ahora - interval '3 days' and (
       (a.tipo in ('entra_hoy', 'sin_activar') and (
            exists (select 1 from tareas_limpieza t where t.apartamento = a.apartamento and t.fecha = a.fecha
                      and (t.activado is not null or (a.tipo = 'entra_hoy' and t.inicio is not null and t.tipo <> 'activar')))
         or exists (select 1 from estancias s where s.apartamento = a.apartamento and s.llegada = a.fecha and s.llegado is not null)
         or not exists (select 1 from estancias s where s.apartamento = a.apartamento and s.llegada = a.fecha)))
       or (a.tipo = 'reserva_error' and exists (select 1 from privado.rec_reservas q where q.id = (a.detalle ->> 'rec_reserva')::bigint
                                                  and ((q.error is null and q.icnea_id is not null) or q.estado = 'anulada')))
       or (a.tipo = 'sin_app' and exists (select 1 from privado.latidos l where l.tarea = 'app:limpieza:' || (a.detalle ->> 'persona')
                                            and l.detalle ->> 'dia' = a.fecha::text)));
    -- Informativos y caducados: se cierran al pasar el día.
    update privado.avisos a set atendido = ahora, atendido_por = 'caducado'
     where a.atendido is null and ((a.escalar_en is null and coalesce(a.fecha, (a.ts at time zone 'Europe/Madrid')::date) < h)
                                or coalesce(a.fecha, (a.ts at time zone 'Europe/Madrid')::date) < h - 1);
  exception when others then err := err || ' atendidos:' || sqlerrm; end;

  -- 9) Sin resolver a su hora → Chio. La base no puede llamar a su móvil: se lo pide a Claude y a Recepción.
  begin
    for r in select * from privado.avisos a where a.atendido is null and a.escalado is null and a.escalar_en is not null and a.escalar_en <= ahora loop
      update privado.avisos set escalado = ahora where id = r.id;
      insert into mensajes(de, para, apartamento, texto, urgente) values
        ('sistema', 'claude', r.apartamento, '🚨 AVISAR A CHIO · ' || r.texto || ' Lleva ' || round(extract(epoch from (ahora - r.ts)) / 60) || ' min sin resolver.', true),
        ('sistema', 'recepcion', r.apartamento, r.texto || ' Sigue sin resolver: hay que avisar a Chio.', true);
      esc := esc + 1;
    end loop;
  exception when others then err := err || ' escalar:' || sqlerrm; end;

  perform privado.latido('reloj:avisos', case when err = '' then 'ok' else 'error' end,
                         jsonb_build_object('nuevos', nuevos, 'escalados', esc) || case when err = '' then '{}'::jsonb else jsonb_build_object('error', left(err, 500)) end, 1);
  return jsonb_build_object('activo', true, 'nuevos', nuevos, 'escalados', esc, 'error', nullif(err, ''));
end $function$;

revoke all on function privado.aviso_crear(text, text, text, text, date, text[], integer, jsonb, text), privado.aviso_atender(bigint, text), privado.avisos_reloj(timestamptz)
  from public, anon, authenticated;

-- ───────────────────────── 5. Resumen del mes (administración) ─────────────────────────
create or replace function privado.resumen_mes(p_mes date)
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado'
as $function$
declare d1 date := date_trunc('month', p_mes)::date; d2 date := (date_trunc('month', p_mes) + interval '1 month')::date;
        h date := _hoy(); tope date; tar numeric; pm numeric;
begin
  tope := least(d2, h + 1);
  tar := coalesce(nullif(privado._aj('tarifa_limpieza', ''), '')::numeric, 9);
  pm := coalesce(nullif(privado._aj('pago_mantenimiento', ''), '')::numeric, 15);
  return jsonb_build_object('mes', to_char(d1, 'YYYY-MM'), 'hasta', tope - 1, 'tarifa_limpieza', tar, 'pago_mantenimiento', pm,
    -- Limpieza: minutos como en «Horas» (jornada cerrada = reloj; si no, lo previsto de sus pisos).
    'limpieza', (select coalesce(jsonb_agg(x.j order by x.nombre), '[]') from (
        select e.nombre, jsonb_build_object('id', e.id, 'nombre', e.nombre, 'minutos', mh.m,
                 'horas', round(mh.m / 60.0, 2), 'euros', round(mh.m / 60.0 * tar, 2),
                 'dias_reloj', (select count(*) from jornadas j where j.persona = e.id and j.fecha >= d1 and j.fecha < tope and j.fin is not null),
                 'dias_sin_cerrar', (select count(*) from jornadas j where j.persona = e.id and j.fecha >= d1 and j.fecha < least(tope, h) and j.fin is null),
                 'pisos', (select count(*) from tareas_limpieza t where e.id = any(t.personas) and t.fecha >= d1 and t.fecha < tope
                             and t.tipo in ('salida', 'salida-entrada') and t.fin is not null and t.origen is distinct from 'prueba')) as j
          from equipo e cross join lateral (select case when tope > d1 then privado._minutos_hechos(e.id, d1, tope) else 0 end as m) mh
         where e.rol = 'limpieza' and (e.activo or mh.m > 0)) x),
    -- Mantenimiento (José): jornadas cerradas del mes.
    'mantenimiento', (select coalesce(jsonb_agg(x.j order by x.nombre), '[]') from (
        select e.nombre, jsonb_build_object('id', e.id, 'nombre', e.nombre,
                 'dias', count(j.fecha) filter (where j.fin is not null),
                 'dias_sin_cerrar', count(j.fecha) filter (where j.fin is null and j.fecha < h),
                 'minutos', coalesce(round(sum(extract(epoch from (j.fin - j.inicio)) / 60) filter (where j.fin is not null)), 0),
                 'euros', coalesce(round((sum(extract(epoch from (j.fin - j.inicio)) / 3600) filter (where j.fin is not null))::numeric * pm, 2), 0)) as j
          from equipo e left join jornadas j on j.persona = e.id and j.fecha >= d1 and j.fecha < tope
         where e.rol = 'mantenimiento' and e.activo group by e.id, e.nombre) x),
    -- Partes terminados en el mes, por quien los hizo.
    'partes', (select coalesce(jsonb_agg(x.j order by x.nombre), '[]') from (
        select coalesce(e.nombre, 'Sin asignar') as nombre, jsonb_build_object('nombre', coalesce(e.nombre, 'Sin asignar'), 'trabajos', count(*),
                 'minutos', coalesce(round(sum(p.minutos)), 0), 'mano_obra', coalesce(sum(p.coste_mano_obra), 0),
                 'materiales', coalesce(sum(p.coste_materiales), 0), 'total', coalesce(sum(p.total), 0)) as j
          from partes p left join equipo e on e.id = p.asignado
         where p.estado = 'terminado' and (p.cerrado at time zone 'Europe/Madrid')::date >= d1 and (p.cerrado at time zone 'Europe/Madrid')::date < d2
         group by e.nombre) x),
    -- Lo que se carga a cada propietario por mantenimiento (partes terminados del mes que se cobran).
    'cargos', (select coalesce(jsonb_agg(jsonb_build_object('apartamento', x.apartamento, 'trabajos', x.n, 'total', x.total) order by x.apartamento), '[]') from (
        select p.apartamento, count(*) as n, coalesce(sum(p.total), 0) as total from partes p
         where p.estado = 'terminado' and coalesce(p.cargo_propietario, false)
           and (p.cerrado at time zone 'Europe/Madrid')::date >= d1 and (p.cerrado at time zone 'Europe/Madrid')::date < d2
         group by p.apartamento) x),
    'reposiciones', (select coalesce(jsonb_agg((to_jsonb(r) - 'foto_roto' - 'foto_nuevo') order by r.creado), '[]') from reposiciones r
                      where (r.creado at time zone 'Europe/Madrid')::date >= d1 and (r.creado at time zone 'Europe/Madrid')::date < d2),
    'reposiciones_total', (select coalesce(sum(r.precio), 0) from reposiciones r
                      where (r.creado at time zone 'Europe/Madrid')::date >= d1 and (r.creado at time zone 'Europe/Madrid')::date < d2),
    'material', (select coalesce(jsonb_agg(to_jsonb(m) order by m.creado), '[]') from material m
                      where (m.creado at time zone 'Europe/Madrid')::date >= d1 and (m.creado at time zone 'Europe/Madrid')::date < d2),
    'danos', (select coalesce(jsonb_agg(jsonb_build_object('creado', x.creado, 'apartamento', x.apartamento, 'descripcion', x.descripcion,
                                                          'persona', x.persona, 'atendido', x.atendido) order by x.creado), '[]') from danos x
                      where (x.creado at time zone 'Europe/Madrid')::date >= d1 and (x.creado at time zone 'Europe/Madrid')::date < d2));
end $function$;
revoke all on function privado.resumen_mes(date) from public, anon, authenticated;

-- ───────────────────────── 6. Panel «🛡️ Control» (solo Chio) ─────────────────────────
create or replace function public.rec_control(p_k text, p_mes text default null)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare yo equipo; h date := _hoy(); ahora timestamptz := now(); m date;
        rojo int := coalesce(nullif(privado._aj('latido_rojo_min', ''), '')::int, 40);
        ini timestamptz := (_hoy()::timestamp at time zone 'Europe/Madrid');
begin
  yo := _rec(p_k);
  if yo.id <> 'chio' then raise exception 'solo_chio' using errcode = 'P0001'; end if;
  m := case when coalesce(p_mes, '') ~ '^\d{4}-\d{2}$' then to_date(p_mes || '-01', 'YYYY-MM-DD') else date_trunc('month', h)::date end;
  return jsonb_build_object('ahora', ahora, 'hoy', h, 'avisos_activo', privado._aj('avisos_activo', 'false') = 'true',
    -- Tareas programadas de Claude recepción (las escribe con privado.latido).
    'tareas', (select coalesce(jsonb_agg(jsonb_build_object('tarea', l.tarea, 'ultima', l.ultima_vez, 'estado', l.estado, 'detalle', l.detalle,
                  'cada_min', l.cada_min, 'min', round(extract(epoch from (ahora - l.ultima_vez)) / 60),
                  'proxima', case when l.cada_min is not null then l.ultima_vez + make_interval(mins => l.cada_min) end,
                  'rojo', lower(l.estado) <> 'ok' or ahora - l.ultima_vez > make_interval(mins => case when l.cada_min is null then rojo
                                                                                   else greatest(l.cada_min + 10, (l.cada_min * 1.5)::int) end))
                order by l.tarea), '[]')
                from privado.latidos l where l.tarea not like 'app:%' and l.tarea not like 'sesion:%' and l.tarea not like 'reloj:%'),
    'sesiones', (select coalesce(jsonb_agg(jsonb_build_object('nombre', substr(l.tarea, 8), 'ultima', l.ultima_vez, 'estado', l.estado, 'detalle', l.detalle,
                  'rojo', lower(l.estado) <> 'ok') order by l.tarea), '[]') from privado.latidos l where l.tarea like 'sesion:%'),
    -- Relojes de la base (los de Code).
    'relojes', (select coalesce(jsonb_agg(jsonb_build_object('nombre', j.jobname, 'cada', j.schedule, 'activo', j.active, 'ultima', d.start_time,
                  'ok', coalesce(d.status, '') in ('succeeded', 'running'), 'rojo', not j.active or coalesce(d.status, '') not in ('succeeded', 'running')) order by j.jobname), '[]')
                from cron.job j left join (select distinct on (x.jobid) x.jobid, x.status, x.start_time from cron.job_run_details x
                                            where x.start_time > ahora - interval '2 hours' order by x.jobid, x.start_time desc) d on d.jobid = j.jobid),
    'avisos', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'ts', a.ts, 'tipo', a.tipo, 'apartamento', a.apartamento, 'texto', a.texto,
                  'para', a.para, 'atendido', a.atendido, 'atendido_por', a.atendido_por, 'escalado', a.escalado, 'escalar_en', a.escalar_en,
                  'min', case when a.atendido is not null then round(extract(epoch from (a.atendido - a.ts)) / 60) end) order by a.ts desc), '[]')
                from privado.avisos a where a.tipo <> 'jornada_sola' and (a.ts >= ini or a.atendido is null)),
    'jornadas_solas', (select coalesce(jsonb_agg(jsonb_build_object('ts', a.ts, 'texto', a.texto) order by a.ts), '[]')
                from privado.avisos a where a.tipo = 'jornada_sola' and a.fecha = h),
    'hoy_resumen', jsonb_build_object(
       'llegadas', (select count(distinct s.apartamento) from estancias s where s.llegada = h),
       'activados', (select count(distinct s.apartamento) from estancias s where s.llegada = h
                       and exists (select 1 from tareas_limpieza t where t.apartamento = s.apartamento and t.fecha = h and t.activado is not null)),
       'sin_activar', (select coalesce(jsonb_agg(distinct s.apartamento), '[]') from estancias s where s.llegada = h and s.llegado is null
                       and not exists (select 1 from tareas_limpieza t where t.apartamento = s.apartamento and t.fecha = h and t.activado is not null)),
       'partes_urgentes', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'apartamento', p.apartamento, 'estado', p.estado,
                              'asignado', (select e.nombre from equipo e where e.id = p.asignado)) order by p.creado), '[]')
                             from partes p where p.urgente and p.estado <> 'terminado'),
       'sin_leer_equipo', (select count(*) from mensajes x join equipo e on e.id = x.para and e.rol in ('limpieza', 'mantenimiento')
                            where x.leido is null and x.ts >= ini and x.de <> 'sistema'),
       'sin_leer_recepcion', (select count(*) from mensajes x where x.para = 'recepcion' and x.leido is null and x.ts >= ini and x.de <> 'sistema'),
       'trabajando', (select count(*) from jornadas j where j.fecha = h and j.fin is null)),
    -- Quién ha abierto hoy su app.
    'apps', (select coalesce(jsonb_agg(jsonb_build_object('nombre', e.nombre, 'rol', e.rol,
                  'primera', case when l.detalle ->> 'dia' = h::text then l.detalle ->> 'primera' end,
                  'ultima', case when l.detalle ->> 'dia' = h::text then l.ultima_vez end,
                  'ultima_vez', l.ultima_vez,
                  'pisos', (select count(*) from tareas_limpieza t where t.fecha = h and e.id = any(t.personas) and t.origen is distinct from 'prueba'))
                order by e.rol, e.nombre), '[]')
               from equipo e left join privado.latidos l on l.tarea = 'app:' || e.rol || ':' || e.id
              where e.activo and e.id <> 'chio'),
    'mes', privado.resumen_mes(m));
end $function$;

-- ───────────────────────── 7. Reloj ─────────────────────────
do $do$
begin
  perform cron.unschedule('avisos-reloj') where exists (select 1 from cron.job where jobname = 'avisos-reloj');
  perform cron.schedule('avisos-reloj', '* * * * *', 'select privado.avisos_reloj();');
end $do$;

-- ───────────────────────── 8. Mantenimiento: 15 min de preparar ─────────────────────────
-- La jornada de José que empieza sola al empezar un parte cuenta 15 min antes (preparar herramientas),
-- como ya hacía su app cuando no pulsaba «Comienzo jornada».
do $do$
declare d text; n text;
begin
  d := pg_get_functiondef('public.parte_empezar(text,bigint)'::regprocedure);
  if position('interval ''15 minutes''' in d) = 0 then
    n := replace(d, $q$perform privado.jornada_asegurar(yo.id, now(), yo.id, (select apartamento from partes where id = p_id));$q$,
                    $q$perform privado.jornada_asegurar(yo.id, case when yo.rol = 'mantenimiento' then now() - interval '15 minutes' else now() end, yo.id, (select apartamento from partes where id = p_id));$q$);
    if n = d then raise exception 'parte_empezar_sin_cambio'; end if;
    execute n;
  end if;
end $do$;

-- APLICADO el 06/12/2026 en cuatro migraciones: avisos_latidos_jornada_sola_20261206_a, _b, _c y _d.
-- Encendido después de los ensayos (06/12/2026 20:07):
--   update ajustes set valor = 'true' where clave in ('avisos_activo', 'jornada_sola');
--   update ajustes set valor = to_jsonb(now()) where clave = 'avisos_desde';

-- ───────────────────────── 9. «✔ Ya está visto» de la pestaña Control (solo Chio) ─────────────────────────
-- Migración avisos_latidos_jornada_sola_20261206_e.
create or replace function public.rec_aviso_atender(p_k text, p_id bigint)
 returns boolean language plpgsql security definer set search_path to 'public'
as $function$
declare yo equipo;
begin
  yo := _rec(p_k);
  if yo.id <> 'chio' then raise exception 'solo_chio' using errcode = 'P0001'; end if;
  return privado.aviso_atender(p_id, yo.nombre);
end $function$;
