-- 170 · Foto obligatoria al empezar y al acabar la jornada (Chio 17/12/2026)
-- Limpieza y Mantenimiento: al pulsar Empezar / Terminar / Me voy, foto del sitio (cuartillo, garaje, basura…)
-- hecha EN ESE MOMENTO con la cámara, con la ubicación del móvil (GPS) si la da.
-- Se registra todo: cuándo se abrió la cámara, si se dio atrás, fotos viejas, fotos repetidas, lejos del trabajo, sin GPS.
-- Lo raro se avisa a Recepción (Santi) al momento. Solo añade cosas: no cambia ni borra nada de lo que había.

insert into ajustes(clave, valor) values
  ('jornada_foto', 'false'::jsonb),  -- se enciende al publicar las apps
  ('jornada_foto_desde', to_jsonb(now())),
  ('jornada_foto_zona', '{"lat":37.0955,"lon":-3.3975,"radio_m":3000,"nombre":"Pradollano"}'::jsonb)
on conflict (clave) do nothing;

create table if not exists privado.jornada_fichajes (
  id bigserial primary key,
  persona text not null,
  fecha date not null,
  momento text not null check (momento in ('inicio', 'fin')),
  evento text not null check (evento in ('foto', 'abierto', 'cancelado', 'error')),
  ts timestamptz not null default now(),
  foto text,
  md5 text,
  huella text,
  foto_hecha timestamptz,
  lat double precision,
  lon double precision,
  precision_m double precision,
  gps text,
  distancia_m integer,
  detalle jsonb not null default '{}'::jsonb
);
create index if not exists jornada_fichajes_persona_fecha on privado.jornada_fichajes (persona, fecha);
create index if not exists jornada_fichajes_md5 on privado.jornada_fichajes (md5) where md5 is not null;
alter table privado.jornada_fichajes enable row level security;

-- distancia en metros entre dos puntos
create or replace function privado._metros(a_lat double precision, a_lon double precision, b_lat double precision, b_lon double precision)
returns integer language sql immutable as $$
  select round(2 * 6371000 * asin(sqrt(
    power(sin(radians(b_lat - a_lat) / 2), 2) +
    cos(radians(a_lat)) * cos(radians(b_lat)) * power(sin(radians(b_lon - a_lon) / 2), 2))))::integer
$$;

