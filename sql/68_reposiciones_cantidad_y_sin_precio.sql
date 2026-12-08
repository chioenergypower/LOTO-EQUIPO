-- 68 · Reposiciones: precios de Chio, CANTIDAD, dudas (cuchillo / sartén) y aviso de lo que no tiene precio (08/12/2026)
--
-- Chio 08/12 (tarde): cafetera 15 €; tetera / hervidor 15 €; tendedero 25 €; sartén pequeña 8 €, mediana 10 €,
-- grande 15 €; tostadora 35 €; radiador de aceite 70 €; cuchillo de pelar patatas 2 €. «Cuando escriban cuchillo
-- tendrás tú que confirmar si es de comer o de cocinar.» «Lo de la cantidad, que le den a más o menos.»
-- «Si suben cosas que no tienen precio, que tú me lo preguntes.»
--
-- CAMBIO DE ESTRUCTURA (solo añade columnas; no borra ni cambia nada):
--   · reposiciones.cantidad (número, 1 por defecto): cuántas unidades se han puesto.
--   · reposiciones.falta_precio (texto): lo que NO está en la lista de precios (hay que preguntar el precio a Chio).
--   · reposiciones.duda (texto): lo que hay que confirmar con quien lo apuntó («cuchillo» o «sartén» sin decir cuál).
--   · precios_reposicion.duda (sí/no), .grupo (texto), .orden (número): para las preguntas y el orden de la lista.
--
-- Qué hace:
--   · Precios nuevos en la lista. «Sartén» y «Cuchillo» a secas quedan como DUDA: no llevan precio hasta saber cuál es.
--   · _repo_analiza(texto): parte el texto (comas, «y», «+»), saca cantidad y precio de cada cosa, y dice qué falta
--     y qué es duda (con la posición en el texto, para que la app pregunte «¿Qué cuchillo es?» y lo corrija).
--   · reposicion_v2 guarda cantidad, falta_precio y duda, y deja una nota a Claude si falta algo.
--   · repo_catalogo / repo_mirar: la lista y la comprobación para las apps (Limpieza y Recepción).
--   · privado.repo_precio_nuevo('Abrelatas', 3.00): Claude guarda el precio que diga Chio y se lo pone a lo pendiente.
--   · privado.repo_corregir(id, 'Cuchillo de cocina'): Claude corrige una duda.
--   · Reloj «repos-sin-precio» (cada 10 min, solo de 8:00 a 22:00): si hay algo sin precio, aviso al móvil de Chio.
--     Apagarlo: update ajustes set valor='false' where clave='repos_sin_precio_movil'.
-- Deshacer: volver a crear _precio_repo y reposicion_v2 como en sql/66; select cron.unschedule('repos-sin-precio').
-- Las columnas nuevas pueden quedarse.

alter table public.reposiciones add column if not exists cantidad integer not null default 1;
alter table public.reposiciones add column if not exists falta_precio text;
alter table public.reposiciones add column if not exists duda text;
alter table public.precios_reposicion add column if not exists duda boolean not null default false;
alter table public.precios_reposicion add column if not exists grupo text;
alter table public.precios_reposicion add column if not exists orden integer;

-- Precios que cambian
update public.precios_reposicion set precio = 15, actualizado = now(), origen = 'Chio 08/12'
 where objeto in ('Cafetera', 'Tetera / hervidor') and precio <> 15;

-- «Sartén» a secas: ahora es una duda (pequeña, mediana o grande)
update public.precios_reposicion set duda = true, grupo = 'sartén', actualizado = now(),
       origen = 'Chio 08/12: hay que decir si es pequeña, mediana o grande'
 where objeto = 'Sartén' and not duda;

-- «Cuchillo de comer» ya no se queda con cualquier «cuchillo»
update public.precios_reposicion set patron = '\mcuchillos? (de |para )?(comer|mesa)', grupo = 'cuchillo'
 where objeto = 'Cuchillo de comer';
update public.precios_reposicion set patron = '\mcuchillos? (de |para )?(la )?(cocinar|cocina|cortar)', grupo = 'cuchillo'
 where objeto = 'Cuchillo de cocina';
