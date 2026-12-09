-- 81 · «Mi práctica»: app personal de su dueño (práctica espiritual diaria, calendario, cuentas, libros y maestro).
-- Pedido el 09/12/2026. Todo vive en tablas privado.pra_* (sin acceso anónimo); la app entra con
-- un dispositivo emparejado por código de 6 cifras (el secreto no sale del móvil) y solo llama a funciones public.pra_*.
-- Para apagarlo: select cron.unschedule('pra-reloj'); y update privado.pra_dispositivos set quitado = now();

create table if not exists privado.pra_personas (
  id text primary key, nombre text not null, creado timestamptz not null default now(),
  avisos boolean not null default true, resumen_hora time default '21:30');
create table if not exists privado.pra_dispositivos (
  hash text primary key, codigo text, persona text references privado.pra_personas(id),
  creado timestamptz not null default now(), autorizado timestamptz, visto timestamptz, quitado timestamptz);
create table if not exists privado.pra_bloques (
  persona text not null references privado.pra_personas(id), id text not null, nombre text not null,
  plano text not null check (plano in ('mental', 'emocional', 'fisico')),
  unidad text not null default 'min' check (unidad in ('min', 'rep', 'veces')),
  hora time, orden int not null, grupo text, primary key (persona, id));
create table if not exists privado.pra_ejercicios (
  id bigint generated always as identity primary key, persona text not null, bloque text not null,
  nombre text not null, como text, unidad text not null check (unidad in ('min', 'rep', 'veces')),
  objetivo numeric, hora time, orden int not null default 0, activo boolean not null default true,
  creado timestamptz not null default now(),
  foreign key (persona, bloque) references privado.pra_bloques(persona, id));
create index if not exists pra_ejercicios_persona on privado.pra_ejercicios(persona, bloque);
create table if not exists privado.pra_registro (
  persona text not null, dia date not null, ejercicio bigint not null references privado.pra_ejercicios(id),
  cantidad numeric not null default 0, hecho boolean not null default false, nota text,
  ts timestamptz not null default now(), primary key (persona, dia, ejercicio));
create index if not exists pra_registro_ej on privado.pra_registro(ejercicio, dia);
create table if not exists privado.pra_dias (
  persona text not null, dia date not null, nota text, ts timestamptz not null default now(), primary key (persona, dia));
create table if not exists privado.pra_agenda (
  id bigint generated always as identity primary key, persona text not null references privado.pra_personas(id),
  cal text not null check (cal in ('mio', 'maestro')), titulo text not null, detalle text,
  dia date not null, hasta date, hora time, lugar text, enlace text, origen text not null default 'yo',
  hecho timestamptz, borrado timestamptz, creado timestamptz not null default now());
create index if not exists pra_agenda_dia on privado.pra_agenda(persona, dia);
create table if not exists privado.pra_libros (
  id bigint generated always as identity primary key, persona text not null references privado.pra_personas(id),
  titulo text not null, autor text, estado text not null default 'leyendo' check (estado in ('leyendo', 'pendiente', 'leido')),
  nota text, creado timestamptz not null default now(), borrado timestamptz);
create table if not exists privado.pra_apuntes (
  id bigint generated always as identity primary key, persona text not null references privado.pra_personas(id),
  libro bigint references privado.pra_libros(id), dia date not null, pagina text,
  plano text check (plano in ('mental', 'emocional', 'fisico')), texto text not null,
  ts timestamptz not null default now(), borrado timestamptz);
create table if not exists privado.pra_preguntas (
  id bigint generated always as identity primary key, persona text not null references privado.pra_personas(id),
  ts timestamptz not null default now(), libro bigint references privado.pra_libros(id), texto text not null,
  respuesta text, fuentes jsonb, respondido timestamptz, visto timestamptz);
create table if not exists privado.pra_textos (
  persona text not null references privado.pra_personas(id), clave text not null, contenido jsonb not null,
  actualizado timestamptz not null default now(), primary key (persona, clave));
create table if not exists privado.pra_avisados (
  persona text not null, dia date not null, clave text not null, ts timestamptz not null default now(),
  primary key (persona, dia, clave));

do $r$
declare t text;
begin
  foreach t in array array['pra_personas','pra_dispositivos','pra_bloques','pra_ejercicios','pra_registro','pra_dias','pra_agenda',
                           'pra_libros','pra_apuntes','pra_preguntas','pra_textos','pra_avisados'] loop
    execute format('alter table privado.%I enable row level security', t);
    execute format('revoke all on privado.%I from anon, authenticated', t);
  end loop;
end $r$;

-- Datos de partida (la persona, sus bloques y sus primeros ejercicios): se cargaron aparte y no van en este
-- repositorio, que es público. La copia completa está en la carpeta privada de SQL aplicados.

-- Ayudas
create or replace function privado.pra_num(t text) returns numeric language sql immutable as
$f$ select case when t ~ '^\s*[0-9]{1,6}([.,][0-9]{1,2})?\s*$' then replace(btrim(t), ',', '.')::numeric end $f$;
create or replace function privado.pra_hora(t text) returns time language sql immutable as
$f$ select case when t ~ '^\s*([01]?[0-9]|2[0-3]):[0-5][0-9]' then substring(btrim(t) from '^[0-9]{1,2}:[0-9]{2}')::time end $f$;
create or replace function privado.pra_fecha(t text) returns date language plpgsql immutable as
$f$ begin if t ~ '^\d{4}-\d{2}-\d{2}$' then return t::date; end if; return null; exception when others then return null; end $f$;
create or replace function privado.pra_txt(t text, n int) returns text language sql immutable as
$f$ select nullif(btrim(left(coalesce(t, ''), n)), '') $f$;
create or replace function privado.pra_cita_json(a privado.pra_agenda) returns jsonb language sql stable as
$f$ select jsonb_build_object('id', a.id, 'cal', a.cal, 'titulo', a.titulo, 'detalle', a.detalle, 'dia', a.dia, 'hasta', a.hasta,
     'hora', to_char(a.hora, 'HH24:MI'), 'lugar', a.lugar, 'enlace', a.enlace, 'origen', a.origen, 'hecho', a.hecho is not null) $f$;

