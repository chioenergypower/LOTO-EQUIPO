-- 207 · «Mi práctica»: pedidos del usuario del 19 y 20/12 (pra_pedidos 3, 4 y 5). Chio dio su OK para todo lo de esta app (09/12 y otra vez el 24/12).
-- 1) Elegir qué ejercicios hace: pra_ejercicios.elegido (sí por defecto). Los no elegidos se siguen viendo, pero no cuentan
--    para completar el día, la energía ni los avisos (salvo que ese día los marque como hechos).
-- 2) Pauta con letras: pra_ejercicios.pauta (p. ej. «9 rep, lento»), aparte del objetivo numérico.
-- 3) «Mantener»: pra_ejercicios.mantener = segundos que quiere aguantar la postura; pra_registro.segundos = lo que aguantó ese día.
--    Energía: con «Mantener» y segundos apuntados = media de repeticiones y tiempo; si no apunta segundos, solo las repeticiones.
-- Solo AÑADE columnas (nada se borra). pra_anota se rehace con un parámetro más (p_segundos).

alter table privado.pra_ejercicios add column if not exists elegido boolean not null default true;
alter table privado.pra_ejercicios add column if not exists pauta text;
alter table privado.pra_ejercicios add column if not exists mantener numeric;
alter table privado.pra_registro add column if not exists segundos numeric;

create or replace function privado.pra_pct2(p_obj numeric, p_cant numeric, p_hecho boolean, p_oseg numeric, p_seg numeric)
returns numeric language sql immutable as $$
  select case when not coalesce(p_hecho, false) then 0
              when coalesce(p_oseg, 0) > 0 and coalesce(p_seg, 0) > 0
                then (privado.pra_pct(p_obj, p_cant, p_hecho) + least(p_seg / p_oseg, 1)) / 2
              else privado.pra_pct(p_obj, p_cant, p_hecho) end $$;
revoke all on function privado.pra_pct2(numeric, numeric, boolean, numeric, numeric) from public, anon, authenticated;

-- ¿cuenta este ejercicio ese día? activo y elegido (y ya existía), o lo hizo ese día
create or replace function privado.pra_cuenta(p_activo boolean, p_elegido boolean, p_creado timestamptz, p_dia date,
                                              p_hecho boolean, p_cant numeric, p_seg numeric)
returns boolean language sql immutable as $$
  select (coalesce(p_activo, false) and coalesce(p_elegido, true) and (p_creado at time zone 'Europe/Madrid')::date <= p_dia)
      or coalesce(p_hecho, false) or coalesce(p_cant, 0) > 0 or coalesce(p_seg, 0) > 0 $$;
revoke all on function privado.pra_cuenta(boolean, boolean, timestamptz, date, boolean, numeric, numeric) from public, anon, authenticated;

create or replace function privado.pra_energia(p_persona text, p_dia date)
 returns jsonb language sql stable security definer set search_path to 'public', 'privado'
as $function$
  with ex as (
    select b.plano, b.centro, privado.pra_pct2(e.objetivo, r.cantidad, r.hecho, e.mantener, r.segundos) p
      from privado.pra_ejercicios e join privado.pra_bloques b on b.persona = e.persona and b.id = e.bloque
      left join privado.pra_registro r on r.persona = e.persona and r.dia = p_dia and r.ejercicio = e.id
     where e.persona = p_persona and privado.pra_cuenta(e.activo, e.elegido, e.creado, p_dia, r.hecho, r.cantidad, r.segundos)),
  sem as (
    select b.centro, privado.pra_pct2(e.objetivo, r.cantidad, r.hecho, e.mantener, r.segundos) p
      from generate_series((p_dia - 6)::timestamp, p_dia::timestamp, interval '1 day') g(d)
      join privado.pra_ejercicios e on e.persona = p_persona
      join privado.pra_bloques b on b.persona = e.persona and b.id = e.bloque
      left join privado.pra_registro r on r.persona = e.persona and r.dia = g.d::date and r.ejercicio = e.id
     where privado.pra_cuenta(e.activo, e.elegido, e.creado, g.d::date, r.hecho, r.cantidad, r.segundos)),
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
$function$;