update public.precios_reposicion set patron = '\mradiador(es)?( de aceite)?' where objeto = 'Radiador de aceite' and patron is null;

insert into public.precios_reposicion (objeto, precio, actualizado, origen, patron, duda, grupo)
select v.objeto, v.precio, now(), v.origen, v.patron, v.duda, v.grupo
from (values
  ('Sartén pequeña', 8.00, 'Chio 08/12', '\msarten(es)? (de las |de la )?(muy )?(peque[ñn][a-zñ]*|chic[a-z]*)', false, 'sartén'),
  ('Sartén mediana', 10.00, 'Chio 08/12', '\msarten(es)? (de las |de la )?median[a-z]*', false, 'sartén'),
  ('Sartén grande', 15.00, 'Chio 08/12', '\msarten(es)? (de las |de la )?(muy )?grandes?', false, 'sartén'),
  ('Radiador de aceite', 70.00, 'Chio 08/12', '\mradiador(es)?( de aceite)?', false, null),
  ('Cuchillo de pelar patatas', 2.00, 'Chio 08/12', '\m(cuchillos? (de |para )?pelar( las)?( patatas?)?|pelador[a-z]*|pelapatatas|puntillas?)', false, 'cuchillo'),
  ('Cuchillo', 0.00, 'Chio 08/12: hay que decir si es de comer, de cocina o de pelar', '\mcuchillo[a-z]*', true, 'cuchillo')
) as v(objeto, precio, origen, patron, duda, grupo)
where not exists (select 1 from public.precios_reposicion p where p.objeto = v.objeto);

-- Orden en el que salen en las apps
update public.precios_reposicion p set orden = v.orden
from (values
  ('Plato', 10), ('Vaso', 20), ('Cuchara / cucharita', 30), ('Tenedor', 40), ('Cuchillo de comer', 50),
  ('Cuchillo de cocina', 60), ('Cuchillo de pelar patatas', 70), ('Olla', 80), ('Olla pequeña / cacillo', 90),
  ('Sartén pequeña', 100), ('Sartén mediana', 110), ('Sartén grande', 120), ('Cafetera', 130),
  ('Tetera / hervidor', 140), ('Tostador', 150), ('Secador', 160), ('Tendedero', 170), ('Radiador de aceite', 180)
) as v(objeto, orden)
where p.objeto = v.objeto and p.orden is distinct from v.orden;

-- ───────── El análisis del texto ─────────
create or replace function public._repo_analiza(p_objeto text)
returns jsonb
language plpgsql stable
set search_path to 'public'
as $fn$
declare
  o text := coalesce(p_objeto, '');
  n text := lower(translate(coalesce(p_objeto, ''), 'áéíóúÁÉÍÓÚüÜ', 'aeiouAEIOUuU'));   -- misma longitud que «o»
  pieza text; s text; orig text; cur int := 1; ini int; izq int; pos int;
  c record; m text; mm text; l int; hay boolean;
  b_objeto text; b_precio numeric; b_duda boolean; b_grupo text;
  cant int; total numeric := 0; unidades int := 0; con_precio int := 0;
  falta text[] := '{}'; dud text[] := '{}'; dudas jsonb := '[]'; lineas jsonb := '[]'; ops jsonb;
