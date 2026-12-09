-- 83 · «Mi práctica» (09/12/2026): avatar con la energía del día y de cada centro de prana,
--      enfoque de la temporada, cuaderno de sus mantras y conceptos, chat directo con Claude (con fotos) y
--      pedidos de cambio de la app. Todo es de añadir: no se borra ni se cambia nada de lo que había.
-- Para apagar el chat: quitar la función «practica-claude» en Supabase › Edge Functions (los datos se quedan).
-- Para volver al resumen de la noche de antes: volver a aplicar la función privado.pra_reloj de sql/81.

alter table privado.pra_bloques add column if not exists centro text
  check (centro in ('nervioso', 'garganta', 'corazon', 'ombligo', 'sexual', 'base'));
update privado.pra_bloques set centro = replace(id, 'asana_', '')
 where centro is null and id in ('asana_nervioso', 'asana_garganta', 'asana_corazon', 'asana_ombligo', 'asana_sexual', 'asana_base');
alter table privado.pra_personas add column if not exists enfoque jsonb;

create table if not exists privado.pra_saber (
  id bigint generated always as identity primary key, persona text not null references privado.pra_personas(id),
  tipo text not null check (tipo in ('mantra', 'prana', 'kriya', 'asana', 'concepto', 'otro')),
  nombre text not null, texto text, fuente text not null default 'yo' check (fuente in ('yo', 'claude')),
  ts timestamptz not null default now(), borrado timestamptz);
create table if not exists privado.pra_chat (
  id bigint generated always as identity primary key, persona text not null references privado.pra_personas(id),
  ts timestamptz not null default now(), rol text not null check (rol in ('yo', 'claude')), texto text not null default '',
  fotos int not null default 0, cambios jsonb not null default '[]'::jsonb, fuentes jsonb not null default '[]'::jsonb);
create index if not exists pra_chat_persona_id on privado.pra_chat(persona, id desc);
create table if not exists privado.pra_chat_fotos (
  chat bigint not null references privado.pra_chat(id), n int not null, tipo text not null, b64 text not null, primary key (chat, n));
create table if not exists privado.pra_pedidos (
  id bigint generated always as identity primary key, persona text not null references privado.pra_personas(id),
  ts timestamptz not null default now(), texto text not null, estado text not null default 'pendiente', respuesta text, hecho timestamptz);

do $g$
declare t text;
begin
  foreach t in array array['pra_saber', 'pra_chat', 'pra_chat_fotos', 'pra_pedidos'] loop
    execute format('alter table privado.%I enable row level security', t);
    execute format('revoke all on privado.%I from anon, authenticated', t);
  end loop;
end $g$;

-- ───────── Energía ─────────
create or replace function privado.pra_centros() returns table(id text, nombre text, o int) language sql immutable as
$f$ values ('nervioso', 'Sistema nervioso', 1), ('garganta', 'Garganta', 2), ('corazon', 'Corazón', 3),
           ('ombligo', 'Ombligo', 4), ('sexual', 'Centro sexual', 5), ('base', 'Base de la columna', 6) $f$;

-- Cuánto cuenta un ejercicio (0 a 1): con objetivo y cantidad, la parte hecha; si no, hecho o no hecho.
create or replace function privado.pra_pct(p_obj numeric, p_cant numeric, p_hecho boolean) returns numeric language sql immutable as
$f$ select case when coalesce(p_obj, 0) > 0 and coalesce(p_cant, 0) > 0 then least(p_cant / p_obj, 1)
                when coalesce(p_hecho, false) then 1 else 0 end $f$;