create or replace function public.pra_hoy(p_k text, p_dia date default null::date)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare v_p text := _pra(p_k); h date := _hoy(); d date := coalesce(p_dia, _hoy()); v_racha int; res jsonb; pe privado.pra_personas;
begin
  update privado.pra_dispositivos set visto = now()
   where hash = encode(sha256(convert_to(p_k, 'UTF8')), 'hex') and (visto is null or visto < now() - interval '10 minutes');
  select * into pe from privado.pra_personas where id = v_p;
  with ds as (select distinct r.dia from privado.pra_registro r where r.persona = v_p and (r.hecho or r.cantidad > 0 or coalesce(r.segundos, 0) > 0) and r.dia <= h),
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
            select jsonb_agg(jsonb_build_object('id', e.id, 'nombre', e.nombre, 'como', e.como, 'pauta', e.pauta, 'unidad', e.unidad, 'objetivo', e.objetivo,
                       'mantener', e.mantener, 'elegido', e.elegido,
                       'hora', to_char(e.hora, 'HH24:MI'), 'activo', e.activo, 'cantidad', coalesce(r.cantidad, 0), 'segundos', r.segundos,
                       'hecho', coalesce(r.hecho, false), 'nota', r.nota,
                       'pct', round(privado.pra_pct2(e.objetivo, r.cantidad, r.hecho, e.mantener, r.segundos) * 100)::int,
                       'cuenta', privado.pra_cuenta(e.activo, e.elegido, e.creado, d, r.hecho, r.cantidad, r.segundos))
                     order by e.orden, e.id) lista,
                   count(*) total, count(*) filter (where coalesce(r.hecho, false)) hechos,
                   round(avg(privado.pra_pct2(e.objetivo, r.cantidad, r.hecho, e.mantener, r.segundos))
                         filter (where privado.pra_cuenta(e.activo, e.elegido, e.creado, d, r.hecho, r.cantidad, r.segundos)) * 100)::int pct,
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
end $function$;

drop function if exists public.pra_anota(text, date, bigint, numeric, boolean, text);
create function public.pra_anota(p_k text, p_dia date, p_ejercicio bigint, p_cantidad numeric default null, p_hecho boolean default null,
                                 p_nota text default null, p_segundos numeric default null)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare v_p text := _pra(p_k); h date := _hoy(); v_c numeric; v_h boolean; v_s numeric;
begin
  if p_dia is null or p_dia > h then return jsonb_build_object('ok', false, 'motivo', 'futuro'); end if;
  if not exists (select 1 from privado.pra_ejercicios where id = p_ejercicio and persona = v_p) then
    return jsonb_build_object('ok', false, 'motivo', 'no_existe');
  end if;
  if p_cantidad is not null and (p_cantidad < 0 or p_cantidad > 100000) then return jsonb_build_object('ok', false, 'motivo', 'cantidad'); end if;
  if p_segundos is not null and (p_segundos < 0 or p_segundos > 86400) then return jsonb_build_object('ok', false, 'motivo', 'cantidad'); end if;
  insert into privado.pra_registro as g (persona, dia, ejercicio, cantidad, hecho, nota, segundos)
  values (v_p, p_dia, p_ejercicio, coalesce(p_cantidad, 0),
          coalesce(p_hecho, coalesce(p_cantidad, 0) > 0 or coalesce(p_segundos, 0) > 0), privado.pra_txt(p_nota, 1000), p_segundos)
  on conflict (persona, dia, ejercicio) do update set
    cantidad = coalesce(p_cantidad, g.cantidad),
    segundos = coalesce(p_segundos, g.segundos),
    hecho = coalesce(p_hecho,
                     case when p_cantidad is not null then p_cantidad > 0 or coalesce(coalesce(p_segundos, g.segundos), 0) > 0
                          when coalesce(p_segundos, 0) > 0 then true
                          else g.hecho end),
    nota = case when p_nota is null then g.nota else privado.pra_txt(p_nota, 1000) end, ts = now()
  returning g.cantidad, g.hecho, g.segundos into v_c, v_h, v_s;
  return jsonb_build_object('ok', true, 'cantidad', v_c, 'hecho', v_h, 'segundos', v_s);