begin
  for pieza in
    select t.p from regexp_split_to_table(n, '(,|;|\+|\n|\my\M|\me\M)') with ordinality as t(p, i) order by t.i
  loop
    ini := cur + strpos(substr(n, cur), pieza) - 1;
    cur := ini + length(pieza);
    s := btrim(pieza);
    continue when s = '';
    izq := length(pieza) - length(ltrim(pieza));
    orig := btrim(substr(o, ini, length(pieza)));

    cant := least(30, greatest(1, coalesce(
      substring(s from '^(\d{1,3})(?:\s*[x×])?(?:\s|$)')::int,
      case substring(s from '^(dos|tres|cuatro|cinco|seis|siete|ocho|nueve|diez|doce)\M')
        when 'dos' then 2 when 'tres' then 3 when 'cuatro' then 4 when 'cinco' then 5 when 'seis' then 6
        when 'siete' then 7 when 'ocho' then 8 when 'nueve' then 9 when 'diez' then 10 when 'doce' then 12 end,
      1)));

    hay := false; l := 0; mm := null;
    for c in select objeto, precio, duda, grupo, patron from precios_reposicion loop
      m := null;
      begin
        if c.patron is not null then
          m := substring(s from '(' || c.patron || ')');
        elsif strpos(s, lower(translate(split_part(c.objeto, ' /', 1), 'áéíóúÁÉÍÓÚ', 'aeiouAEIOU'))) > 0 then
          m := lower(translate(split_part(c.objeto, ' /', 1), 'áéíóúÁÉÍÓÚ', 'aeiouAEIOU'));
        end if;
      exception when others then m := null;      -- un patrón mal escrito no puede romper el guardado
      end;
      continue when m is null or length(m) = 0;
      if length(m) > l
         or (length(m) = l and hay and ((b_duda and not c.duda) or (b_duda = c.duda and c.precio > b_precio))) then
        l := length(m); mm := m; hay := true;
        b_objeto := c.objeto; b_precio := c.precio; b_duda := c.duda; b_grupo := c.grupo;
      end if;
    end loop;

    unidades := unidades + cant;
    if not hay then
      if s ~ '[a-zñ]{3}' then falta := falta || left(orig, 80); end if;
    elsif b_duda then
      pos := ini + izq + strpos(s, mm) - 1;
      select coalesce(jsonb_agg(p.objeto order by p.orden nulls last, p.objeto), '[]') into ops
        from precios_reposicion p where p.grupo = b_grupo and not p.duda;
      dudas := dudas || jsonb_build_object('pos', pos, 'len', length(mm), 'texto', substr(o, pos, length(mm)),
                                           'grupo', b_grupo, 'opciones', ops);
      dud := dud || (left(orig, 80) || ' (¿' || (select string_agg(x, ', ') from jsonb_array_elements_text(ops) x) || '?)');
    else
      total := total + b_precio * cant; con_precio := con_precio + 1;
      lineas := lineas || jsonb_build_object('objeto', b_objeto, 'cantidad', cant, 'precio', b_precio, 'importe', b_precio * cant);
    end if;
  end loop;

  return jsonb_build_object(
    'precio', case when con_precio > 0 then total end,
    'cantidad', greatest(1, unidades),
    'falta', to_jsonb(falta), 'dudas', dudas, 'dudas_texto', to_jsonb(dud), 'lineas', lineas);
end $fn$;

revoke all on function public._repo_analiza(text) from public, anon, authenticated;

create or replace function public._precio_repo(p_objeto text)
returns numeric
language sql stable
set search_path to 'public'
as $fn$ select (public._repo_analiza(p_objeto)->>'precio')::numeric $fn$;

-- ───────── Guardar una reposición ─────────
create or replace function public.reposicion_v2(p_k text, p_apartamento text, p_objeto text, p_precio numeric, p_pendiente boolean, p_foto_roto text, p_foto_nuevo text)
returns bigint
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare yo equipo; nid bigint; a jsonb; f text; d text; v_obj text := left(trim(coalesce(p_objeto, '')), 120);
begin
  yo := _quien(p_k);
  if length(v_obj) = 0 then raise exception 'falta_objeto'; end if;
  if p_foto_roto is not null then perform _foto_ok(p_foto_roto); end if;
  if p_foto_nuevo is not null then perform _foto_ok(p_foto_nuevo); end if;
  -- p_precio de la app se IGNORA (R-04.12-PRECIOS-REPOSICION): manda la lista de precios
  a := _repo_analiza(v_obj);
  f := nullif((select string_agg(x, ' · ') from jsonb_array_elements_text(a->'falta') x), '');
  d := nullif((select string_agg(x, ' · ') from jsonb_array_elements_text(a->'dudas_texto') x), '');
  insert into reposiciones(apartamento, objeto, precio, cantidad, falta_precio, duda, persona, pendiente, hecho, foto_roto, foto_nuevo)
  values (p_apartamento, v_obj, coalesce((a->>'precio')::numeric, 0), (a->>'cantidad')::int, left(f, 300), left(d, 300), yo.id,
          coalesce(p_pendiente, false), case when coalesce(p_pendiente, false) then null else now() end, p_foto_roto, p_foto_nuevo)
  returning id into nid;
  if f is not null or d is not null then
    insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'Claude', p_apartamento,
      '💶 REPOSICIÓN SIN PRECIO (nº ' || nid || ') · ' || coalesce(p_apartamento, 'almacén') || ' · «' || v_obj || '» · lo apuntó ' || yo.nombre || '.'
      || case when f is not null then ' NO ESTÁ EN LA LISTA: ' || f || ' → pregunta a Chio cuánto vale y guárdalo: select privado.repo_precio_nuevo(''Nombre'', 0.00); (lo añade a la lista y pone el precio a lo pendiente). Si no es un objeto (era un comentario), no hagas nada.' else '' end
      || case when d is not null then ' HAY QUE CONFIRMAR: ' || d || ' → pregunta a quien lo apuntó y corrígelo: select privado.repo_corregir(' || nid || ', ''texto correcto'');' else '' end,
      true, 'aviso');
  end if;
  return nid;