create or replace function public._pra(p_k text) returns text
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare v text;
begin
  if length(coalesce(p_k, '')) between 32 and 100 then
    select d.persona into v from privado.pra_dispositivos d
     where d.hash = encode(sha256(convert_to(p_k, 'UTF8')), 'hex') and d.autorizado is not null and d.quitado is null;
  end if;
  if v is null then raise exception 'sin_acceso' using errcode = 'P0001'; end if;
  return v;
end $f$;

-- Emparejar un móvil: la app enseña un código de 6 cifras; Code lo autoriza con privado.pra_autorizar cuando su dueño lo escribe.
create or replace function public.pra_pedir(p_codigo text, p_secreto text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_h text;
begin
  if p_codigo is null or p_codigo !~ '^[0-9]{6}$' or length(coalesce(p_secreto, '')) not between 32 and 100 then
    return jsonb_build_object('error', 'datos');
  end if;
  v_h := encode(sha256(convert_to(p_secreto, 'UTF8')), 'hex');
  delete from privado.pra_dispositivos where autorizado is null and creado < now() - interval '1 day';
  if exists (select 1 from privado.pra_dispositivos where codigo = p_codigo and autorizado is null and hash <> v_h and creado > now() - interval '30 minutes') then
    return jsonb_build_object('error', 'repetido');
  end if;
  if (select count(*) from privado.pra_dispositivos where autorizado is null and creado > now() - interval '30 minutes') >= 30 then
    return jsonb_build_object('error', 'ocupado');
  end if;
  insert into privado.pra_dispositivos as d (hash, codigo) values (v_h, p_codigo)
  on conflict (hash) do update set codigo = excluded.codigo, creado = now() where d.autorizado is null;
  return jsonb_build_object('ok', true);
end $f$;

create or replace function public.pra_entrar(p_k text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare d privado.pra_dispositivos;
begin
  if length(coalesce(p_k, '')) not between 32 and 100 then return jsonb_build_object('estado', 'no'); end if;
  select * into d from privado.pra_dispositivos where hash = encode(sha256(convert_to(p_k, 'UTF8')), 'hex');
  if not found or d.quitado is not null then return jsonb_build_object('estado', 'no'); end if;
  if d.autorizado is not null then
    return jsonb_build_object('estado', 'ok', 'nombre', (select nombre from privado.pra_personas where id = d.persona));
  end if;
  if d.creado > now() - interval '30 minutes' then return jsonb_build_object('estado', 'espera'); end if;
  return jsonb_build_object('estado', 'no');
end $f$;

create or replace function privado.pra_autorizar(p_codigo text, p_persona text) returns text
language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  if not exists (select 1 from privado.pra_personas where id = p_persona) then return 'esa persona no existe'; end if;
  update privado.pra_dispositivos set persona = p_persona, autorizado = now(), codigo = null
   where codigo = p_codigo and autorizado is null and creado > now() - interval '30 minutes';
  if not found then return 'ese código no existe, ha caducado o ya se usó'; end if;
  return 'autorizado';
end $f$;

-- El día: la lista de todo lo que toca, con lo ya apuntado.
create or replace function public.pra_hoy(p_k text, p_dia date default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); h date := _hoy(); d date := coalesce(p_dia, _hoy()); v_racha int; res jsonb;
begin
  update privado.pra_dispositivos set visto = now()
   where hash = encode(sha256(convert_to(p_k, 'UTF8')), 'hex') and (visto is null or visto < now() - interval '10 minutes');
  with ds as (select distinct r.dia from privado.pra_registro r where r.persona = v_p and (r.hecho or r.cantidad > 0) and r.dia <= h),
       g as (select ds.dia, ds.dia - (row_number() over (order by ds.dia))::int grp from ds)
  select count(*) into v_racha from g where g.grp = (select g2.grp from g g2 where g2.dia in (h, h - 1) order by g2.dia desc limit 1);
  select jsonb_build_object('hoy', h, 'dia', d, 'racha', coalesce(v_racha, 0),
    'nombre', (select nombre from privado.pra_personas where id = v_p),
    'bloques', (select coalesce(jsonb_agg(x.j order by x.orden), '[]'::jsonb) from (
        select b.orden, jsonb_build_object('id', b.id, 'nombre', b.nombre, 'plano', b.plano, 'unidad', b.unidad,
                 'hora', to_char(b.hora, 'HH24:MI'), 'grupo', b.grupo, 'ejercicios', coalesce(e.lista, '[]'::jsonb),
                 'total', coalesce(e.total, 0), 'hechos', coalesce(e.hechos, 0),
                 'min', coalesce(e.min, 0), 'rep', coalesce(e.rep, 0), 'veces', coalesce(e.veces, 0)) j
          from privado.pra_bloques b
          left join lateral (
            select jsonb_agg(jsonb_build_object('id', e.id, 'nombre', e.nombre, 'como', e.como, 'unidad', e.unidad, 'objetivo', e.objetivo,
                       'hora', to_char(e.hora, 'HH24:MI'), 'activo', e.activo, 'cantidad', coalesce(r.cantidad, 0),
                       'hecho', coalesce(r.hecho, false), 'nota', r.nota) order by e.orden, e.id) lista,
                   count(*) total, count(*) filter (where coalesce(r.hecho, false)) hechos,
                   sum(r.cantidad) filter (where e.unidad = 'min') min, sum(r.cantidad) filter (where e.unidad = 'rep') rep,
                   sum(r.cantidad) filter (where e.unidad = 'veces') veces
              from privado.pra_ejercicios e
              left join privado.pra_registro r on r.persona = v_p and r.dia = d and r.ejercicio = e.id
             where e.persona = v_p and e.bloque = b.id and (e.activo or r.ejercicio is not null)) e on true
         where b.persona = v_p) x),
    'nota', (select nota from privado.pra_dias where persona = v_p and dia = d),
    'agenda', (select coalesce(jsonb_agg(privado.pra_cita_json(a) order by a.hora nulls first, a.id), '[]'::jsonb) from privado.pra_agenda a
                where a.persona = v_p and a.borrado is null and a.dia <= d and coalesce(a.hasta, a.dia) >= d),
    'preguntas_nuevas', (select count(*) from privado.pra_preguntas q where q.persona = v_p and q.respondido is not null and q.visto is null),
    'movil', (select p.avisos and exists (select 1 from vault.secrets s where s.name = 'ntfy_pra_' || v_p) from privado.pra_personas p where p.id = v_p)
  ) into res;
  return res;
end $f$;

create or replace function public.pra_anota(p_k text, p_dia date, p_ejercicio bigint, p_cantidad numeric default null,
                                            p_hecho boolean default null, p_nota text default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); h date := _hoy(); v_c numeric; v_h boolean;
begin
  if p_dia is null or p_dia > h then return jsonb_build_object('ok', false, 'motivo', 'futuro'); end if;
  if not exists (select 1 from privado.pra_ejercicios where id = p_ejercicio and persona = v_p) then
    return jsonb_build_object('ok', false, 'motivo', 'no_existe');
  end if;
  if p_cantidad is not null and (p_cantidad < 0 or p_cantidad > 100000) then return jsonb_build_object('ok', false, 'motivo', 'cantidad'); end if;
  insert into privado.pra_registro as g (persona, dia, ejercicio, cantidad, hecho, nota)
  values (v_p, p_dia, p_ejercicio, coalesce(p_cantidad, 0), coalesce(p_hecho, coalesce(p_cantidad, 0) > 0), privado.pra_txt(p_nota, 1000))
  on conflict (persona, dia, ejercicio) do update set
    cantidad = coalesce(p_cantidad, g.cantidad),
    hecho = coalesce(p_hecho, case when p_cantidad is not null then p_cantidad > 0 else g.hecho end),
    nota = case when p_nota is null then g.nota else privado.pra_txt(p_nota, 1000) end, ts = now()
  returning g.cantidad, g.hecho into v_c, v_h;
  return jsonb_build_object('ok', true, 'cantidad', v_c, 'hecho', v_h);
end $f$;

create or replace function public.pra_nota_dia(p_k text, p_dia date, p_texto text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k);
begin
  if p_dia is null or p_dia > _hoy() then return jsonb_build_object('ok', false, 'motivo', 'futuro'); end if;
  insert into privado.pra_dias as g (persona, dia, nota) values (v_p, p_dia, privado.pra_txt(p_texto, 4000))
  on conflict (persona, dia) do update set nota = excluded.nota, ts = now();
  return jsonb_build_object('ok', true);
end $f$;

-- Mi lista de ejercicios: añadir, cambiar, ordenar y guardar (no se borra: se guarda con su historial).
create or replace function public.pra_ejercicio(p_k text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); v_id bigint; e privado.pra_ejercicios; v_b text; v_n text; v_u text; o1 int; o2 int;
begin
  p := coalesce(p, '{}'::jsonb);
  v_id := case when (p->>'id') ~ '^[0-9]+$' then (p->>'id')::bigint end;
  if v_id is null then
    v_b := p->>'bloque'; v_n := btrim(coalesce(p->>'nombre', ''));
    select unidad into v_u from privado.pra_bloques where persona = v_p and id = v_b;
    if not found then return jsonb_build_object('ok', false, 'motivo', 'bloque'); end if;
    if length(v_n) not between 1 and 120 then return jsonb_build_object('ok', false, 'motivo', 'nombre'); end if;
    if (select count(*) from privado.pra_ejercicios where persona = v_p and activo) >= 300 then return jsonb_build_object('ok', false, 'motivo', 'demasiados'); end if;
    if (p->>'unidad') in ('min', 'rep', 'veces') then v_u := p->>'unidad'; end if;
    insert into privado.pra_ejercicios(persona, bloque, nombre, como, unidad, objetivo, hora, orden)
    values (v_p, v_b, v_n, privado.pra_txt(p->>'como', 2000), v_u, privado.pra_num(p->>'objetivo'), privado.pra_hora(p->>'hora'),
            coalesce((select max(orden) from privado.pra_ejercicios where persona = v_p and bloque = v_b), 0) + 1)
    returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id);
  end if;
  select * into e from privado.pra_ejercicios where id = v_id and persona = v_p for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  if (p->>'mover') ~ '^-?1$' then
    with o as (select x.id, row_number() over (order by x.orden, x.id) rn from privado.pra_ejercicios x where x.persona = v_p and x.bloque = e.bloque and x.activo)
    update privado.pra_ejercicios x set orden = o.rn from o where x.id = o.id;
    select orden into o1 from privado.pra_ejercicios where id = v_id;
    o2 := o1 + (p->>'mover')::int;
    update privado.pra_ejercicios set orden = o1 where persona = v_p and bloque = e.bloque and activo and orden = o2 and id <> v_id;
    if found then update privado.pra_ejercicios set orden = o2 where id = v_id; end if;
    return jsonb_build_object('ok', true, 'id', v_id);
  end if;
  if p ? 'nombre' and length(btrim(coalesce(p->>'nombre', ''))) not between 1 and 120 then return jsonb_build_object('ok', false, 'motivo', 'nombre'); end if;
  update privado.pra_ejercicios set
    nombre = case when p ? 'nombre' then btrim(p->>'nombre') else nombre end,
    como = case when p ? 'como' then privado.pra_txt(p->>'como', 2000) else como end,
    unidad = case when (p->>'unidad') in ('min', 'rep', 'veces') then p->>'unidad' else unidad end,
    objetivo = case when p ? 'objetivo' then privado.pra_num(p->>'objetivo') else objetivo end,
    hora = case when p ? 'hora' then privado.pra_hora(p->>'hora') else hora end,
    activo = case when p ? 'activo' then coalesce((p->>'activo')::boolean, activo) else activo end
  where id = v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;

create or replace function public.pra_bloque(p_k text, p_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k);
begin
  p := coalesce(p, '{}'::jsonb);
  if p ? 'nombre' and length(btrim(coalesce(p->>'nombre', ''))) not between 1 and 80 then return jsonb_build_object('ok', false, 'motivo', 'nombre'); end if;
  update privado.pra_bloques set
    nombre = case when p ? 'nombre' then btrim(p->>'nombre') else nombre end,
    plano = case when (p->>'plano') in ('mental', 'emocional', 'fisico') then p->>'plano' else plano end,
    hora = case when p ? 'hora' then privado.pra_hora(p->>'hora') else hora end
  where persona = v_p and id = p_id;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  return jsonb_build_object('ok', true);
end $f$;

-- El mes: calendario (qué días he practicado), la tabla día a día y lo que hay en las dos agendas.
create or replace function public.pra_mes(p_k text, p_mes text default null) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); h date := _hoy(); m0 date; m1 date; v_min date;
begin
  m0 := coalesce(privado.pra_fecha(p_mes || '-01'), date_trunc('month', h)::date);
  m1 := (m0 + interval '1 month')::date;
  select least(min(r.dia), h) into v_min from privado.pra_registro r where r.persona = v_p;
  return jsonb_build_object('mes', to_char(m0, 'YYYY-MM'), 'hoy', h, 'mes_actual', to_char(h, 'YYYY-MM'),
    'primer_mes', to_char(coalesce(v_min, h), 'YYYY-MM'),
    'activos', (select count(*) from privado.pra_ejercicios where persona = v_p and activo),
    'dias', (select jsonb_agg(jsonb_build_object('dia', g.d::date, 'hechos', coalesce(s.hechos, 0), 'min', coalesce(s.min, 0),
                      'nota', exists (select 1 from privado.pra_dias n where n.persona = v_p and n.dia = g.d::date and n.nota is not null)) order by g.d)
               from generate_series(m0::timestamp, (m1 - 1)::timestamp, interval '1 day') g(d)
               left join lateral (select count(*) filter (where r.hecho or r.cantidad > 0) hechos, sum(r.cantidad) filter (where e.unidad = 'min') min
                                    from privado.pra_registro r join privado.pra_ejercicios e on e.id = r.ejercicio
                                   where r.persona = v_p and r.dia = g.d::date) s on true),
    'tabla', (select coalesce(jsonb_agg(jsonb_build_object('bloque', b.id, 'bloque_nombre', b.nombre, 'plano', b.plano, 'id', e.id, 'nombre', e.nombre,
                      'unidad', e.unidad, 'activo', e.activo, 'total', coalesce(t.total, 0), 'dias', coalesce(t.dias, 0),
                      'celdas', coalesce(t.celdas, '{}'::jsonb)) order by b.orden, e.orden, e.id), '[]'::jsonb)
                from privado.pra_ejercicios e join privado.pra_bloques b on b.persona = e.persona and b.id = e.bloque
                left join lateral (select sum(r.cantidad) total, count(*) filter (where r.hecho or r.cantidad > 0) dias,
                                          jsonb_object_agg((extract(day from r.dia)::int)::text, jsonb_build_array(r.cantidad, r.hecho)) celdas
                                     from privado.pra_registro r where r.ejercicio = e.id and r.dia >= m0 and r.dia < m1) t on true
               where e.persona = v_p and (e.activo or coalesce(t.dias, 0) > 0)),
    'agenda', (select coalesce(jsonb_agg(privado.pra_cita_json(a) order by a.dia, a.hora nulls first, a.id), '[]'::jsonb) from privado.pra_agenda a
                where a.persona = v_p and a.borrado is null and a.dia < m1 and coalesce(a.hasta, a.dia) >= m0),
    'proximos', (select coalesce(jsonb_agg(privado.pra_cita_json(q.a) order by (q.a).dia, (q.a).hora nulls first, (q.a).id), '[]'::jsonb) from (
                   select a from privado.pra_agenda a where a.persona = v_p and a.borrado is null and coalesce(a.hasta, a.dia) >= h
                    order by a.dia, a.hora nulls first, a.id limit 15) q));