-- La energía de un día: total, por centro de prana, por plano, lo que falta y cómo va la semana.
create or replace function privado.pra_energia(p_persona text, p_dia date) returns jsonb
language sql stable security definer set search_path to 'public', 'privado' as $f$
  with ex as (
    select b.plano, b.centro, privado.pra_pct(e.objetivo, r.cantidad, r.hecho) p
      from privado.pra_ejercicios e join privado.pra_bloques b on b.persona = e.persona and b.id = e.bloque
      left join privado.pra_registro r on r.persona = e.persona and r.dia = p_dia and r.ejercicio = e.id
     where e.persona = p_persona and ((e.activo and (e.creado at time zone 'Europe/Madrid')::date <= p_dia) or r.ejercicio is not null)),
  sem as (
    select b.centro, privado.pra_pct(e.objetivo, r.cantidad, r.hecho) p
      from generate_series((p_dia - 6)::timestamp, p_dia::timestamp, interval '1 day') g(d)
      join privado.pra_ejercicios e on e.persona = p_persona
      join privado.pra_bloques b on b.persona = e.persona and b.id = e.bloque
      left join privado.pra_registro r on r.persona = e.persona and r.dia = g.d::date and r.ejercicio = e.id
     where (e.activo and (e.creado at time zone 'Europe/Madrid')::date <= g.d::date) or r.ejercicio is not null),
  c as (select k.id, k.nombre, k.o, (select round(avg(ex.p) * 100)::int from ex where ex.centro = k.id) pct,
               (select count(*) from ex where ex.centro = k.id) total,
               (select round(avg(sem.p) * 100)::int from sem where sem.centro = k.id) spct
          from privado.pra_centros() k)
  select jsonb_build_object(
    'pct', coalesce((select round(avg(p) * 100)::int from ex), 0),
    'centros', (select jsonb_agg(jsonb_build_object('id', c.id, 'nombre', c.nombre, 'pct', c.pct, 'total', c.total) order by c.o) from c),
    'planos', jsonb_build_object('mental', (select round(avg(p) * 100)::int from ex where plano = 'mental'),
                                 'emocional', (select round(avg(p) * 100)::int from ex where plano = 'emocional'),
                                 'fisico', (select round(avg(p) * 100)::int from ex where plano = 'fisico')),
    'falta', coalesce((select jsonb_agg(q.nombre order by q.pct, q.o) from (select * from c where c.total > 0 and c.pct < 100 order by c.pct, c.o limit 3) q), '[]'::jsonb),
    'semana', jsonb_build_object('pct', coalesce((select round(avg(p) * 100)::int from sem), 0),
       'flojo', (select c.nombre from c where c.spct is not null and (select count(*) from c c2 where c2.spct is not null) > 1
                    and c.spct < (select max(c3.spct) from c c3) order by c.spct, c.o limit 1),
       'fuerte', (select c.nombre from c where c.spct is not null and (select count(*) from c c2 where c2.spct is not null) > 1
                    and c.spct > (select min(c3.spct) from c c3) order by c.spct desc, c.o limit 1)))
$f$;

