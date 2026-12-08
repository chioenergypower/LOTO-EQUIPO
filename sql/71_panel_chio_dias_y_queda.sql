-- 71 · Panel de Chio · Equipo: Recepción por días y «Queda por pagar» con su OK (08/12/2026)
-- Pedido de Chio 08/12: Recepción cobra por día trabajado (con otro precio los viernes), y en lugar de «resto»
--   sale «Queda por pagar» con un OK que lo deja como pagado.
-- CAMBIO DE ESTRUCTURA (solo añade; no se borra ni se cambia nada de lo que hay):
--   · privado.rec_dias    → un renglón por persona de Recepción y día en que abre la app (día trabajado).
--                           Chio puede quitar o añadir días desde su panel (no se borra: se marca «quitado»).
--   · privado.chio_pagos  → cada vez que Chio toca «OK, pagado» (persona, mes, importe). Deshacer = se marca «anulado».
--   · ajustes.pago_recepcion → {"<persona>": {"dia": N, "viernes": N}}. Solo sale en Equipo quien esté aquí.
--     (Los nombres y los importes se cargan aparte: NO van en este repositorio, que es público.)
-- Cambia: privado.app_latido (además del latido, apunta el día en rec_dias si la app es Recepción);
--         public.chio_equipo (devuelve días, queda y pagado; ya no devuelve «resto»).
-- Nuevas: privado.chio_equipo_mes(mes), public.chio_pagado(p_k, persona, mes, si), public.chio_dia(p_k, persona, fecha, si).
-- Los días anteriores se rellenaron aparte, con el rastro de uso de la app (no va en el repositorio).
-- DESHACER: volver a aplicar sql/70 (chio_equipo) y quitar el «if found…» de privado.app_latido; las tablas pueden quedarse.

create table if not exists privado.rec_dias (
  persona text not null,
  fecha   date not null,
  primera timestamptz not null default now(),
  origen  text not null default 'app',
  quitado boolean not null default false,
  primary key (persona, fecha)
);
alter table privado.rec_dias enable row level security;
comment on table privado.rec_dias is 'Días trabajados en Recepción: el día que la persona abre la app. Chio puede quitar o añadir días desde su panel.';

create table if not exists privado.chio_pagos (
  id      bigserial primary key,
  persona text not null,
  mes     text not null check (mes ~ '^\d{4}-\d{2}$'),
  importe numeric not null check (importe > 0),
  cuando  timestamptz not null default now(),
  anulado timestamptz
);
alter table privado.chio_pagos enable row level security;
create index if not exists chio_pagos_mes on privado.chio_pagos (mes, persona);
comment on table privado.chio_pagos is 'Lo que Chio marca como pagado (botón «OK, pagado» de Equipo, en su panel).';

insert into public.ajustes (clave, valor) values ('pago_recepcion', '{}'::jsonb)
on conflict (clave) do nothing;

-- (Relleno inicial de privado.rec_dias: hecho aparte, fuera del repositorio.)

create or replace function privado.app_latido(p_persona text, p_app text)
returns void
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare h date := _hoy();
begin
  insert into privado.latidos as l (tarea, ultima_vez, estado, detalle)
  values ('app:' || p_app || ':' || p_persona, now(), 'ok', jsonb_build_object('dia', h, 'primera', now(), 'cargas', 1))
  on conflict (tarea) do update set ultima_vez = now(),
         detalle = case when l.detalle ->> 'dia' = h::text
                        then jsonb_set(l.detalle, '{cargas}', to_jsonb(coalesce((l.detalle ->> 'cargas')::int, 0) + 1))
                        else jsonb_build_object('dia', h, 'primera', now(), 'cargas', 1) end
   where l.ultima_vez < now() - interval '50 seconds' or l.detalle ->> 'dia' is distinct from h::text;
  if found and p_app = 'recepcion' then
    insert into privado.rec_dias (persona, fecha) values (p_persona, h) on conflict do nothing;
  end if;
exception when others then null;
end $fn$;

