-- 216 · Precios ICNEA: lectura automática y alarmas (SOLO LECTURA, no escribe nada en ICNEA)
-- Chio 27/12: «Sí» a leer cada 2 horas y avisar si algo está mal.
--  · cada 2 h (min 07): lee los próximos 120 días y revisa
--  · cada día 03:37: lee de 120 a 400 días y revisa
--  · alarmas a la tabla privado.icnea_precios_alarmas y al móvil de Chio (privado.avisar), una sola vez cada una

-- Ajustes: categoría de cada piso (de su nombre en ICNEA) y suelos SOLO para avisar (provisionales, no se mandan a ICNEA)
insert into ajustes(clave, valor) values
 ('precios_categoria', '{
  "Cabane":"1","Montaña":"1","Nieve":"1","Sunset":"1","Himalaya":"1","Nirvana":"1","Alma":"1","Lakhasmi":"1","Loto":"1","Hamsa":"1","Amanecer":"1","Mulhacén":"1","Suite Avalanch":"1","Atardecer":"1","Santa Fe":"1","Shiva":"1",
  "Cielo":"2","Laguna":"2","Nordkapp":"2","Ganesh":"2","Luna":"2","Sol":"2","Valle":"2","Copo":"2","Luz":"2","Guarida":"2","Silencio":"2","Horizonte":"2","Sierra de Mariola":"2","Sky Fall":"2","Dúplex de Valsaín":"2","Estrella":"2","Nature":"2","Atlas":"2",
  "Blessed":"3","Cumbres Blancas":"3","Iris":"3","Alpino":"3","Sunny":"3","Terralta":"3","Bellevue":"3","Aire":"3","Queen":"3",
  "Blossom":"LUX","Edén":"LUX"}'::jsonb),
 ('precios_alarma', '{"suelo":{"1":100,"2":100,"3":100,"LUX":250},"noches_fuertes":["12-24","12-31"],"bajada_pct":40}'::jsonb)
on conflict (clave) do nothing;

create table if not exists privado.icnea_precios_alarmas (
  apartamento text not null,
  dia date not null,
  tipo text not null,          -- suelo | bajada | vendida_barata | min1_fuerte | lectura
  detalle text,
  creada timestamptz not null default now(),
  avisada timestamptz,
  resuelta timestamptz,
  primary key (apartamento, dia, tipo)
);
alter table privado.icnea_precios_alarmas enable row level security;
revoke all on privado.icnea_precios_alarmas from public, anon, authenticated;

create or replace function privado.icnea_precios_revisar()
returns jsonb language plpgsql security definer set search_path = public, privado, extensions as $$
declare
  cfg jsonb := (select valor from ajustes where clave = 'precios_alarma');
  cat jsonb := (select valor from ajustes where clave = 'precios_categoria');
  h date := _hoy();
  nuevas int; txt text; r jsonb;