end $function$;
revoke all on function public.pra_anota(text, date, bigint, numeric, boolean, text, numeric) from public;
grant execute on function public.pra_anota(text, date, bigint, numeric, boolean, text, numeric) to anon, authenticated, service_role;

create or replace function public.pra_ejercicio(p_k text, p jsonb)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare v_p text := _pra(p_k); v_id bigint; e privado.pra_ejercicios; v_b text; v_n text; v_u text; o1 int; o2 int; v_m numeric;
begin
  p := coalesce(p, '{}'::jsonb);
  v_id := case when (p->>'id') ~ '^[0-9]+$' then (p->>'id')::bigint end;
  v_m := case when p ? 'mantener' then privado.pra_num(p->>'mantener') end;
  if v_m is not null and v_m > 86400 then return jsonb_build_object('ok', false, 'motivo', 'mantener'); end if;
  if v_m is not null and v_m <= 0 then v_m := null; end if;
  if v_id is null then
    v_b := p->>'bloque'; v_n := btrim(coalesce(p->>'nombre', ''));
    select unidad into v_u from privado.pra_bloques where persona = v_p and id = v_b;
    if not found then return jsonb_build_object('ok', false, 'motivo', 'bloque'); end if;
    if length(v_n) not between 1 and 120 then return jsonb_build_object('ok', false, 'motivo', 'nombre'); end if;
    if (select count(*) from privado.pra_ejercicios where persona = v_p and activo) >= 300 then return jsonb_build_object('ok', false, 'motivo', 'demasiados'); end if;
    if (p->>'unidad') in ('min', 'rep', 'veces') then v_u := p->>'unidad'; end if;
    insert into privado.pra_ejercicios(persona, bloque, nombre, como, pauta, unidad, objetivo, mantener, hora, orden, elegido)
    values (v_p, v_b, v_n, privado.pra_txt(p->>'como', 2000), privado.pra_txt(p->>'pauta', 200), v_u, privado.pra_num(p->>'objetivo'), v_m,
            privado.pra_hora(p->>'hora'),
            coalesce((select max(orden) from privado.pra_ejercicios where persona = v_p and bloque = v_b), 0) + 1,
            coalesce((p->>'elegido')::boolean, true))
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
    pauta = case when p ? 'pauta' then privado.pra_txt(p->>'pauta', 200) else pauta end,
    unidad = case when (p->>'unidad') in ('min', 'rep', 'veces') then p->>'unidad' else unidad end,
    objetivo = case when p ? 'objetivo' then privado.pra_num(p->>'objetivo') else objetivo end,
    mantener = case when p ? 'mantener' then v_m else mantener end,
    hora = case when p ? 'hora' then privado.pra_hora(p->>'hora') else hora end,
    elegido = case when p ? 'elegido' then coalesce((p->>'elegido')::boolean, elegido) else elegido end,
    activo = case when p ? 'activo' then coalesce((p->>'activo')::boolean, activo) else activo end
  where id = v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $function$;