end $f$;

-- Las cuentas del año: cada ejercicio, mes a mes.
create or replace function public.pra_cuentas(p_k text, p_anio int default null) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); h date := _hoy(); y int := coalesce(p_anio, extract(year from _hoy())::int); y0 date; y1 date;
begin
  if y not between 2020 and 2100 then y := extract(year from h)::int; end if;
  y0 := make_date(y, 1, 1); y1 := make_date(y + 1, 1, 1);
  return jsonb_build_object('anio', y, 'anio_actual', extract(year from h)::int,
    'anios', (select coalesce(jsonb_agg(a.a order by a.a desc), '[]'::jsonb) from (
                select distinct extract(year from r.dia)::int a from privado.pra_registro r where r.persona = v_p
                union select extract(year from h)::int) a),
    'dias', (select jsonb_agg(coalesce(s.n, 0) order by m.m) from generate_series(1, 12) m(m)
              left join (select extract(month from r.dia)::int mm, count(distinct r.dia) n from privado.pra_registro r
                          where r.persona = v_p and r.dia >= y0 and r.dia < y1 and (r.hecho or r.cantidad > 0) group by 1) s on s.mm = m.m),
    'filas', (select coalesce(jsonb_agg(jsonb_build_object('bloque', b.id, 'bloque_nombre', b.nombre, 'plano', b.plano, 'grupo', b.grupo, 'id', e.id,
                      'nombre', e.nombre, 'unidad', e.unidad, 'activo', e.activo, 'total', coalesce(t.total, 0), 'dias', coalesce(t.dias, 0),
                      'meses', t.meses) order by b.orden, e.orden, e.id), '[]'::jsonb)
                from privado.pra_ejercicios e join privado.pra_bloques b on b.persona = e.persona and b.id = e.bloque
                left join lateral (select sum(s.c) total, sum(s.n) dias, jsonb_agg(coalesce(s.c, 0) order by m.m) meses
                                     from generate_series(1, 12) m(m)
                                     left join (select extract(month from r.dia)::int mm, sum(r.cantidad) c, count(*) filter (where r.hecho or r.cantidad > 0) n
                                                  from privado.pra_registro r where r.ejercicio = e.id and r.dia >= y0 and r.dia < y1 group by 1) s on s.mm = m.m) t on true
               where e.persona = v_p and (e.activo or coalesce(t.dias, 0) > 0)));