begin
  create temp table if not exists _al (apartamento text, dia date, tipo text, detalle text) on commit drop;
  truncate _al;

  -- precio de cada noche hoy (una tarifa por piso)
  with p as (
    select x.apartamento, x.dia, x.precio, x.estancia_minima, x.disponibles,
           coalesce((cfg->'suelo'->>(cat->>x.apartamento))::numeric, 100) suelo
      from privado.icnea_precios x
     where x.rate_id <> '' and x.dia >= h and x.apartamento <> 'KOMODIN'
  )
  insert into _al
  select apartamento, dia, 'suelo', 'libre a ' || precio || ' € (suelo ' || suelo || ' €)' from p
   where disponibles > 0 and precio < suelo
  union all
  select apartamento, dia, 'vendida_barata', 'vendida a ' || precio || ' €: si se cancela sale así' from p
   where disponibles = 0 and precio < suelo * 0.5
  union all
  select p.apartamento, p.dia, 'min1_fuerte', 'libre con mínimo 1 noche a ' || p.precio || ' €' from p
   where p.disponibles > 0 and p.estancia_minima = 1
     and to_char(p.dia, 'MM-DD') in (select jsonb_array_elements_text(cfg->'noches_fuertes'))
     -- no avisar si es una noche suelta entre dos ocupadas
     and not (exists (select 1 from p a where a.apartamento = p.apartamento and a.dia = p.dia - 1 and a.disponibles = 0)
          and exists (select 1 from p b where b.apartamento = p.apartamento and b.dia = p.dia + 1 and b.disponibles = 0));

  -- bajadas fuertes en las últimas 3 horas (noches libres)
  insert into _al
  select c.apartamento, c.dia, 'bajada', 'bajó de ' || c.precio_antes || ' a ' || c.precio_ahora || ' €'
    from privado.icnea_precios_cambios c
   where c.visto > now() - interval '3 hours' and c.dia >= h
     and c.precio_antes > 0 and c.precio_ahora < c.precio_antes * (1 - coalesce((cfg->>'bajada_pct')::numeric, 40) / 100)
     and coalesce(c.disponibles_ahora, 1) > 0;

  -- lectura con errores (una por día)
  insert into _al
  select 'TODOS', h, 'lectura', 'la última lectura de precios tuvo ' || (pisos - pisos_ok) || ' fallos'
    from privado.icnea_precios_lecturas
   where id = (select max(id) from privado.icnea_precios_lecturas) and pisos_ok < pisos;

  -- lo que ya no pasa, resuelto (las bajadas y la lectura se resuelven solas al día siguiente)
  update privado.icnea_precios_alarmas a set resuelta = now()
   where a.resuelta is null and a.tipo not in ('bajada', 'lectura')
     and not exists (select 1 from _al n where n.apartamento = a.apartamento and n.dia = a.dia and n.tipo = a.tipo);
  update privado.icnea_precios_alarmas set resuelta = now()
   where resuelta is null and tipo in ('bajada', 'lectura') and creada < now() - interval '1 day';

  -- nuevas (o que vuelven a pasar después de resueltas)
  with ins as (
    insert into privado.icnea_precios_alarmas as a (apartamento, dia, tipo, detalle)
    select distinct on (apartamento, dia, tipo) apartamento, dia, tipo, detalle from _al
    on conflict (apartamento, dia, tipo) do update
      set detalle = excluded.detalle, creada = now(), avisada = null, resuelta = null
      where a.resuelta is not null
    returning *
  ) select count(*) into nuevas from ins;

  -- un solo aviso al móvil de Chio con lo nuevo
  select string_agg(l, ' · ') into txt from (
    select case tipo when 'suelo' then '⚠️ Precio bajo' when 'vendida_barata' then '💸 Vendida muy barata'
                     when 'min1_fuerte' then '1️⃣ Mínimo 1 noche' when 'bajada' then '📉 Bajada fuerte' else '❗ Lectura' end
           || ': ' || string_agg(apartamento || ' ' || to_char(dia, 'DD/MM') || coalesce(' (' || detalle || ')', ''), ', ' order by dia, apartamento) l
      from privado.icnea_precios_alarmas where avisada is null and resuelta is null
     group by tipo) s;
  if txt is not null then
    r := privado.avisar('chio', 'Precios ICNEA · ' || txt, exists (select 1 from privado.icnea_precios_alarmas where avisada is null and resuelta is null and tipo in ('suelo', 'bajada')));
    update privado.icnea_precios_alarmas set avisada = now() where avisada is null and resuelta is null;
  end if;

  return jsonb_build_object('nuevas', nuevas, 'abiertas', (select count(*) from privado.icnea_precios_alarmas where resuelta is null), 'aviso', r);
end $$;

-- un ciclo: leer un tramo y revisar
create or replace function privado.icnea_precios_ciclo(p_largo boolean default false)
returns jsonb language plpgsql security definer set search_path = public, privado, extensions as $$
declare l jsonb; h date := _hoy();
begin
  if p_largo then l := privado.icnea_precios_leer(h + 120, h + 400);
  else l := privado.icnea_precios_leer(h, h + 119); end if;
  return jsonb_build_object('lectura', l - 'errores', 'errores', jsonb_array_length(coalesce(l->'errores', '[]'))) || jsonb_build_object('revision', privado.icnea_precios_revisar());
end $$;
revoke all on function privado.icnea_precios_revisar() from public, anon, authenticated;
revoke all on function privado.icnea_precios_ciclo(boolean) from public, anon, authenticated;

select cron.schedule('icnea-precios-2h', '7 */2 * * *', $c$set statement_timeout = '15min'; select privado.icnea_precios_ciclo(false);$c$);
select cron.schedule('icnea-precios-dia', '37 3 * * *', $c$set statement_timeout = '20min'; select privado.icnea_precios_ciclo(true);$c$);