end $fn$;

-- ───────── Para las apps ─────────
create or replace function public.repo_catalogo(p_k text)
returns jsonb
language plpgsql stable
security definer
set search_path to 'public'
as $fn$
begin
  perform _quien(p_k);
  return (select coalesce(jsonb_agg(jsonb_build_object('objeto', p.objeto, 'precio', p.precio, 'grupo', p.grupo)
                                    order by p.orden nulls last, p.objeto), '[]')
            from precios_reposicion p where not p.duda);
end $fn$;

create or replace function public.repo_mirar(p_k text, p_objeto text)
returns jsonb
language plpgsql stable
security definer
set search_path to 'public'
as $fn$
begin
  perform _quien(p_k);
  return _repo_analiza(left(coalesce(p_objeto, ''), 120)) - 'dudas_texto';
end $fn$;

revoke all on function public.repo_catalogo(text) from public;
revoke all on function public.repo_mirar(text, text) from public;
grant execute on function public.repo_catalogo(text) to anon, authenticated, service_role;
grant execute on function public.repo_mirar(text, text) to anon, authenticated, service_role;

-- ───────── Para Claude ─────────
create or replace function privado._repo_repasar(p_id bigint default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'privado'
as $fn$
declare r record; a jsonb; f text; d text; res jsonb := '[]';
begin
  for r in select id, objeto, precio, apartamento from reposiciones
            where liquidado is null and ((p_id is null and (falta_precio is not null or duda is not null)) or id = p_id) order by id loop
    a := public._repo_analiza(r.objeto);
    f := nullif((select string_agg(x, ' · ') from jsonb_array_elements_text(a->'falta') x), '');
    d := nullif((select string_agg(x, ' · ') from jsonb_array_elements_text(a->'dudas_texto') x), '');
    update reposiciones set precio = coalesce((a->>'precio')::numeric, 0), cantidad = (a->>'cantidad')::int,
           falta_precio = left(f, 300), duda = left(d, 300) where id = r.id;
    res := res || jsonb_build_object('id', r.id, 'apartamento', r.apartamento, 'objeto', r.objeto, 'antes', r.precio,
                                     'ahora', coalesce((a->>'precio')::numeric, 0), 'falta_precio', f, 'duda', d);
  end loop;
  return res;
end $fn$;

create or replace function privado.repo_precio_nuevo(p_objeto text, p_precio numeric, p_patron text default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'privado'
as $fn$
declare v_obj text := trim(coalesce(p_objeto, '')); v_pal text; v_pat text;
begin
  if length(v_obj) < 2 or p_precio is null or p_precio < 0 then
    return jsonb_build_object('ok', false, 'motivo', 'hace falta el nombre del objeto y un precio (0 o más)');
  end if;
  -- cómo reconocerlo: la primera palabra, sin plural («Abrelatas» → \mabrelata…)
  v_pal := regexp_replace(lower(translate(split_part(v_obj, ' ', 1), 'áéíóúÁÉÍÓÚüÜ', 'aeiouAEIOUuU')), '[^a-zñ0-9]', '', 'g');
  v_pat := coalesce(nullif(trim(p_patron), ''), case when length(v_pal) >= 3 then '\m' || regexp_replace(v_pal, '(es|s)$', '') || '[a-zñ]*' end);
  insert into precios_reposicion (objeto, precio, actualizado, origen, patron)
  values (v_obj, p_precio, now(), 'Chio ' || to_char(now() at time zone 'Europe/Madrid', 'DD/MM'), v_pat)
  on conflict (objeto) do update set precio = excluded.precio, actualizado = now(), origen = excluded.origen,
     patron = coalesce(nullif(trim(p_patron), ''), precios_reposicion.patron, excluded.patron);
  return jsonb_build_object('ok', true, 'objeto', v_obj, 'precio', p_precio,
    'patron', (select patron from precios_reposicion where objeto = v_obj), 'reposiciones_repasadas', privado._repo_repasar());
end $fn$;

create or replace function privado.repo_corregir(p_id bigint, p_objeto text)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'privado'
as $fn$
declare v_obj text := left(trim(coalesce(p_objeto, '')), 120);
begin
  if length(v_obj) = 0 then return jsonb_build_object('ok', false, 'motivo', 'falta el texto correcto'); end if;
  update reposiciones set objeto = v_obj where id = p_id and liquidado is null;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no existe o ya está liquidada'); end if;
  return jsonb_build_object('ok', true, 'reposicion', privado._repo_repasar(p_id));
end $fn$;

-- Aviso al móvil de Chio de lo que no tiene precio (no de las dudas: esas se preguntan a quien lo apuntó)
create or replace function privado.repos_sin_precio_avisar()
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'privado'
as $fn$
declare v_ult bigint := coalesce((select (valor->>'id')::bigint from ajustes where clave = 'repos_sin_precio_ultimo'), 0);
        v_max bigint; v_txt text; v_n int; res jsonb; h int := extract(hour from now() at time zone 'Europe/Madrid');
begin
  if (select valor from ajustes where clave = 'repos_sin_precio_movil') = 'false'::jsonb then return jsonb_build_object('ok', false, 'motivo', 'apagado'); end if;
  if h < 8 or h >= 22 then return jsonb_build_object('ok', false, 'motivo', 'fuera de horario'); end if;
  select max(id), count(*), string_agg('«' || falta_precio || '» (' || coalesce(apartamento, 'almacén') || ')', '; ' order by id)
    into v_max, v_n, v_txt from reposiciones where id > v_ult and falta_precio is not null and liquidado is null;
  if v_max is null then return jsonb_build_object('ok', true, 'nada', true); end if;
  res := privado.avisar('chio', '💶 Reposición sin precio en la lista: ' || left(v_txt, 400) || '. ¿Cuánto vale? Dímelo en el chat de Claude y lo dejo guardado.', false);
  insert into ajustes(clave, valor) values ('repos_sin_precio_ultimo', jsonb_build_object('id', v_max, 'ts', now()))
  on conflict (clave) do update set valor = excluded.valor;
  return jsonb_build_object('ok', true, 'avisadas', v_n, 'aviso', res);
end $fn$;

revoke all on function privado._repo_repasar(bigint) from public, anon, authenticated;
revoke all on function privado.repo_precio_nuevo(text, numeric, text) from public, anon, authenticated;
revoke all on function privado.repo_corregir(bigint, text) from public, anon, authenticated;
revoke all on function privado.repos_sin_precio_avisar() from public, anon, authenticated;

-- Lo que ya había: cantidad de las reposiciones sin liquidar (el precio no cambia si ya estaba bien)
update public.reposiciones r set cantidad = (public._repo_analiza(r.objeto)->>'cantidad')::int
 where r.liquidado is null and r.cantidad is distinct from (public._repo_analiza(r.objeto)->>'cantidad')::int;

insert into public.ajustes(clave, valor)
select 'repos_sin_precio_ultimo', jsonb_build_object('id', coalesce((select max(id) from public.reposiciones), 0), 'ts', now())
where not exists (select 1 from public.ajustes where clave = 'repos_sin_precio_ultimo');

select cron.schedule('repos-sin-precio', '*/10 * * * *', 'select privado.repos_sin_precio_avisar()')
where not exists (select 1 from cron.job where jobname = 'repos-sin-precio');