-- diferencia entre dos huellas de foto (64 bits en hexadecimal): 0 = iguales
create or replace function privado._huella_dif(a text, b text)
returns integer language sql immutable as $$
  select case when a ~ '^[0-9a-f]{16}$' and b ~ '^[0-9a-f]{16}$'
    then bit_count(('x' || a)::bit(64) # ('x' || b)::bit(64))::integer end
$$;

create or replace function privado._fj_aviso(p_clave text, p_persona text, p_texto text)
returns void language plpgsql security definer set search_path to 'public', 'privado' as $$
declare n int;
begin
  insert into privado.avisos(tipo, clave, fecha, texto, atendido, atendido_por, detalle)
  values ('jornada_foto', p_clave, _hoy(), p_texto, now(), 'auto', jsonb_build_object('persona', p_persona))
  on conflict (clave) do nothing;
  get diagnostics n = row_count;
  if n > 0 then
    insert into mensajes(de, para, texto, urgente) values ('sistema', 'recepcion', p_texto, true);
  end if;
end $$;

-- ¿Está encendido y qué foto le falta hoy a esta persona?
create or replace function public.jornada_foto_estado(p_k text)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $$
declare yo equipo; h date := _hoy(); j jornadas;
begin
  yo := _quien(p_k);
  select * into j from jornadas where persona = yo.id and fecha = h;
  return jsonb_build_object(
    'activo', privado._aj('jornada_foto', 'false') = 'true' and yo.rol in ('limpieza', 'mantenimiento'),
    'nombre', yo.nombre,
    'inicio', j.inicio, 'fin', j.fin,
    'foto_inicio', exists (select 1 from privado.jornada_fichajes f where f.persona = yo.id and f.fecha = h and f.momento = 'inicio' and f.evento = 'foto'),
    'foto_fin', exists (select 1 from privado.jornada_fichajes f where f.persona = yo.id and f.fecha = h and f.momento = 'fin' and f.evento = 'foto'
                         and (j.inicio is null or f.ts >= j.inicio)));
end $$;

-- Apunta lo que pasa en la pantalla de la foto: abierta, «Volver», error, foto vieja…
create or replace function public.jornada_fichaje_evento(p_k text, p_momento text, p_evento text, p_detalle jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path to 'public', 'privado' as $$
declare yo equipo; h date := _hoy(); n int; mot text := coalesce(p_detalle ->> 'motivo', '');
begin
  yo := _quien(p_k);
  if p_momento not in ('inicio', 'fin') or p_evento not in ('abierto', 'cancelado', 'error') then raise exception 'no_valido'; end if;
  select count(*) into n from privado.jornada_fichajes where persona = yo.id and fecha = h;
  if n > 300 then return; end if;
  insert into privado.jornada_fichajes(persona, fecha, momento, evento, detalle)
  values (yo.id, h, p_momento, p_evento, coalesce(p_detalle, '{}'::jsonb));
  if p_evento = 'error' and mot = 'foto_vieja' then
    perform privado._fj_aviso('fj_vieja:' || yo.id || ':' || h || ':' || p_momento, yo.id,
      '📸 ' || yo.nombre || ' ha intentado ' || case when p_momento = 'inicio' then 'EMPEZAR' else 'TERMINAR' end
      || ' la jornada con una foto que NO es de ahora (hecha hace ' || coalesce(p_detalle ->> 'min', '?') || ' min). La app no se la ha aceptado.');
  end if;
end $$;

-- Guarda la foto (y el GPS) y, si p_hacer, empieza o termina la jornada.
create or replace function public.jornada_fichar(p_k text, p_momento text, p_datos text,
  p_huella text default null, p_foto_hecha timestamptz default null,
  p_lat double precision default null, p_lon double precision default null, p_prec double precision default null,
  p_gps text default null, p_hacer boolean default true)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $$
declare yo equipo; h date := _hoy(); z jsonb; dist int; m text; rep bigint; casi bigint; rep_quien text; casi_quien text;
  raros text[] := '{}'; nid bigint; hm text := privado._hm(now()); que text; det jsonb := '{}'::jsonb; vieja int;
begin
  yo := _quien(p_k);
  if p_momento not in ('inicio', 'fin') then raise exception 'no_valido'; end if;
  if p_datos is null or p_datos !~ '^data:image/(jpeg|png|webp);base64,' then raise exception 'foto_no_valida'; end if;
  if length(p_datos) > 1500000 then raise exception 'foto_muy_grande'; end if;
  m := md5(p_datos);
  que := case when p_momento = 'inicio' then 'EMPEZAR' else 'TERMINAR' end;
  select coalesce(valor, '{}'::jsonb) into z from ajustes where clave = 'jornada_foto_zona';
  if p_lat is not null and p_lon is not null and z ? 'lat' then
    dist := privado._metros((z ->> 'lat')::float8, (z ->> 'lon')::float8, p_lat, p_lon);
  end if;
  -- misma foto exacta (de cualquiera) o casi idéntica a una suya de los últimos 60 días
  select f.id, e.nombre into rep, rep_quien from privado.jornada_fichajes f left join equipo e on e.id = f.persona
   where f.md5 = m order by f.id desc limit 1;
  if rep is null and p_huella ~ '^[0-9a-f]{16}$' then
    select f.id, e.nombre into casi, casi_quien from privado.jornada_fichajes f left join equipo e on e.id = f.persona
     where f.evento = 'foto' and f.huella is not null and f.fecha > h - 60 and f.fecha < h
       and privado._huella_dif(f.huella, p_huella) <= 2
     order by f.id desc limit 1;
  end if;
  if rep is not null then det := det || jsonb_build_object('repetida_de', rep);
    raros := raros || ('la foto es EXACTAMENTE la misma que una anterior' || case when rep_quien is distinct from yo.nombre then ' de ' || coalesce(rep_quien, '?') else '' end); end if;
  if casi is not null then det := det || jsonb_build_object('casi_igual_a', casi);
    raros := raros || ('la foto es casi idéntica a una de otro día' || case when casi_quien is distinct from yo.nombre then ' (de ' || coalesce(casi_quien, '?') || ')' else '' end || ': mírala'); end if;
  if dist is not null and dist > coalesce((z ->> 'radio_m')::int, 3000) then
    raros := raros || ('el móvil dice que está a ' || round(dist / 1000.0, 1) || ' km de ' || coalesce(z ->> 'nombre', 'la zona de trabajo')); end if;
  if coalesce(p_gps, '') = 'denegado' then raros := raros || 'no ha dejado que la app vea su ubicación (GPS)'::text; end if;
  if p_foto_hecha is not null then
    vieja := floor(extract(epoch from (now() - p_foto_hecha)) / 60);
    if vieja > 10 then det := det || jsonb_build_object('foto_hace_min', vieja); raros := raros || ('la foto se hizo hace ' || vieja || ' min'); end if;
  end if;
  insert into privado.jornada_fichajes(persona, fecha, momento, evento, foto, md5, huella, foto_hecha, lat, lon, precision_m, gps, distancia_m, detalle)
  values (yo.id, h, p_momento, 'foto', p_datos, m, case when p_huella ~ '^[0-9a-f]{16}$' then p_huella end, p_foto_hecha,
          p_lat, p_lon, p_prec, nullif(p_gps, ''), dist, det)
  returning id into nid;
  if p_hacer then
    perform public.jornada(p_k, case when p_momento = 'inicio' then 'empezar' else 'terminar' end);
  end if;
  if cardinality(raros) > 0 then
    perform privado._fj_aviso('fj_raro:' || nid, yo.id,
      '📸 ' || yo.nombre || ' · ' || que || ' jornada a las ' || hm || ': ' || array_to_string(raros, '; ') || '. Míralo en Recepción › Equipo › 📸 Fichajes.');
  end if;
  return jsonb_build_object('ok', true, 'id', nid, 'raro', cardinality(raros) > 0);
end $$;

-- Vigía (cada 5 min): jornadas empezadas o cerradas sin su foto.
create or replace function privado.jornada_fichajes_vigia()
returns void language plpgsql security definer set search_path to 'public', 'privado' as $$
declare h date := _hoy(); desde timestamptz; r record; nc int; fo timestamptz;
begin
  if privado._aj('jornada_foto', 'false') <> 'true' then return; end if;
  desde := coalesce(nullif(privado._aj('jornada_foto_desde', ''), '')::timestamptz, now());
  for r in select j.*, e.nombre from jornadas j join equipo e on e.id = j.persona
            where j.fecha = h and e.rol in ('limpieza', 'mantenimiento') loop
    -- inicio sin foto (10 min de margen)
    if r.inicio is not null and r.inicio >= desde and r.inicio < now() - interval '10 minutes' then
      select min(f.ts) into fo from privado.jornada_fichajes f where f.persona = r.persona and f.fecha = h and f.momento = 'inicio' and f.evento = 'foto';
      if fo is null or fo > r.inicio + interval '10 minutes' then
        select count(*) into nc from privado.jornada_fichajes f where f.persona = r.persona and f.fecha = h and f.momento = 'inicio' and f.evento = 'cancelado';
        perform privado._fj_aviso('fj_sin_inicio:' || r.persona || ':' || h, r.persona,
          '📸 ' || r.nombre || ' tiene la jornada EMPEZADA desde las ' || privado._hm(r.inicio) || ' y '
          || case when fo is null then 'NO ha mandado la foto de dónde está.' else 'la foto llegó tarde, a las ' || privado._hm(fo) || '.' end
          || case when nc > 0 then ' Abrió la cámara y le dio a «Volver» ' || nc || ' vez/veces.' else '' end
          || ' (Puede que la jornada se encendiera sola al empezar un piso.)');
      end if;
    end if;
    -- fin sin foto
    if r.fin is not null and r.fin >= desde and r.fin < now() - interval '10 minutes' then
      select max(f.ts) into fo from privado.jornada_fichajes f where f.persona = r.persona and f.fecha = h and f.momento = 'fin' and f.evento = 'foto'
                                                                  and f.ts >= coalesce(r.inicio, r.fin - interval '1 day');
      if fo is null or fo > r.fin + interval '10 minutes' or fo < r.fin - interval '30 minutes' then
        perform privado._fj_aviso('fj_sin_fin:' || r.persona || ':' || h, r.persona,
          '📸 ' || r.nombre || ' tiene la jornada CERRADA a las ' || privado._hm(r.fin) || ' sin foto de dónde acabó'
          || case when fo is not null then ' (la foto es de las ' || privado._hm(fo) || ')' else '' end
          || '. Puede que se cerrara sola al terminar su compañero.');
      end if;
    end if;
  end loop;
end $$;

-- Recepción: fichajes del día (sin las fotos, que se piden una a una)
create or replace function public.rec_fichajes(p_k text, p_fecha date default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $$
declare yo equipo; d date;
begin
  yo := _rec(p_k); d := coalesce(p_fecha, _hoy());
  return jsonb_build_object('fecha', d, 'activo', privado._aj('jornada_foto', 'false') = 'true',
    'zona', (select valor from ajustes where clave = 'jornada_foto_zona'),
    'personas', coalesce((select jsonb_agg(x.j order by x.ini nulls last, x.nombre) from (
      select e.nombre, j.inicio as ini, jsonb_build_object('id', e.id, 'nombre', e.nombre, 'inicio', j.inicio, 'fin', j.fin,
        'eventos', coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'momento', f.momento, 'evento', f.evento, 'ts', f.ts,
              'foto', f.foto is not null, 'distancia_m', f.distancia_m, 'gps', f.gps, 'precision_m', round(f.precision_m),
              'lat', f.lat, 'lon', f.lon, 'detalle', f.detalle) order by f.ts)
            from privado.jornada_fichajes f where f.persona = e.id and f.fecha = d), '[]'::jsonb)) as j
      from equipo e left join jornadas j on j.persona = e.id and j.fecha = d
      where e.rol in ('limpieza', 'mantenimiento')
        and (j.persona is not null or exists (select 1 from privado.jornada_fichajes f where f.persona = e.id and f.fecha = d))) x), '[]'::jsonb));