-- El día, ahora con la energía (para el avatar), el centro de cada bloque y el enfoque.
create or replace function public.pra_hoy(p_k text, p_dia date default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); h date := _hoy(); d date := coalesce(p_dia, _hoy()); v_racha int; res jsonb; pe privado.pra_personas;
begin
  update privado.pra_dispositivos set visto = now()
   where hash = encode(sha256(convert_to(p_k, 'UTF8')), 'hex') and (visto is null or visto < now() - interval '10 minutes');
  select * into pe from privado.pra_personas where id = v_p;
  with ds as (select distinct r.dia from privado.pra_registro r where r.persona = v_p and (r.hecho or r.cantidad > 0) and r.dia <= h),
       g as (select ds.dia, ds.dia - (row_number() over (order by ds.dia))::int grp from ds)
  select count(*) into v_racha from g where g.grp = (select g2.grp from g g2 where g2.dia in (h, h - 1) order by g2.dia desc limit 1);
  select jsonb_build_object('hoy', h, 'dia', d, 'racha', coalesce(v_racha, 0), 'nombre', pe.nombre,
    'energia', privado.pra_energia(v_p, d),
    'enfoque', case when pe.enfoque is not null and coalesce(privado.pra_fecha(pe.enfoque->>'hasta'), h) >= h then pe.enfoque end,
    'bloques', (select coalesce(jsonb_agg(x.j order by x.orden), '[]'::jsonb) from (
        select b.orden, jsonb_build_object('id', b.id, 'nombre', b.nombre, 'plano', b.plano, 'unidad', b.unidad,
                 'hora', to_char(b.hora, 'HH24:MI'), 'grupo', b.grupo, 'centro', b.centro, 'pct', e.pct,
                 'ejercicios', coalesce(e.lista, '[]'::jsonb),
                 'total', coalesce(e.total, 0), 'hechos', coalesce(e.hechos, 0),
                 'min', coalesce(e.min, 0), 'rep', coalesce(e.rep, 0), 'veces', coalesce(e.veces, 0)) j
          from privado.pra_bloques b
          left join lateral (
            select jsonb_agg(jsonb_build_object('id', e.id, 'nombre', e.nombre, 'como', e.como, 'unidad', e.unidad, 'objetivo', e.objetivo,
                       'hora', to_char(e.hora, 'HH24:MI'), 'activo', e.activo, 'cantidad', coalesce(r.cantidad, 0),
                       'hecho', coalesce(r.hecho, false), 'nota', r.nota,
                       'pct', round(privado.pra_pct(e.objetivo, r.cantidad, r.hecho) * 100)::int,
                       'cuenta', ((e.activo and (e.creado at time zone 'Europe/Madrid')::date <= d) or r.ejercicio is not null))
                     order by e.orden, e.id) lista,
                   count(*) total, count(*) filter (where coalesce(r.hecho, false)) hechos,
                   round(avg(privado.pra_pct(e.objetivo, r.cantidad, r.hecho))
                         filter (where (e.activo and (e.creado at time zone 'Europe/Madrid')::date <= d) or r.ejercicio is not null) * 100)::int pct,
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
    'pedidos_nuevos', (select count(*) from privado.pra_pedidos q where q.persona = v_p and q.hecho is null),
    'movil', (pe.avisos and exists (select 1 from vault.secrets s where s.name = 'ntfy_pra_' || v_p))
  ) into res;
  return res;
end $f$;

-- Bloques: ahora también se elige el centro de prana que alimenta.
create or replace function public.pra_bloque(p_k text, p_id text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k);
begin
  p := coalesce(p, '{}'::jsonb);
  if p ? 'nombre' and length(btrim(coalesce(p->>'nombre', ''))) not between 1 and 80 then return jsonb_build_object('ok', false, 'motivo', 'nombre'); end if;
  if p ? 'centro' and coalesce(p->>'centro', '') <> '' and not exists (select 1 from privado.pra_centros() c where c.id = p->>'centro') then
    return jsonb_build_object('ok', false, 'motivo', 'centro');
  end if;
  update privado.pra_bloques set
    nombre = case when p ? 'nombre' then btrim(p->>'nombre') else nombre end,
    plano = case when (p->>'plano') in ('mental', 'emocional', 'fisico') then p->>'plano' else plano end,
    hora = case when p ? 'hora' then privado.pra_hora(p->>'hora') else hora end,
    centro = case when p ? 'centro' then nullif(p->>'centro', '') else centro end
  where persona = v_p and id = p_id;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  return jsonb_build_object('ok', true);
end $f$;

-- Un bloque nuevo (lo crea Claude desde el chat cuando su dueño se lo pide).
create or replace function public.pra_bloque_nuevo(p_k text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); v_id text; v_n text;
begin
  p := coalesce(p, '{}'::jsonb); v_n := btrim(coalesce(p->>'nombre', ''));
  if length(v_n) not between 1 and 80 then return jsonb_build_object('ok', false, 'motivo', 'nombre'); end if;
  if coalesce(p->>'plano', '') not in ('mental', 'emocional', 'fisico') then return jsonb_build_object('ok', false, 'motivo', 'plano'); end if;
  if coalesce(p->>'unidad', '') not in ('min', 'rep', 'veces') then return jsonb_build_object('ok', false, 'motivo', 'unidad'); end if;
  if coalesce(p->>'centro', '') <> '' and not exists (select 1 from privado.pra_centros() c where c.id = p->>'centro') then
    return jsonb_build_object('ok', false, 'motivo', 'centro');
  end if;
  if (select count(*) from privado.pra_bloques where persona = v_p) >= 30 then return jsonb_build_object('ok', false, 'motivo', 'demasiados'); end if;
  v_id := 'n' || to_char(clock_timestamp(), 'YYMMDDHH24MISSMS');
  insert into privado.pra_bloques(persona, id, nombre, plano, unidad, hora, orden, grupo, centro)
  values (v_p, v_id, v_n, p->>'plano', p->>'unidad', privado.pra_hora(p->>'hora'),
          coalesce((select max(orden) from privado.pra_bloques where persona = v_p), 0) + 1,
          case when p->>'grupo' = 'Asanas' then 'Asanas' end, nullif(p->>'centro', ''));
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;

-- El mes, ahora con la energía de cada día (para pintar el calendario).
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
                      'pct', case when g.d::date > h then 0 else coalesce(q.pct, 0) end,
                      'nota', exists (select 1 from privado.pra_dias n where n.persona = v_p and n.dia = g.d::date and n.nota is not null)) order by g.d)
               from generate_series(m0::timestamp, (m1 - 1)::timestamp, interval '1 day') g(d)
               left join lateral (select count(*) filter (where r.hecho or r.cantidad > 0) hechos, sum(r.cantidad) filter (where e.unidad = 'min') min
                                    from privado.pra_registro r join privado.pra_ejercicios e on e.id = r.ejercicio
                                   where r.persona = v_p and r.dia = g.d::date) s on true
               left join lateral (select round(avg(privado.pra_pct(e.objetivo, r.cantidad, r.hecho)) * 100)::int pct
                                    from privado.pra_ejercicios e
                                    left join privado.pra_registro r on r.persona = v_p and r.dia = g.d::date and r.ejercicio = e.id
                                   where e.persona = v_p and g.d::date <= h
                                     and ((e.activo and (e.creado at time zone 'Europe/Madrid')::date <= g.d::date) or r.ejercicio is not null)) q on true),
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