-- Un mes, persona a persona: limpieza y mantenimiento (reloj × precio por hora) y Recepción (días × precio por día).
create or replace function privado.chio_equipo_mes(m date)
returns jsonb
language plpgsql stable security definer
set search_path to 'public', 'privado'
as $fn$
declare r jsonb := privado.resumen_mes(m); mm text := to_char(m, 'YYYY-MM'); h date := _hoy(); cfg jsonb; pers jsonb;
begin
  select valor into cfg from ajustes where clave = 'pago_recepcion';
  cfg := coalesce(cfg, '{}'::jsonb);
  select coalesce(jsonb_agg(y.j order by y.ord, y.nombre), '[]') into pers from (
    select x.ord, x.nombre,
           x.j || jsonb_build_object('nomina', n.nomina, 'pagado', pg.total, 'pagado_cuando', pg.cuando,
                    'queda', round(coalesce(x.euros, 0) - coalesce(n.nomina, 0) - coalesce(pg.total, 0), 2)) as j
      from (
        select 1 as ord, l->>'id' as id, l->>'nombre' as nombre, (l->>'euros')::numeric as euros, (l->>'horas')::numeric as horas,
               jsonb_build_object('id', l->>'id', 'nombre', l->>'nombre', 'rol', 'limpieza',
                 'horas', (l->>'horas')::numeric, 'euros', (l->>'euros')::numeric, 'dias', (l->>'dias_reloj')::int,
                 'pisos', (l->>'pisos')::int, 'sin_cerrar', (l->>'dias_sin_cerrar')::int, 'precio', (r->>'tarifa_limpieza')::numeric) as j
          from jsonb_array_elements(r->'limpieza') l
        union all
        select 2, t->>'id', t->>'nombre', (t->>'euros')::numeric, round((t->>'minutos')::numeric / 60, 2),
               jsonb_build_object('id', t->>'id', 'nombre', t->>'nombre', 'rol', 'mantenimiento',
                 'horas', round((t->>'minutos')::numeric / 60, 2), 'euros', (t->>'euros')::numeric, 'dias', (t->>'dias')::int,
                 'pisos', null, 'sin_cerrar', (t->>'dias_sin_cerrar')::int, 'precio', (r->>'pago_mantenimiento')::numeric)
          from jsonb_array_elements(r->'mantenimiento') t
        union all
        select 3, e.id, e.nombre, d.euros, null::numeric,
               jsonb_build_object('id', e.id, 'nombre', e.nombre, 'rol', 'recepcion', 'horas', null, 'euros', d.euros,
                 'dias', d.n, 'viernes', d.v, 'pisos', null, 'sin_cerrar', 0, 'precio', null,
                 'precio_dia', (cfg->e.id->>'dia')::numeric,
                 'precio_viernes', coalesce((cfg->e.id->>'viernes')::numeric, (cfg->e.id->>'dia')::numeric), 'lista', d.lista)
          from equipo e
          cross join lateral (
            select count(*)::int n, (count(*) filter (where extract(isodow from q.fecha) = 5))::int v,
                   coalesce(sum(case when extract(isodow from q.fecha) = 5
                                     then coalesce((cfg->e.id->>'viernes')::numeric, (cfg->e.id->>'dia')::numeric)
                                     else (cfg->e.id->>'dia')::numeric end), 0) euros,
                   coalesce(jsonb_agg(q.fecha order by q.fecha), '[]'::jsonb) lista
              from privado.rec_dias q
             where q.persona = e.id and not q.quitado and q.fecha >= m and q.fecha < (m + interval '1 month')::date and q.fecha <= h) d
         where cfg ? e.id
      ) x
      left join privado.chio_nominas n on n.persona = x.id and n.mes = mm
      left join lateral (select sum(p.importe) total, max(p.cuando) cuando from privado.chio_pagos p
                          where p.persona = x.id and p.mes = mm and p.anulado is null) pg on true
     where m = date_trunc('month', h)::date or coalesce(x.horas, 0) > 0 or coalesce(x.euros, 0) > 0 or n.nomina is not null or pg.total is not null
  ) y;
  return jsonb_build_object('mes', mm, 'hasta', r->'hasta', 'personas', pers,
    'horas',  (select coalesce(sum((p->>'horas')::numeric), 0) from jsonb_array_elements(pers) p),
    'euros',  (select coalesce(sum((p->>'euros')::numeric), 0) from jsonb_array_elements(pers) p),
    'nomina', (select sum((p->>'nomina')::numeric) from jsonb_array_elements(pers) p),
    'pagado', (select sum((p->>'pagado')::numeric) from jsonb_array_elements(pers) p),
    'queda',  (select coalesce(sum(greatest((p->>'queda')::numeric, 0)), 0) from jsonb_array_elements(pers) p));
