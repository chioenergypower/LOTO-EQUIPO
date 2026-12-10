-- 125 · Recepción: el formulario «Cerrar reserva» guarda los datos para la factura
-- Aplicado en real el 11/12/2026 (~00:50) por Code, revisión automática. Regla de Chio R-07.12-DATOS-FACTURACION (07/12):
-- «cuando se haga una reserva nueva, habrá que pedir los datos de facturación al cliente… por encima de 400 € el programa
-- NO deja cerrar sin ellos». Claude ya lo tenía en privado.claude_cerrar_reserva (sql/49); faltaba la app de Recepción.
--
-- Qué cambia en public.rec_reserva(p_k, p):
--   · guarda fact_nombre, fact_nif (sin espacios, puntos ni guiones y en mayúsculas), fact_direccion, fact_cp, fact_ciudad, fact_pais
--     en privado.rec_reservas (las columnas ya existían desde sql/49; no hay estructura nueva);
--   · si precio_total > 400 y falta NIF, apellidos (o «factura a nombre de»), dirección, CP, ciudad o país → error 'faltan_datos_factura'.
-- Todo lo demás, igual que antes. Los datos solo viven en privado.rec_reservas.
--
-- CÓMO DESHACERLO: volver a crear la función de antes (es esta misma sin el bloque «faltan_datos_factura» y con el insert sin las
-- seis columnas fact_*). La versión anterior está en sql/46–49 del repo y, tal cual estaba, al final de este archivo (comentada).

create or replace function public.rec_reserva(p_k text, p jsonb)
 returns bigint
 language plpgsql
 security definer
 set search_path to 'public', 'privado'
as $function$
declare yo equipo; nid bigint; d1 date := (p->>'llegada')::date; d2 date := (p->>'salida')::date;
  idi text := lower(trim(coalesce(p->>'idioma', '')));
begin
  yo := _rec(p_k);
  if idi !~ '^[a-z]{2}$' then idi := 'es'; end if;
  if coalesce(p->>'email','') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'falta_email' using errcode = 'P0001'; end if;
  if coalesce(p->>'nombre','') = '' or coalesce(p->>'telefono','') = '' then raise exception 'faltan_datos' using errcode = 'P0001'; end if;
  if d2 <= d1 then raise exception 'fechas_no_validas' using errcode = 'P0001'; end if;
  if nullif(p->>'precio_total', '') is not null and (p->>'precio_total')::numeric < coalesce(privado.reserva_minima(p->>'apartamento'), 0) then
    raise exception 'bajo_minimo' using errcode = 'P0001'; end if;
  -- Más de 400 €: factura completa → no se cierra sin los datos (R-07.12-DATOS-FACTURACION)
  if coalesce(nullif(p->>'precio_total', '')::numeric, 0) > 400 and (
       coalesce(trim(p->>'fact_nif'), '') = '' or (coalesce(trim(p->>'apellidos'), '') = '' and coalesce(trim(p->>'fact_nombre'), '') = '')
       or coalesce(trim(p->>'fact_direccion'), '') = '' or coalesce(trim(p->>'fact_cp'), '') = ''
       or coalesce(trim(p->>'fact_ciudad'), '') = '' or coalesce(trim(p->>'fact_pais'), '') = '') then
    raise exception 'faltan_datos_factura' using errcode = 'P0001'; end if;
  if (select coalesce(f.plazas_junta,0) + case when a.propio then 1 else 0 end from apartamentos_ficha f join apartamentos a on a.id=f.id where f.id = p->>'apartamento')
     < coalesce((p->>'adultos')::int,0) + coalesce((p->>'ninos')::int,0) then
    raise exception 'supera_plazas' using errcode = 'P0001'; end if;
  if exists (select 1 from estancias s where s.apartamento = p->>'apartamento' and s.llegada < d2 and s.salida > d1)
     or exists (select 1 from bloqueos b where b.apartamento = p->>'apartamento' and b.desde < d2 and b.hasta >= d1)
     or exists (select 1 from privado.rec_reservas r where r.apartamento = p->>'apartamento' and r.estado in ('pendiente','creada') and r.llegada < d2 and r.salida > d1) then
    raise exception 'no_disponible' using errcode = 'P0001'; end if;
  insert into privado.rec_reservas(creado_por, apartamento, llegada, salida, adultos, ninos, bebes, nombre, apellidos, email, telefono, precio_total, canal, notas, idioma,
                                   fact_nombre, fact_nif, fact_direccion, fact_cp, fact_ciudad, fact_pais)
  values (yo.nombre, p->>'apartamento', d1, d2, coalesce((p->>'adultos')::int,1), coalesce((p->>'ninos')::int,0), coalesce((p->>'bebes')::int,0),
          p->>'nombre', p->>'apellidos', p->>'email', p->>'telefono', (p->>'precio_total')::numeric, coalesce(p->>'canal','Teléfono'), p->>'notas', idi,
          nullif(trim(p->>'fact_nombre'), ''), nullif(upper(regexp_replace(coalesce(p->>'fact_nif', ''), '[\s.-]', '', 'g')), ''),
          nullif(trim(p->>'fact_direccion'), ''), nullif(trim(p->>'fact_cp'), ''), nullif(trim(p->>'fact_ciudad'), ''), nullif(trim(p->>'fact_pais'), ''))
  returning id into nid;
  insert into bloqueos(apartamento, desde, hasta, motivo, tipo) values (p->>'apartamento', d1, d2 - 1, 'Reserva recepción #' || nid || ' (pendiente ICNEA)', 'recepcion');
  return nid;