end $f$;

-- Agenda: la mía y la del maestro.
create or replace function public.pra_cita(p_k text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); v_id bigint; v_d date; v_t text; v_e text;
begin
  p := coalesce(p, '{}'::jsonb);
  v_id := case when (p->>'id') ~ '^[0-9]+$' then (p->>'id')::bigint end;
  if v_id is not null and not exists (select 1 from privado.pra_agenda where id = v_id and persona = v_p and borrado is null) then
    return jsonb_build_object('ok', false, 'motivo', 'no_existe');
  end if;
  if v_id is not null and coalesce((p->>'borrar')::boolean, false) then
    update privado.pra_agenda set borrado = now() where id = v_id; return jsonb_build_object('ok', true, 'id', v_id);
  end if;
  if v_id is not null and p ? 'hecho' and not (p ? 'titulo') then
    update privado.pra_agenda set hecho = case when (p->>'hecho')::boolean then now() end where id = v_id; return jsonb_build_object('ok', true, 'id', v_id);
  end if;
  v_t := btrim(coalesce(p->>'titulo', '')); v_d := privado.pra_fecha(p->>'dia');
  if length(v_t) not between 1 and 160 then return jsonb_build_object('ok', false, 'motivo', 'titulo'); end if;
  if v_d is null then return jsonb_build_object('ok', false, 'motivo', 'fecha'); end if;
  v_e := case when (p->>'enlace') ~* '^https?://[^\s]+$' then left(p->>'enlace', 500) end;
  if v_id is null then
    if (p->>'cal') is null or (p->>'cal') not in ('mio', 'maestro') then return jsonb_build_object('ok', false, 'motivo', 'cal'); end if;
    insert into privado.pra_agenda(persona, cal, titulo, detalle, dia, hasta, hora, lugar, enlace)
    values (v_p, p->>'cal', v_t, privado.pra_txt(p->>'detalle', 2000), v_d, nullif(greatest(privado.pra_fecha(p->>'hasta'), v_d), v_d),
            privado.pra_hora(p->>'hora'), privado.pra_txt(p->>'lugar', 200), v_e) returning id into v_id;
  else
    update privado.pra_agenda set titulo = v_t, detalle = privado.pra_txt(p->>'detalle', 2000), dia = v_d,
           hasta = nullif(greatest(privado.pra_fecha(p->>'hasta'), v_d), v_d), hora = privado.pra_hora(p->>'hora'),
           lugar = privado.pra_txt(p->>'lugar', 200), enlace = v_e,
           cal = case when (p->>'cal') in ('mio', 'maestro') then p->>'cal' else cal end
     where id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;