-- ───────── Enfoque de la temporada ─────────
create or replace function public.pra_enfoque(p_k text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); v_t text;
begin
  p := coalesce(p, '{}'::jsonb); v_t := privado.pra_txt(p->>'texto', 200);
  if coalesce((p->>'quitar')::boolean, false) or v_t is null then
    update privado.pra_personas set enfoque = null where id = v_p;
  else
    update privado.pra_personas set enfoque = jsonb_build_object('texto', v_t, 'hasta', privado.pra_fecha(p->>'hasta'), 'desde', _hoy()) where id = v_p;
  end if;
  return jsonb_build_object('ok', true);
end $f$;

-- ───────── Mi cuaderno: mantras, pranas, kriyas, asanas y conceptos, con sus nombres ─────────
create or replace function public.pra_saber(p_k text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k);
begin
  return (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'tipo', s.tipo, 'nombre', s.nombre, 'texto', s.texto, 'fuente', s.fuente, 'ts', s.ts)
                          order by s.tipo, lower(s.nombre), s.id), '[]'::jsonb)
            from privado.pra_saber s where s.persona = v_p and s.borrado is null);
end $f$;

create or replace function public.pra_saber_poner(p_k text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); v_id bigint; v_n text;
begin
  p := coalesce(p, '{}'::jsonb);
  v_id := case when (p->>'id') ~ '^[0-9]+$' then (p->>'id')::bigint end;
  if v_id is not null and not exists (select 1 from privado.pra_saber where id = v_id and persona = v_p and borrado is null) then
    return jsonb_build_object('ok', false, 'motivo', 'no_existe');
  end if;
  if v_id is not null and coalesce((p->>'borrar')::boolean, false) then
    update privado.pra_saber set borrado = now() where id = v_id;
    return jsonb_build_object('ok', true, 'id', v_id);
  end if;
  v_n := btrim(coalesce(p->>'nombre', ''));
  if length(v_n) not between 1 and 120 then return jsonb_build_object('ok', false, 'motivo', 'nombre'); end if;
  if coalesce(p->>'tipo', '') not in ('mantra', 'prana', 'kriya', 'asana', 'concepto', 'otro') then return jsonb_build_object('ok', false, 'motivo', 'tipo'); end if;
  if v_id is null then
    if (select count(*) from privado.pra_saber where persona = v_p and borrado is null) >= 2000 then return jsonb_build_object('ok', false, 'motivo', 'demasiados'); end if;
    insert into privado.pra_saber(persona, tipo, nombre, texto, fuente)
    values (v_p, p->>'tipo', v_n, privado.pra_txt(p->>'texto', 4000), case when p->>'fuente' = 'claude' then 'claude' else 'yo' end) returning id into v_id;
  else
    update privado.pra_saber set tipo = p->>'tipo', nombre = v_n,
           texto = case when p ? 'texto' then privado.pra_txt(p->>'texto', 4000) else texto end, ts = now() where id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;

