-- 215 · Precios de ICNEA leídos por la API (26/12/2026). SOLO LECTURA: no cambia nada en ICNEA.
-- privado.icnea_precios          = cómo está cada noche de cada piso en ICNEA, según la última lectura (precio por tarifa, estancia mínima, disponibles)
-- privado.icnea_precios_cambios  = cada vez que una lectura ve un precio, estancia mínima o disponibilidad distintos a la anterior
-- privado.icnea_precios_lecturas = cada lectura (cuándo, qué fechas, cuántos pisos, errores)
-- Se lee con: select privado.icnea_precios_leer();   (o con una lista de pisos y fechas)

create table if not exists privado.icnea_precios_lecturas (
  id bigserial primary key,
  empezada timestamptz not null default now(),
  terminada timestamptz,
  desde date not null, hasta date not null,
  pisos int, pisos_ok int, filas int, cambios int,
  resultado jsonb
);
create table if not exists privado.icnea_precios (
  apartamento text not null,
  dia date not null,
  rate_id text not null default '',
  rate_label text, personas int, room_id text,
  precio numeric, descuento numeric, estancia_minima int,
  cerrado_llegada boolean, cerrado_salida boolean, no_reembolsable boolean,
  disponibles int, moneda text,
  lectura bigint, leido timestamptz not null default now(),
  primary key (apartamento, dia, rate_id)
);
create table if not exists privado.icnea_precios_cambios (
  id bigserial primary key,
  visto timestamptz not null default now(),
  lectura bigint,
  apartamento text not null, dia date not null, rate_id text not null,
  precio_antes numeric, precio_ahora numeric,
  estancia_antes int, estancia_ahora int,
  disponibles_antes int, disponibles_ahora int
);
create index if not exists icnea_precios_cambios_piso on privado.icnea_precios_cambios (apartamento, dia);
alter table privado.icnea_precios_lecturas enable row level security;
alter table privado.icnea_precios enable row level security;
alter table privado.icnea_precios_cambios enable row level security;
revoke all on privado.icnea_precios_lecturas, privado.icnea_precios, privado.icnea_precios_cambios from public, anon, authenticated;

-- La llama SOLO la función Edge icnea-precios-leer (con la clave de servidor)
create or replace function public.icnea_precios_guardar(p_lectura bigint, p_apartamento text, p_moneda text, p_filas jsonb)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $f$
declare n int; c int;
begin
  if not exists (select 1 from apartamentos where id = p_apartamento) then raise exception 'piso desconocido'; end if;
  drop table if exists _f;
  create temp table _f on commit drop as
    select p_apartamento apartamento, (x->>'dia')::date dia, coalesce(x->>'rate_id', '') rate_id, nullif(x->>'rate_label', '') rate_label,
           (x->>'personas')::int personas, nullif(x->>'room_id', '') room_id, (x->>'precio')::numeric precio, (x->>'descuento')::numeric descuento,
           (x->>'estancia_minima')::int estancia_minima, (x->>'cerrado_llegada')::boolean cerrado_llegada, (x->>'cerrado_salida')::boolean cerrado_salida,
           (x->>'no_reembolsable')::boolean no_reembolsable, (x->>'disponibles')::int disponibles
      from jsonb_array_elements(coalesce(p_filas, '[]')) x;
  -- si ICNEA repite la misma tarifa en el mismo día, se queda una
  delete from _f a using _f b where a.ctid < b.ctid and a.dia = b.dia and a.rate_id = b.rate_id;
  insert into privado.icnea_precios_cambios(lectura, apartamento, dia, rate_id, precio_antes, precio_ahora, estancia_antes, estancia_ahora, disponibles_antes, disponibles_ahora)
  select p_lectura, f.apartamento, f.dia, f.rate_id, v.precio, f.precio, v.estancia_minima, f.estancia_minima, v.disponibles, f.disponibles
    from _f f join privado.icnea_precios v using (apartamento, dia, rate_id)
   where v.precio is distinct from f.precio or v.estancia_minima is distinct from f.estancia_minima or v.disponibles is distinct from f.disponibles;
  get diagnostics c = row_count;
  insert into privado.icnea_precios as t (apartamento, dia, rate_id, rate_label, personas, room_id, precio, descuento, estancia_minima,
         cerrado_llegada, cerrado_salida, no_reembolsable, disponibles, moneda, lectura, leido)
  select apartamento, dia, rate_id, rate_label, personas, room_id, precio, descuento, estancia_minima,
         cerrado_llegada, cerrado_salida, no_reembolsable, disponibles, nullif(p_moneda, ''), p_lectura, now() from _f
  on conflict (apartamento, dia, rate_id) do update set rate_label = excluded.rate_label, personas = excluded.personas, room_id = excluded.room_id,
         precio = excluded.precio, descuento = excluded.descuento, estancia_minima = excluded.estancia_minima, cerrado_llegada = excluded.cerrado_llegada,
         cerrado_salida = excluded.cerrado_salida, no_reembolsable = excluded.no_reembolsable, disponibles = excluded.disponibles,
         moneda = excluded.moneda, lectura = excluded.lectura, leido = excluded.leido;
  get diagnostics n = row_count;
  return jsonb_build_object('filas', n, 'cambios', c, 'dias', (select count(distinct dia) from _f));