end $function$;

-- PARA DESHACER (versión anterior, tal cual estaba el 10/12/2026):
-- create or replace function public.rec_reserva(p_k text, p jsonb) returns bigint language plpgsql security definer
--  set search_path to 'public', 'privado' as $function$
-- declare yo equipo; nid bigint; d1 date := (p->>'llegada')::date; d2 date := (p->>'salida')::date;
--   idi text := lower(trim(coalesce(p->>'idioma', '')));
-- begin
--   yo := _rec(p_k);
--   if idi !~ '^[a-z]{2}$' then idi := 'es'; end if;
--   if coalesce(p->>'email','') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'falta_email' using errcode = 'P0001'; end if;
--   if coalesce(p->>'nombre','') = '' or coalesce(p->>'telefono','') = '' then raise exception 'faltan_datos' using errcode = 'P0001'; end if;
--   if d2 <= d1 then raise exception 'fechas_no_validas' using errcode = 'P0001'; end if;
--   if nullif(p->>'precio_total', '') is not null and (p->>'precio_total')::numeric < coalesce(privado.reserva_minima(p->>'apartamento'), 0) then
--     raise exception 'bajo_minimo' using errcode = 'P0001'; end if;
--   if (select coalesce(f.plazas_junta,0) + case when a.propio then 1 else 0 end from apartamentos_ficha f join apartamentos a on a.id=f.id where f.id = p->>'apartamento')
--      < coalesce((p->>'adultos')::int,0) + coalesce((p->>'ninos')::int,0) then
--     raise exception 'supera_plazas' using errcode = 'P0001'; end if;
--   if exists (select 1 from estancias s where s.apartamento = p->>'apartamento' and s.llegada < d2 and s.salida > d1)
--      or exists (select 1 from bloqueos b where b.apartamento = p->>'apartamento' and b.desde < d2 and b.hasta >= d1)
--      or exists (select 1 from privado.rec_reservas r where r.apartamento = p->>'apartamento' and r.estado in ('pendiente','creada') and r.llegada < d2 and r.salida > d1) then
--     raise exception 'no_disponible' using errcode = 'P0001'; end if;
--   insert into privado.rec_reservas(creado_por, apartamento, llegada, salida, adultos, ninos, bebes, nombre, apellidos, email, telefono, precio_total, canal, notas, idioma)
--   values (yo.nombre, p->>'apartamento', d1, d2, coalesce((p->>'adultos')::int,1), coalesce((p->>'ninos')::int,0), coalesce((p->>'bebes')::int,0),
--           p->>'nombre', p->>'apellidos', p->>'email', p->>'telefono', (p->>'precio_total')::numeric, coalesce(p->>'canal','Teléfono'), p->>'notas', idi)
--   returning id into nid;
--   insert into bloqueos(apartamento, desde, hasta, motivo, tipo) values (p->>'apartamento', d1, d2 - 1, 'Reserva recepción #' || nid || ' (pendiente ICNEA)', 'recepcion');
--   return nid;
-- end $function$;