-- ───────── Chat con Claude ─────────
create or replace function public.pra_chat(p_k text, p_antes bigint default null) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); v_m jsonb; v_min bigint;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'ts', q.ts, 'rol', q.rol, 'texto', q.texto, 'fotos', q.fotos,
                                               'cambios', q.cambios, 'fuentes', q.fuentes) order by q.id), '[]'::jsonb), min(q.id)
    into v_m, v_min
    from (select c.* from privado.pra_chat c where c.persona = v_p and (p_antes is null or c.id < p_antes) order by c.id desc limit 60) q;
  return jsonb_build_object('mensajes', v_m,
    'hay_mas', v_min is not null and exists (select 1 from privado.pra_chat c where c.persona = v_p and c.id < v_min));
end $f$;

-- Solo para la función «practica-claude» (rol de servicio): guardar un mensaje, con sus fotos.
create or replace function public.pra_chat_guarda(p_k text, p_rol text, p_texto text, p_fotos jsonb default '[]'::jsonb,
                                                  p_cambios jsonb default '[]'::jsonb, p_fuentes jsonb default '[]'::jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); v_id bigint; v_ts timestamptz; f jsonb; n int := 0; v_t text := btrim(coalesce(p_texto, ''));
begin
  p_fotos := case when jsonb_typeof(p_fotos) = 'array' then p_fotos else '[]'::jsonb end;
  if p_rol not in ('yo', 'claude') then return jsonb_build_object('ok', false, 'motivo', 'error'); end if;
  if v_t = '' and jsonb_array_length(p_fotos) = 0 then return jsonb_build_object('ok', false, 'motivo', 'vacio'); end if;
  if length(v_t) > 20000 or jsonb_array_length(p_fotos) > 3 then return jsonb_build_object('ok', false, 'motivo', 'grande'); end if;
  if p_rol = 'yo' and (select count(*) from privado.pra_chat where persona = v_p and rol = 'yo' and ts > now() - interval '24 hours') >= 200 then
    return jsonb_build_object('ok', false, 'motivo', 'ocupado');
  end if;
  for f in select * from jsonb_array_elements(p_fotos) loop
    if coalesce(f->>'tipo', '') not in ('image/jpeg', 'image/png', 'image/webp', 'image/gif')
       or length(coalesce(f->>'b64', '')) not between 100 and 4000000 or (f->>'b64') !~ '^[A-Za-z0-9+/]+=*$' then
      return jsonb_build_object('ok', false, 'motivo', 'grande');
    end if;
  end loop;
  insert into privado.pra_chat(persona, rol, texto, fotos, cambios, fuentes)
  values (v_p, p_rol, v_t, jsonb_array_length(p_fotos),
          case when jsonb_typeof(p_cambios) = 'array' then p_cambios else '[]'::jsonb end,
          case when jsonb_typeof(p_fuentes) = 'array' then p_fuentes else '[]'::jsonb end)
  returning id, ts into v_id, v_ts;
  for f in select * from jsonb_array_elements(p_fotos) loop
    insert into privado.pra_chat_fotos(chat, n, tipo, b64) values (v_id, n, f->>'tipo', f->>'b64'); n := n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'id', v_id, 'ts', v_ts);