-- Libros, apuntes y preguntas para investigar con Claude.
create or replace function public.pra_libros(p_k text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); res jsonb;
begin
  select jsonb_build_object(
    'libros', (select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'titulo', l.titulo, 'autor', l.autor, 'estado', l.estado, 'nota', l.nota,
                        'apuntes', (select count(*) from privado.pra_apuntes a where a.libro = l.id and a.borrado is null))
                        order by case l.estado when 'leyendo' then 0 when 'pendiente' then 1 else 2 end, l.id desc), '[]'::jsonb)
                 from privado.pra_libros l where l.persona = v_p and l.borrado is null),
    'apuntes', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'libro', q.libro, 'dia', q.dia, 'pagina', q.pagina, 'plano', q.plano, 'texto', q.texto)
                        order by q.dia desc, q.id desc), '[]'::jsonb)
                  from (select * from privado.pra_apuntes a where a.persona = v_p and a.borrado is null order by a.dia desc, a.id desc limit 400) q),
    'preguntas', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'ts', q.ts, 'libro', q.libro, 'texto', q.texto, 'respuesta', q.respuesta,
                        'fuentes', coalesce(q.fuentes, '[]'::jsonb), 'respondido', q.respondido, 'nueva', q.respondido is not null and q.visto is null)
                        order by q.ts desc), '[]'::jsonb)
                    from (select * from privado.pra_preguntas x where x.persona = v_p order by x.ts desc limit 60) q)
  ) into res;
  update privado.pra_preguntas set visto = now() where persona = v_p and respondido is not null and visto is null;
  return res;