end $fn$;
revoke all on function privado.chio_equipo_mes(date) from public, anon, authenticated;

-- Lectura: los tres últimos meses.
create or replace function public.chio_equipo(p_k text)
returns jsonb
language plpgsql stable security definer
set search_path to 'public', 'privado'
as $fn$
declare h date := _hoy(); meses jsonb := '[]'::jsonb; i int;
begin
  perform _chio(p_k);
  for i in 0..2 loop
    meses := meses || privado.chio_equipo_mes((date_trunc('month', h) - make_interval(months => i))::date);
  end loop;
  return jsonb_build_object('mes_actual', to_char(h, 'YYYY-MM'), 'meses', meses);
end $fn$;

-- «OK, pagado»: apunta como pagado lo que queda por pagar de esa persona en ese mes. Con p_si = false se deshace.
create or replace function public.chio_pagado(p_k text, p_persona text, p_mes text, p_si boolean default true)
returns jsonb
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare v numeric;
begin
  perform _chio(p_k);
  if p_mes is null or p_mes !~ '^\d{4}-\d{2}$' or not exists (select 1 from equipo e where e.id = p_persona) then
    return jsonb_build_object('ok', false, 'motivo', 'datos');
  end if;
  if not coalesce(p_si, true) then
    update privado.chio_pagos set anulado = now() where persona = p_persona and mes = p_mes and anulado is null;
    return jsonb_build_object('ok', true, 'quitado', found);
  end if;
  select (p->>'queda')::numeric into v
    from jsonb_array_elements(privado.chio_equipo_mes(to_date(p_mes || '-01', 'YYYY-MM-DD'))->'personas') p
   where p->>'id' = p_persona;
  if v is null then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  if v <= 0 then return jsonb_build_object('ok', false, 'motivo', 'nada'); end if;
  insert into privado.chio_pagos (persona, mes, importe) values (p_persona, p_mes, v);
  return jsonb_build_object('ok', true, 'importe', v);
end $fn$;

-- Quitar o añadir un día trabajado de Recepción (solo de quien cobra por días).
create or replace function public.chio_dia(p_k text, p_persona text, p_fecha date, p_si boolean)
returns jsonb
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare h date := _hoy();
begin
  perform _chio(p_k);
  if p_fecha is null or p_fecha > h or p_fecha < h - 120
     or not coalesce((select valor ? p_persona from ajustes where clave = 'pago_recepcion'), false) then
    return jsonb_build_object('ok', false, 'motivo', 'datos');
  end if;
  if coalesce(p_si, true) then
    insert into privado.rec_dias (persona, fecha, origen) values (p_persona, p_fecha, 'chio')
    on conflict (persona, fecha) do update set quitado = false;
  else
    update privado.rec_dias set quitado = true where persona = p_persona and fecha = p_fecha;
    if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  end if;
  return jsonb_build_object('ok', true);
end $fn$;

revoke all on function public.chio_equipo(text), public.chio_pagado(text, text, text, boolean), public.chio_dia(text, text, date, boolean) from public;
grant execute on function public.chio_equipo(text), public.chio_pagado(text, text, text, boolean), public.chio_dia(text, text, date, boolean) to anon, authenticated, service_role;