end $f$;

-- Solo para «practica-claude»: todo lo que Claude necesita saber para contestar.
create or replace function public.pra_chat_contexto(p_k text, p_dia date default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); h date := _hoy(); d date := least(coalesce(p_dia, _hoy()), _hoy()); v_hoy jsonb; v_f bigint;
begin
  v_hoy := pra_hoy(p_k, d);
  -- fotos de hace poco (para poder seguir hablando de ellas): las del último mensaje con fotos, si es de la última hora
  select c.id into v_f from privado.pra_chat c where c.persona = v_p and c.rol = 'yo' and c.fotos > 0 and c.ts > now() - interval '60 minutes'
   order by c.id desc limit 1;
  return jsonb_build_object('persona', v_p, 'nombre', v_hoy->>'nombre', 'hoy', h, 'dia', d,
    'dia_semana', to_char(h, 'ID'), 'racha', v_hoy->'racha', 'energia', v_hoy->'energia', 'enfoque', v_hoy->'enfoque', 'nota_dia', v_hoy->'nota',
    'bloques', v_hoy->'bloques', 'agenda_dia', v_hoy->'agenda',
    'cuaderno', pra_saber(p_k),
    'libros', (select coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'titulo', l.titulo, 'autor', l.autor, 'estado', l.estado) order by l.id), '[]'::jsonb)
                 from privado.pra_libros l where l.persona = v_p and l.borrado is null),
    'proximos', (select coalesce(jsonb_agg(privado.pra_cita_json(q.a) order by (q.a).dia, (q.a).id), '[]'::jsonb) from (
                   select a from privado.pra_agenda a where a.persona = v_p and a.borrado is null and coalesce(a.hasta, a.dia) >= h
                    order by a.dia, a.hora nulls first, a.id limit 10) q),
    'maestro', (select jsonb_build_object('nombre', t.contenido->>'nombre', 'subtitulo', t.contenido->>'subtitulo')
                  from privado.pra_textos t where t.persona = v_p and t.clave = 'maestro'),
    'pedidos', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'ts', q.ts, 'texto', q.texto, 'estado', q.estado, 'respuesta', q.respuesta) order by q.id), '[]'::jsonb)
                  from (select * from privado.pra_pedidos where persona = v_p order by id desc limit 8) q),
    'historial', (select coalesce(jsonb_agg(jsonb_build_object('id', q.id, 'rol', q.rol, 'texto', q.texto, 'fotos', q.fotos, 'cambios', q.cambios, 'ts', q.ts) order by q.id), '[]'::jsonb)
                    from (select * from privado.pra_chat where persona = v_p order by id desc limit 16) q),
    'fotos_previas', (select coalesce(jsonb_agg(jsonb_build_object('chat', f.chat, 'tipo', f.tipo, 'b64', f.b64) order by f.n), '[]'::jsonb)
                        from privado.pra_chat_fotos f where f.chat = v_f));
end $f$;

-- Solo para «practica-claude»: un cambio de la propia app que Claude del chat no puede hacer; lo recoge Code.
create or replace function public.pra_pedido(p_k text, p_texto text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k); v_id bigint; v_t text := privado.pra_txt(p_texto, 3000);
begin
  if v_t is null then return jsonb_build_object('ok', false, 'motivo', 'texto'); end if;
  if (select count(*) from privado.pra_pedidos where persona = v_p and hecho is null) >= 30 then return jsonb_build_object('ok', false, 'motivo', 'demasiados'); end if;
  insert into privado.pra_pedidos(persona, texto) values (v_p, v_t) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;

-- Para Code: dar por hecho (o contestar) un pedido de cambio y avisar al móvil.
create or replace function privado.pra_pedido_hecho(p_id bigint, p_respuesta text, p_estado text default 'hecho') returns text
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare q privado.pra_pedidos;
begin
  update privado.pra_pedidos set estado = coalesce(p_estado, 'hecho'), respuesta = btrim(p_respuesta), hecho = now() where id = p_id returning * into q;
  if not found then return 'no existe'; end if;
  insert into privado.pra_chat(persona, rol, texto) values (q.persona, 'claude', '🛠 ' || btrim(coalesce(p_respuesta, 'Hecho.')));
  perform privado.pra_ntfy(q.persona, 'Mi práctica', left(btrim(coalesce(p_respuesta, 'Cambio hecho.')), 200));
  return 'hecho';
