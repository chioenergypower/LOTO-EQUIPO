-- 70 · Panel de Chio: pestaña «Equipo» (horas, precio por hora, lo ganado y la nómina de cada uno)
-- Pedido de Chio (08/12/2026): «un panel de trabajadores donde yo vea la contabilidad de cada uno…
--   que salga el total de cuántas horas llevan, del precio, lo que llevan ganado».
-- CAMBIO DE ESTRUCTURA (solo añade): tabla nueva privado.chio_nominas. No toca ni borra nada de lo que hay.
-- De dónde salen los números: privado.resumen_mes (la misma cuenta que ya enseña Control en Recepción).
-- DESHACER: drop function public.chio_equipo(text); drop function public.chio_nomina(text, text, text, numeric);
--           (la tabla privado.chio_nominas se puede dejar: no la usa nadie más).

create table if not exists privado.chio_nominas (
  persona     text not null,
  mes         text not null check (mes ~ '^\d{4}-\d{2}$'),
  nomina      numeric not null check (nomina >= 0),
  nota        text,
  actualizado timestamptz not null default now(),
  primary key (persona, mes)
);
alter table privado.chio_nominas enable row level security;
comment on table privado.chio_nominas is 'Lo que le llega en nómina a cada persona cada mes. Lo escribe Chio desde su panel (o Claude cuando ella se lo dicta).';

-- Lectura: los tres últimos meses, persona a persona.
create or replace function public.chio_equipo(p_k text)
returns jsonb
language plpgsql stable security definer
set search_path to 'public', 'privado'
as $fn$
declare h date := _hoy(); m date; r jsonb; meses jsonb := '[]'::jsonb; pers jsonb; i int; mm text;
begin
  perform _chio(p_k);
  for i in 0..2 loop
    m := (date_trunc('month', h) - make_interval(months => i))::date;
    mm := to_char(m, 'YYYY-MM');
    r := privado.resumen_mes(m);
    select coalesce(jsonb_agg(y.j order by y.ord, y.nombre), '[]') into pers from (
      select x.ord, x.nombre,
             x.j || jsonb_build_object('nomina', n.nomina,
                      'resto', case when n.nomina is not null and x.euros is not null then round(x.euros - n.nomina, 2) end) as j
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
          select 3, e.id, e.nombre, null::numeric, null::numeric,
                 jsonb_build_object('id', e.id, 'nombre', e.nombre, 'rol', 'recepcion', 'horas', null, 'euros', null,
                   'dias', null, 'pisos', null, 'sin_cerrar', 0, 'precio', null)
            from equipo e where e.rol = 'recepcion' and e.activo and e.nombre <> 'Chio'
        ) x
        left join privado.chio_nominas n on n.persona = x.id and n.mes = mm
       where i = 0 or coalesce(x.horas, 0) > 0 or n.nomina is not null
    ) y;
    meses := meses || jsonb_build_object('mes', mm, 'hasta', r->'hasta', 'personas', pers,
      'horas',  (select coalesce(sum((p->>'horas')::numeric), 0)  from jsonb_array_elements(pers) p),
      'euros',  (select coalesce(sum((p->>'euros')::numeric), 0)  from jsonb_array_elements(pers) p),
      'nomina', (select sum((p->>'nomina')::numeric) from jsonb_array_elements(pers) p),
      'resto',  (select sum((p->>'resto')::numeric)  from jsonb_array_elements(pers) p));
  end loop;
  return jsonb_build_object('mes_actual', to_char(h, 'YYYY-MM'), 'meses', meses);
end $fn$;

-- Escritura: Chio apunta (o quita, con importe vacío) la nómina de una persona en un mes.
create or replace function public.chio_nomina(p_k text, p_persona text, p_mes text, p_importe numeric default null)
returns jsonb
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
begin
  perform _chio(p_k);
  if p_mes is null or p_mes !~ '^\d{4}-\d{2}$' or not exists (select 1 from equipo e where e.id = p_persona) then
    return jsonb_build_object('ok', false, 'motivo', 'datos');
  end if;
  if p_importe is null then
    delete from privado.chio_nominas where persona = p_persona and mes = p_mes;
    return jsonb_build_object('ok', true, 'quitada', found);
  end if;
  if p_importe < 0 or p_importe > 100000 then return jsonb_build_object('ok', false, 'motivo', 'importe'); end if;
  insert into privado.chio_nominas (persona, mes, nomina) values (p_persona, p_mes, round(p_importe, 2))
  on conflict (persona, mes) do update set nomina = excluded.nomina, actualizado = now();
  return jsonb_build_object('ok', true);
end $fn$;

revoke all on function public.chio_equipo(text), public.chio_nomina(text, text, text, numeric) from public;
grant execute on function public.chio_equipo(text), public.chio_nomina(text, text, text, numeric) to anon, authenticated, service_role;