end $$;

create or replace function public.rec_fichaje_foto(p_k text, p_id bigint)
returns text language plpgsql security definer set search_path to 'public', 'privado' as $$
declare yo equipo;
begin
  yo := _rec(p_k);
  return (select foto from privado.jornada_fichajes where id = p_id);
end $$;

revoke all on function public.jornada_foto_estado(text), public.jornada_fichaje_evento(text, text, text, jsonb),
  public.jornada_fichar(text, text, text, text, timestamptz, double precision, double precision, double precision, text, boolean),
  public.rec_fichajes(text, date), public.rec_fichaje_foto(text, bigint) from public;
grant execute on function public.jornada_foto_estado(text), public.jornada_fichaje_evento(text, text, text, jsonb),
  public.jornada_fichar(text, text, text, text, timestamptz, double precision, double precision, double precision, text, boolean),
  public.rec_fichajes(text, date), public.rec_fichaje_foto(text, bigint) to anon, authenticated;
revoke all on function privado.jornada_fichajes_vigia(), privado._fj_aviso(text, text, text) from public, anon, authenticated;

select cron.schedule('jornada-foto-vigia', '*/5 * * * *', 'select privado.jornada_fichajes_vigia()');

-- 170b (aplicado 17/12 ~16:35): jornada_foto_estado da foto_inicio = true a las jornadas empezadas antes de jornada_foto_desde
-- (para que no pidan foto de inicio las que ya estaban en marcha al encenderlo). Encendido: jornada_foto = true, desde = 17/12 16:34.