end $f$;

-- ───────── Resumen de la noche, ahora con la energía y lo que falta ─────────
create or replace function privado.pra_resumen_txt(p_persona text, p_dia date, p_tot int, p_pend int, p_txt text) returns text
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare e jsonb := privado.pra_energia(p_persona, p_dia); f text; s text := '';
begin
  select string_agg(x, ', ') into f from jsonb_array_elements_text(e->'falta') x;
  if extract(isodow from p_dia) = 7 then
    s := ' Semana: ' || (e->'semana'->>'pct') || ' %' || coalesce(', más flojo: ' || (e->'semana'->>'flojo'), '') || '.';
  end if;
  return 'Energía ' || (e->>'pct') || ' %. '
      || case when p_pend = 0 then 'Todo hecho (' || p_tot || ').' else 'Te quedan ' || p_pend || ' de ' || p_tot || ': ' || left(coalesce(p_txt, ''), 250) || '.' end
      || coalesce(' Falta energía en: ' || f || '.', '') || s;
end $f$;

do $p$
declare d text; viejo text := $v$case when v_pend = 0 then 'Completa: ' || v_tot || ' de ' || v_tot || '.' else 'Te quedan ' || v_pend || ' de ' || v_tot || ': ' || left(v_txt, 400) end$v$;
begin
  d := pg_get_functiondef('privado.pra_reloj()'::regprocedure);
  if position('pra_resumen_txt' in d) = 0 then
    if position(viejo in d) = 0 then raise exception 'pra_reloj: no encuentro el texto del resumen'; end if;
    execute replace(d, viejo, 'privado.pra_resumen_txt(p.id, h, v_tot, v_pend, v_txt)');
  end if;
end $p$;

-- ───────── Permisos ─────────
do $g$
declare f text;
begin
  -- las de la app (el móvil autorizado)
  foreach f in array array['pra_hoy(text, date)', 'pra_bloque(text, text, jsonb)', 'pra_mes(text, text)', 'pra_enfoque(text, jsonb)',
    'pra_saber(text)', 'pra_saber_poner(text, jsonb)', 'pra_chat(text, bigint)'] loop
    execute format('revoke all on function public.%s from public', f);
    execute format('grant execute on function public.%s to anon, authenticated, service_role', f);
  end loop;
  -- las que solo usa la función «practica-claude»
  foreach f in array array['pra_chat_guarda(text, text, text, jsonb, jsonb, jsonb)', 'pra_chat_contexto(text, date)', 'pra_pedido(text, text)',
    'pra_bloque_nuevo(text, jsonb)'] loop
    execute format('revoke all on function public.%s from public, anon, authenticated', f);
    execute format('grant execute on function public.%s to service_role', f);
  end loop;
  -- las que ya había y que el chat también usa
  foreach f in array array['_pra(text)', 'pra_anota(text, date, bigint, numeric, boolean, text)', 'pra_nota_dia(text, date, text)', 'pra_ejercicio(text, jsonb)',
    'pra_cuentas(text, integer)', 'pra_cita(text, jsonb)', 'pra_libros(text)', 'pra_libro(text, jsonb)', 'pra_apunte(text, jsonb)',
    'pra_maestro(text)', 'pra_archivo(text)'] loop
    execute format('grant execute on function public.%s to service_role', f);
  end loop;
  foreach f in array array['pra_centros()', 'pra_pct(numeric, numeric, boolean)', 'pra_energia(text, date)', 'pra_pedido_hecho(bigint, text, text)',
    'pra_resumen_txt(text, date, integer, integer, text)'] loop
    execute format('revoke all on function privado.%s from public, anon, authenticated', f);
  end loop;
end $g$;