end $f$;

create or replace function public.pra_libro(p_k text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); v_id bigint; v_t text;
begin
  p := coalesce(p, '{}'::jsonb);
  v_id := case when (p->>'id') ~ '^[0-9]+$' then (p->>'id')::bigint end;
  if v_id is not null and not exists (select 1 from privado.pra_libros where id = v_id and persona = v_p and borrado is null) then
    return jsonb_build_object('ok', false, 'motivo', 'no_existe');
  end if;
  if v_id is not null and coalesce((p->>'borrar')::boolean, false) then
    update privado.pra_libros set borrado = now() where id = v_id; return jsonb_build_object('ok', true, 'id', v_id);
  end if;
  v_t := btrim(coalesce(p->>'titulo', ''));
  if v_id is null or p ? 'titulo' then
    if length(v_t) not between 1 and 200 then return jsonb_build_object('ok', false, 'motivo', 'titulo'); end if;
  end if;
  if v_id is null then
    insert into privado.pra_libros(persona, titulo, autor, estado, nota)
    values (v_p, v_t, privado.pra_txt(p->>'autor', 160), case when (p->>'estado') in ('leyendo', 'pendiente', 'leido') then p->>'estado' else 'leyendo' end,
            privado.pra_txt(p->>'nota', 2000)) returning id into v_id;
  else
    update privado.pra_libros set titulo = case when p ? 'titulo' then v_t else titulo end,
           autor = case when p ? 'autor' then privado.pra_txt(p->>'autor', 160) else autor end,
           estado = case when (p->>'estado') in ('leyendo', 'pendiente', 'leido') then p->>'estado' else estado end,
           nota = case when p ? 'nota' then privado.pra_txt(p->>'nota', 2000) else nota end
     where id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;

create or replace function public.pra_apunte(p_k text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); v_id bigint; v_l bigint; v_t text;
begin
  p := coalesce(p, '{}'::jsonb);
  v_id := case when (p->>'id') ~ '^[0-9]+$' then (p->>'id')::bigint end;
  if v_id is not null and not exists (select 1 from privado.pra_apuntes where id = v_id and persona = v_p and borrado is null) then
    return jsonb_build_object('ok', false, 'motivo', 'no_existe');
  end if;
  if v_id is not null and coalesce((p->>'borrar')::boolean, false) then
    update privado.pra_apuntes set borrado = now() where id = v_id; return jsonb_build_object('ok', true, 'id', v_id);
  end if;
  v_t := privado.pra_txt(p->>'texto', 6000);
  if v_t is null then return jsonb_build_object('ok', false, 'motivo', 'texto'); end if;
  v_l := case when (p->>'libro') ~ '^[0-9]+$' then (p->>'libro')::bigint end;
  if v_l is not null and not exists (select 1 from privado.pra_libros where id = v_l and persona = v_p) then v_l := null; end if;
  if v_id is null then
    insert into privado.pra_apuntes(persona, libro, dia, pagina, plano, texto)
    values (v_p, v_l, coalesce(privado.pra_fecha(p->>'dia'), _hoy()), privado.pra_txt(p->>'pagina', 40),
            case when (p->>'plano') in ('mental', 'emocional', 'fisico') then p->>'plano' end, v_t) returning id into v_id;
  else
    update privado.pra_apuntes set libro = v_l, dia = coalesce(privado.pra_fecha(p->>'dia'), dia), pagina = privado.pra_txt(p->>'pagina', 40),
           plano = case when (p->>'plano') in ('mental', 'emocional', 'fisico') then p->>'plano' end, texto = v_t
     where id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;

create or replace function public.pra_pregunta(p_k text, p_texto text, p_libro bigint default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); v_t text := privado.pra_txt(p_texto, 3000); v_id bigint;
begin
  if v_t is null or length(v_t) < 3 then return jsonb_build_object('ok', false, 'motivo', 'texto'); end if;
  if (select count(*) from privado.pra_preguntas where persona = v_p and respondido is null) >= 20 then
    return jsonb_build_object('ok', false, 'motivo', 'demasiadas');
  end if;
  if p_libro is not null and not exists (select 1 from privado.pra_libros where id = p_libro and persona = v_p) then p_libro := null; end if;
  insert into privado.pra_preguntas(persona, libro, texto) values (v_p, p_libro, v_t) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;

create or replace function public.pra_maestro(p_k text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); h date := _hoy();
begin
  return jsonb_build_object('hoy', h,
    'info', (select t.contenido from privado.pra_textos t where t.persona = v_p and t.clave = 'maestro'),
    'actualizado', (select t.actualizado from privado.pra_textos t where t.persona = v_p and t.clave = 'maestro'),
    'eventos', (select coalesce(jsonb_agg(privado.pra_cita_json(a) order by a.dia, a.hora nulls first, a.id), '[]'::jsonb) from privado.pra_agenda a
                 where a.persona = v_p and a.cal = 'maestro' and a.borrado is null and coalesce(a.hasta, a.dia) >= h),
    'pasados', (select coalesce(jsonb_agg(privado.pra_cita_json(q.a) order by (q.a).dia desc, (q.a).id desc), '[]'::jsonb) from (
                  select a from privado.pra_agenda a where a.persona = v_p and a.cal = 'maestro' and a.borrado is null and coalesce(a.hasta, a.dia) < h
                   order by a.dia desc limit 30) q));
end $f$;