create or replace function public.pra_mes(p_k text, p_mes text default null::text)
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado'
as $function$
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
               left join lateral (select count(*) filter (where r.hecho or r.cantidad > 0 or coalesce(r.segundos, 0) > 0) hechos,
                                         sum(r.cantidad) filter (where e.unidad = 'min') min
                                    from privado.pra_registro r join privado.pra_ejercicios e on e.id = r.ejercicio
                                   where r.persona = v_p and r.dia = g.d::date) s on true
               left join lateral (select round(avg(privado.pra_pct2(e.objetivo, r.cantidad, r.hecho, e.mantener, r.segundos)) * 100)::int pct
                                    from privado.pra_ejercicios e
                                    left join privado.pra_registro r on r.persona = v_p and r.dia = g.d::date and r.ejercicio = e.id
                                   where e.persona = v_p and g.d::date <= h
                                     and privado.pra_cuenta(e.activo, e.elegido, e.creado, g.d::date, r.hecho, r.cantidad, r.segundos)) q on true),
    'tabla', (select coalesce(jsonb_agg(jsonb_build_object('bloque', b.id, 'bloque_nombre', b.nombre, 'plano', b.plano, 'id', e.id, 'nombre', e.nombre,
                      'unidad', e.unidad, 'activo', e.activo, 'elegido', e.elegido, 'mantener', e.mantener,
                      'total', coalesce(t.total, 0), 'seg', t.seg, 'dias', coalesce(t.dias, 0),
                      'celdas', coalesce(t.celdas, '{}'::jsonb)) order by b.orden, e.orden, e.id), '[]'::jsonb)
                from privado.pra_ejercicios e join privado.pra_bloques b on b.persona = e.persona and b.id = e.bloque
                left join lateral (select sum(r.cantidad) total, sum(r.segundos) seg,
                                          count(*) filter (where r.hecho or r.cantidad > 0 or coalesce(r.segundos, 0) > 0) dias,
                                          jsonb_object_agg((extract(day from r.dia)::int)::text, jsonb_build_array(r.cantidad, r.hecho, r.segundos)) celdas
                                     from privado.pra_registro r where r.ejercicio = e.id and r.dia >= m0 and r.dia < m1) t on true
               where e.persona = v_p and (e.activo or coalesce(t.dias, 0) > 0)),
    'agenda', (select coalesce(jsonb_agg(privado.pra_cita_json(a) order by a.dia, a.hora nulls first, a.id), '[]'::jsonb) from privado.pra_agenda a
                where a.persona = v_p and a.borrado is null and a.dia < m1 and coalesce(a.hasta, a.dia) >= m0),
    'proximos', (select coalesce(jsonb_agg(privado.pra_cita_json(q.a) order by (q.a).dia, (q.a).hora nulls first, (q.a).id), '[]'::jsonb) from (
                   select a from privado.pra_agenda a where a.persona = v_p and a.borrado is null and coalesce(a.hasta, a.dia) >= h
                    order by a.dia, a.hora nulls first, a.id limit 15) q));
end $function$;

create or replace function public.pra_cuentas(p_k text, p_anio integer default null::integer)
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado'
as $function$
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
                          where r.persona = v_p and r.dia >= y0 and r.dia < y1 and (r.hecho or r.cantidad > 0 or coalesce(r.segundos, 0) > 0) group by 1) s on s.mm = m.m),
    'filas', (select coalesce(jsonb_agg(jsonb_build_object('bloque', b.id, 'bloque_nombre', b.nombre, 'plano', b.plano, 'grupo', b.grupo, 'id', e.id,
                      'nombre', e.nombre, 'unidad', e.unidad, 'activo', e.activo, 'elegido', e.elegido, 'total', coalesce(t.total, 0), 'seg', t.seg,
                      'dias', coalesce(t.dias, 0), 'meses', t.meses, 'segs', t.segs) order by b.orden, e.orden, e.id), '[]'::jsonb)
                from privado.pra_ejercicios e join privado.pra_bloques b on b.persona = e.persona and b.id = e.bloque
                left join lateral (select sum(s.c) total, sum(s.sg) seg, sum(s.n) dias, jsonb_agg(coalesce(s.c, 0) order by m.m) meses,
                                          jsonb_agg(coalesce(s.sg, 0) order by m.m) segs
                                     from generate_series(1, 12) m(m)
                                     left join (select extract(month from r.dia)::int mm, sum(r.cantidad) c, sum(r.segundos) sg,
                                                       count(*) filter (where r.hecho or r.cantidad > 0 or coalesce(r.segundos, 0) > 0) n
                                                  from privado.pra_registro r where r.ejercicio = e.id and r.dia >= y0 and r.dia < y1 group by 1) s on s.mm = m.m) t on true
               where e.persona = v_p and (e.activo or coalesce(t.dias, 0) > 0)));
end $function$;

-- Avisos del móvil y resumen de la noche: solo los ejercicios elegidos
do $$
declare d text := pg_get_functiondef('privado.pra_reloj()'::regprocedure);
begin
  if position('e.elegido' in d) = 0 then
    execute replace(d, 'e.activo', 'e.activo and e.elegido');
  end if;
end $$;

notify pgrst, 'reload schema';
