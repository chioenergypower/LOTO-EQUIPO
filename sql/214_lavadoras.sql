-- 214 · Lavadoras (Chio 26/12/2026): quien tenga precio en ajustes.pago_lavadora apunta cuántas lavadoras pone cada día.
-- Se pagan aparte (fuera de la jornada) y se suman a su total del mes.
-- ajustes.pago_lavadora = {"<id>": {"precio": N, "preguntar": "AAAA-MM-DD"}}  (se pone directamente en la base; aquí no van nombres ni importes)
-- «preguntar»: día que la app le pregunta al abrir hasta que lo conteste.

create table if not exists privado.lavadoras (
  persona text not null,
  fecha date not null,
  cantidad int not null check (cantidad between 0 and 60),
  creado timestamptz not null default now(),
  actualizado timestamptz not null default now(),
  primary key (persona, fecha)
);
alter table privado.lavadoras enable row level security;
revoke all on privado.lavadoras from public, anon, authenticated;

-- Precio de una persona (null = no tiene lavadoras)
create or replace function privado.precio_lavadora(p text)
 returns numeric language sql stable security definer set search_path to 'public', 'privado'
as $f$ select nullif(a.valor->p->>'precio', '')::numeric from ajustes a where a.clave = 'pago_lavadora' $f$;

-- Lo que ve la persona en su app
create or replace function privado.lavadoras_json(p text, h date)
 returns jsonb language sql stable security definer set search_path to 'public', 'privado'
as $f$
  select case when privado.precio_lavadora(p) is not null then jsonb_build_object(
    'precio', privado.precio_lavadora(p),
    'hoy', coalesce((select l.cantidad from privado.lavadoras l where l.persona = p and l.fecha = h), 0),
    'mes', coalesce((select jsonb_agg(jsonb_build_object('fecha', l.fecha, 'cantidad', l.cantidad) order by l.fecha desc)
                       from privado.lavadoras l where l.persona = p and l.cantidad > 0
                        and l.fecha >= date_trunc('month', h)::date and l.fecha <= h), '[]'),
    'preguntar', (select x.d from (select nullif(a.valor->p->>'preguntar', '')::date d from ajustes a where a.clave = 'pago_lavadora') x
                   where x.d is not null and x.d < h and x.d >= date_trunc('month', h)::date - 31
                     and not exists (select 1 from privado.lavadoras l where l.persona = p and l.fecha = x.d))) end
$f$;

-- Apuntar (o corregir) las lavadoras de un día: hoy o los 7 días anteriores
create or replace function public.lavadoras_apuntar(p_k text, p_fecha date, p_cantidad int)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $f$
declare yo equipo; h date := _hoy();
begin
  yo := _quien(p_k);
  if privado.precio_lavadora(yo.id) is null then raise exception 'sin_lavadoras'; end if;
  if p_fecha is null or p_fecha > h or p_fecha < h - 7 then raise exception 'fecha_no_valida'; end if;
  if p_cantidad is null or p_cantidad < 0 or p_cantidad > 60 then raise exception 'cantidad_no_valida'; end if;
  insert into privado.lavadoras(persona, fecha, cantidad) values (yo.id, p_fecha, p_cantidad)
  on conflict (persona, fecha) do update set cantidad = excluded.cantidad, actualizado = now();
  return privado.lavadoras_json(yo.id, h);
end $f$;
revoke all on function public.lavadoras_apuntar(text, date, int) from public;
grant execute on function public.lavadoras_apuntar(text, date, int) to anon, authenticated;
revoke all on function privado.precio_lavadora(text) from public, anon, authenticated;
revoke all on function privado.lavadoras_json(text, date) from public, anon, authenticated;

do $$
declare d text; f text;
begin
  -- 1) mi_dia: dato «lavadoras»
  d := pg_get_functiondef('public.mi_dia(text)'::regprocedure);
  if position('lavadoras_json' in d) = 0 then
    f := '''jornada'', (select jsonb_build_object(''inicio''';
    if position(f in d) = 0 then raise exception 'mi_dia cambió'; end if;
    d := replace(d, f, '''lavadoras'', privado.lavadoras_json(yo.id, h),' || chr(10) || '    ' || f);
    execute d;
  end if;
  -- 2) resumen del mes (Recepción › Control, panel de Chio): euros de lavadoras sumados y aparte
  d := pg_get_functiondef('privado.resumen_mes(date)'::regprocedure);
  if position('privado.lavadoras' in d) = 0 then
    f := '''euros'', privado.euros_limpieza(e.id, d1, tope) + mv.euros,';
    if position(f in d) = 0 then raise exception 'resumen_mes cambió'; end if;
    d := replace(d, f, '''euros'', privado.euros_limpieza(e.id, d1, tope) + mv.euros + lv.euros,'
      || ' ''lavadoras'', case when lv.n > 0 then jsonb_build_object(''cantidad'', lv.n, ''precio'', lv.precio, ''euros'', lv.euros) end,');
    f := 'cross join lateral (select case when tope > d1 then privado._minutos_hechos(e.id, d1, tope) else 0 end as m) mh';
    if position(f in d) = 0 then raise exception 'resumen_mes cambió (mh)'; end if;
    d := replace(d, f, f || chr(10) || '          cross join lateral (select coalesce(sum(l.cantidad), 0) n, coalesce(privado.precio_lavadora(e.id), 0) precio,'
      || ' coalesce(sum(l.cantidad), 0) * coalesce(privado.precio_lavadora(e.id), 0) euros'
      || ' from privado.lavadoras l where l.persona = e.id and l.fecha >= d1 and l.fecha < tope) lv');
    execute d;
  end if;
end $$;