-- Avisos al móvil (ntfy): el canal lo crea la propia app y se guarda en Vault; nunca pasa por el chat.
create or replace function privado.pra_ntfy(p_persona text, p_titulo text, p_texto text, p_prio int default 3) returns boolean
language plpgsql security definer set search_path to 'public', 'privado', 'extensions' as $f$
declare v_canal text;
begin
  select decrypted_secret into v_canal from vault.decrypted_secrets where name = 'ntfy_pra_' || p_persona;
  if coalesce(v_canal, '') !~ '^[A-Za-z0-9_-]{16,64}$' then return false; end if;
  begin
    perform http_set_curlopt('CURLOPT_TIMEOUT_MS', '8000');
    perform 1 from http(('POST', 'https://ntfy.sh', null, 'application/json',
      jsonb_build_object('topic', v_canal, 'title', left(coalesce(p_titulo, 'Mi práctica'), 80), 'message', left(coalesce(p_texto, ''), 600),
                         'priority', greatest(1, least(5, coalesce(p_prio, 3))),
                         'click', 'https://chioenergypower.github.io/LOTO-EQUIPO/practica/')::text)::http_request) h
     where h.status between 200 and 299;
    return found;
  exception when others then return false;
  end;
end $f$;

create or replace function public.pra_movil(p_k text, p_que text default 'ver') returns jsonb
language plpgsql security definer set search_path to 'public', 'privado', 'extensions' as $f$
declare v_p text := _pra(p_k); v_id uuid; v_c text; v_ok boolean; r privado.pra_personas;
begin
  select id into v_id from vault.secrets where name = 'ntfy_pra_' || v_p;
  if p_que = 'crear' and v_id is null then
    v_c := 'pra-' || encode(gen_random_bytes(20), 'hex');
    perform vault.create_secret(v_c, 'ntfy_pra_' || v_p, 'Canal de avisos de «Mi práctica» (ntfy)');
    update privado.pra_personas set avisos = true where id = v_p;
  elsif p_que = 'probar' then
    v_ok := privado.pra_ntfy(v_p, 'Mi práctica', 'Aviso de prueba: si lees esto, los avisos funcionan.');
  end if;
  select decrypted_secret into v_c from vault.decrypted_secrets where name = 'ntfy_pra_' || v_p;
  select * into r from privado.pra_personas where id = v_p;
  return jsonb_build_object('tiene', v_c is not null, 'canal', v_c, 'avisos', r.avisos, 'resumen_hora', to_char(r.resumen_hora, 'HH24:MI'),
                            'nombre', r.nombre) || case when p_que = 'probar' then jsonb_build_object('enviado', coalesce(v_ok, false)) else '{}'::jsonb end;
end $f$;

create or replace function public.pra_ajustes(p_k text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k);
begin
  p := coalesce(p, '{}'::jsonb);
  update privado.pra_personas set
    avisos = case when p ? 'avisos' then coalesce((p->>'avisos')::boolean, avisos) else avisos end,
    resumen_hora = case when p ? 'resumen_hora' then privado.pra_hora(p->>'resumen_hora') else resumen_hora end,
    nombre = case when p ? 'nombre' and length(btrim(coalesce(p->>'nombre', ''))) between 1 and 60 then btrim(p->>'nombre') else nombre end
  where id = v_p;
  return jsonb_build_object('ok', true);
end $f$;