end $f$;
revoke all on function public.icnea_precios_guardar(bigint, text, text, jsonb) from public, anon, authenticated;

-- Leer de ICNEA (solo lectura). Por defecto: todos los pisos con ICNEA, de hoy a 400 días. De 12 en 12 pisos.
create or replace function privado.icnea_precios_leer(p_desde date default null, p_hasta date default null, p_pisos text[] default null)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado', 'extensions'
as $f$
declare d1 date := coalesce(p_desde, _hoy()); d2 date := coalesce(p_hasta, coalesce(p_desde, _hoy()) + 400);
        v_id bigint; lote jsonb; r record; v_res jsonb; todos jsonb := '[]'; clave text; t1 date; t2 date;
begin
  if d2 < d1 or d2 > d1 + 550 then raise exception 'fechas no válidas'; end if;
  clave := (select decrypted_secret from vault.decrypted_secrets where name = 'reloj_clave');
  insert into privado.icnea_precios_lecturas(desde, hasta) values (d1, d2) returning id into v_id;
  perform http_set_curlopt('CURLOPT_TIMEOUT_MS', '140000');
  -- ICNEA no deja leer más de 3 meses de golpe: tramos de 80 días
  t1 := d1;
  while t1 <= d2 loop
  t2 := least(d2, t1 + 79);
  for lote in
    select jsonb_object_agg('3105' || a.icnea, a.id)
      from (select a.*, (row_number() over (order by a.id) - 1) / 12 g from apartamentos a
             where a.icnea is not null and (p_pisos is null or a.id = any(p_pisos))) a
     group by a.g order by a.g
  loop
    select * into r from http(('POST', 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/icnea-precios-leer',
      array[http_header('x-reloj-clave', clave)], 'application/json',
      jsonb_build_object('pisos', lote, 'desde', t1, 'hasta', t2, 'lectura', v_id)::text)::http_request);
    begin v_res := r.content::jsonb; exception when others then v_res := jsonb_build_object('ok', false, 'error', left(coalesce(r.content, ''), 200)); end;
    todos := todos || (select coalesce(jsonb_agg(x || jsonb_build_object('desde', t1, 'hasta', t2)), '[]') from jsonb_array_elements(
                 coalesce(v_res->'pisos', jsonb_build_array(jsonb_build_object('ok', false, 'error', v_res->>'error', 'lote', lote)))) x);
  end loop;
  t1 := t2 + 1;
  end loop;
  update privado.icnea_precios_lecturas set terminada = now(), pisos = jsonb_array_length(todos),
         pisos_ok = (select count(*) from jsonb_array_elements(todos) x where (x->>'ok')::boolean),
         filas = (select coalesce(sum((x->>'filas')::int), 0) from jsonb_array_elements(todos) x),
         cambios = (select coalesce(sum((x->>'cambios')::int), 0) from jsonb_array_elements(todos) x),
         resultado = todos
   where id = v_id;
  return (select to_jsonb(l) - 'resultado' || jsonb_build_object('errores',
            (select coalesce(jsonb_agg(x), '[]') from jsonb_array_elements(todos) x where not coalesce((x->>'ok')::boolean, false)))
            from privado.icnea_precios_lecturas l where l.id = v_id);
end $f$;
revoke all on function privado.icnea_precios_leer(date, date, text[]) from public, anon, authenticated;

-- 215b: la función Edge entra con la clave de servidor
grant execute on function public.icnea_precios_guardar(bigint, text, text, jsonb) to service_role;