-- El reloj de los avisos: cada 5 minutos mira qué toca y lo manda al móvil (una sola vez por día y cosa).
create or replace function privado.pra_reloj() returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare ahora timestamp := now() at time zone 'Europe/Madrid'; h date; t time; p record; r record; n int := 0; v_txt text; v_tot int; v_pend int;
begin
  h := ahora::date; t := ahora::time;
  for p in select x.id from privado.pra_personas x where x.avisos and exists (select 1 from vault.secrets s where s.name = 'ntfy_pra_' || x.id) loop
    -- ejercicios con hora propia
    for r in select e.id, e.nombre, b.nombre bn from privado.pra_ejercicios e join privado.pra_bloques b on b.persona = e.persona and b.id = e.bloque
              where e.persona = p.id and e.activo and e.hora is not null and e.hora <= t and e.hora > t - interval '30 minutes'
                and not exists (select 1 from privado.pra_registro g where g.persona = p.id and g.dia = h and g.ejercicio = e.id and (g.hecho or g.cantidad > 0))
                and not exists (select 1 from privado.pra_avisados a where a.persona = p.id and a.dia = h and a.clave = 'e' || e.id) loop
      if privado.pra_ntfy(p.id, 'Ahora toca', r.nombre || ' · ' || r.bn) then
        insert into privado.pra_avisados(persona, dia, clave) values (p.id, h, 'e' || r.id) on conflict do nothing; n := n + 1;
      end if;
    end loop;
    -- bloques con hora: lo que quede por hacer de ese bloque (ejercicios sin hora propia)
    for r in select b.id, b.nombre, count(*) pend, string_agg(e.nombre, ', ' order by e.orden, e.id) lista
               from privado.pra_bloques b join privado.pra_ejercicios e on e.persona = b.persona and e.bloque = b.id and e.activo and e.hora is null
              where b.persona = p.id and b.hora is not null and b.hora <= t and b.hora > t - interval '30 minutes'
                and not exists (select 1 from privado.pra_registro g where g.persona = p.id and g.dia = h and g.ejercicio = e.id and (g.hecho or g.cantidad > 0))
                and not exists (select 1 from privado.pra_avisados a where a.persona = p.id and a.dia = h and a.clave = 'b' || b.id)
              group by b.id, b.nombre loop
      if privado.pra_ntfy(p.id, 'Ahora toca', r.nombre || case when r.pend > 1 or r.lista <> r.nombre then ': ' || left(r.lista, 300) else '' end) then
        insert into privado.pra_avisados(persona, dia, clave) values (p.id, h, 'b' || r.id) on conflict do nothing; n := n + 1;
      end if;
    end loop;
    -- agenda de hoy: a su hora, o a las 9:00 si no tiene hora
    for r in select a.id, a.titulo, a.cal, a.lugar, to_char(a.hora, 'HH24:MI') hh from privado.pra_agenda a
              where a.persona = p.id and a.borrado is null and a.hecho is null and a.dia <= h and coalesce(a.hasta, a.dia) >= h
                and coalesce(a.hora, time '09:00') <= t and coalesce(a.hora, time '09:00') > t - interval '30 minutes'
                and not exists (select 1 from privado.pra_avisados v where v.persona = p.id and v.dia = h and v.clave = 'a' || a.id) loop
      if privado.pra_ntfy(p.id, case when r.cal = 'maestro' then 'Maestro' else 'Agenda' end,
                          coalesce(r.hh || ' · ', 'Hoy · ') || r.titulo || coalesce(' · ' || r.lugar, ''), 4) then
        insert into privado.pra_avisados(persona, dia, clave) values (p.id, h, 'a' || r.id) on conflict do nothing; n := n + 1;
      end if;
    end loop;
    -- víspera de lo del maestro: a las 20:00
    for r in select a.id, a.titulo, a.lugar, to_char(a.hora, 'HH24:MI') hh from privado.pra_agenda a
              where a.persona = p.id and a.cal = 'maestro' and a.borrado is null and a.dia = h + 1 and t >= time '20:00' and t < time '20:30'
                and not exists (select 1 from privado.pra_avisados v where v.persona = p.id and v.dia = h and v.clave = 'm' || a.id) loop
      if privado.pra_ntfy(p.id, 'Maestro · mañana', r.titulo || coalesce(' · ' || r.hh, '') || coalesce(' · ' || r.lugar, '')) then
        insert into privado.pra_avisados(persona, dia, clave) values (p.id, h, 'm' || r.id) on conflict do nothing; n := n + 1;
      end if;
    end loop;
    -- resumen de la noche
    if exists (select 1 from privado.pra_personas x where x.id = p.id and x.resumen_hora is not null and x.resumen_hora <= t and x.resumen_hora > t - interval '30 minutes')
       and not exists (select 1 from privado.pra_avisados v where v.persona = p.id and v.dia = h and v.clave = 'resumen') then
      select count(*), count(*) filter (where not exists (select 1 from privado.pra_registro g where g.persona = p.id and g.dia = h and g.ejercicio = e.id and (g.hecho or g.cantidad > 0))),
             string_agg(e.nombre, ', ' order by b.orden, e.orden, e.id) filter (where not exists (select 1 from privado.pra_registro g where g.persona = p.id and g.dia = h and g.ejercicio = e.id and (g.hecho or g.cantidad > 0)))
        into v_tot, v_pend, v_txt
        from privado.pra_ejercicios e join privado.pra_bloques b on b.persona = e.persona and b.id = e.bloque where e.persona = p.id and e.activo;
      if v_tot > 0 and privado.pra_ntfy(p.id, 'Tu práctica de hoy',
           case when v_pend = 0 then 'Completa: ' || v_tot || ' de ' || v_tot || '.' else 'Te quedan ' || v_pend || ' de ' || v_tot || ': ' || left(v_txt, 400) end) then
        insert into privado.pra_avisados(persona, dia, clave) values (p.id, h, 'resumen') on conflict do nothing; n := n + 1;
      end if;
    end if;
  end loop;
  return jsonb_build_object('enviados', n);
end $f$;

-- Para Code: contestar una pregunta (con sus fuentes) y avisar al móvil.
create or replace function privado.pra_responder(p_id bigint, p_respuesta text, p_fuentes jsonb default '[]'::jsonb) returns text
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare q privado.pra_preguntas;
begin
  update privado.pra_preguntas set respuesta = btrim(p_respuesta), fuentes = coalesce(p_fuentes, '[]'::jsonb), respondido = now(), visto = null
   where id = p_id and length(btrim(coalesce(p_respuesta, ''))) > 0 returning * into q;
  if not found then return 'no existe o falta la respuesta'; end if;
  perform privado.pra_ntfy(q.persona, 'Claude te ha contestado', left(q.texto, 200));
  return 'contestada';
end $f$;

do $g$
declare f text;
begin
  foreach f in array array['_pra(text)', 'pra_pedir(text, text)', 'pra_entrar(text)', 'pra_hoy(text, date)',
    'pra_anota(text, date, bigint, numeric, boolean, text)', 'pra_nota_dia(text, date, text)', 'pra_ejercicio(text, jsonb)',
    'pra_bloque(text, text, jsonb)', 'pra_mes(text, text)', 'pra_cuentas(text, integer)', 'pra_cita(text, jsonb)', 'pra_libros(text)',
    'pra_libro(text, jsonb)', 'pra_apunte(text, jsonb)', 'pra_pregunta(text, text, bigint)', 'pra_maestro(text)',
    'pra_movil(text, text)', 'pra_ajustes(text, jsonb)'] loop
    execute format('revoke all on function public.%s from public', f);
    if f <> '_pra(text)' then execute format('grant execute on function public.%s to anon, authenticated', f); end if;
  end loop;
  foreach f in array array['pra_num(text)', 'pra_hora(text)', 'pra_fecha(text)', 'pra_txt(text, integer)', 'pra_cita_json(privado.pra_agenda)',
    'pra_autorizar(text, text)', 'pra_ntfy(text, text, text, integer)', 'pra_reloj()', 'pra_responder(bigint, text, jsonb)'] loop
    execute format('revoke all on function privado.%s from public, anon, authenticated', f);
  end loop;
end $g$;

select cron.unschedule(jobid) from cron.job where jobname = 'pra-reloj';
select cron.schedule('pra-reloj', '*/5 * * * *', 'select privado.pra_reloj()');
