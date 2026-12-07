-- 49 · Datos de facturación del cliente en las reservas directas (Chio 07/12/2026)
-- «cuando se haga una reserva nueva, habrá que pedir los datos de facturación al cliente, todo completo, junto con un email
--  para poder enviarle la factura».
-- Ley (RD 1619/2012, Reglamento de facturación): factura completa (art. 6.1) = nombre y apellidos, NIF y domicilio del
-- destinatario, también si es un particular (6.1.d 3.º y 6.1.e). Factura simplificada (art. 4.1 y 7) solo hasta 400 € IVA
-- incluido y sin datos del cliente. El alojamiento no está en la lista de 3.000 € del art. 4.2.
-- Por eso: por encima de 400 € la reserva NO se cierra sin NIF/DNI/pasaporte y dirección completa.
-- Los datos van SOLO en privado.rec_reservas (tabla privada). Nunca en mensajes, notas ni registros.
-- Deshacer: las columnas se pueden dejar (no molestan); para volver a la función anterior, el SQL 46.

alter table privado.rec_reservas
  add column if not exists fact_nombre text,      -- nombre o razón social que va en la factura (si no, nombre + apellidos)
  add column if not exists fact_nif text,         -- NIF/DNI/NIE o pasaporte; CIF si es empresa
  add column if not exists fact_direccion text,
  add column if not exists fact_cp text,
  add column if not exists fact_ciudad text,
  add column if not exists fact_pais text;

comment on column privado.rec_reservas.fact_nif is 'Datos de facturación (Chio 07/12/2026): obligatorios si el total pasa de 400 € (factura completa, RD 1619/2012 art. 6).';

create or replace function privado.claude_cerrar_reserva(p jsonb)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
declare nid bigint; d1 date := (p->>'llegada')::date; d2 date := (p->>'salida')::date;
  idi text := lower(trim(coalesce(p->>'idioma', ''))); a apartamentos; plazas int; total numeric := coalesce((p->>'precio_total')::numeric, 0);
  falta text[] := '{}';
begin
  select * into a from apartamentos where lower(id) = lower(trim(coalesce(p->>'apartamento', '')));
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no conozco ese piso: ' || left(coalesce(p->>'apartamento', ''), 40)); end if;
  if a.icnea is null then
    return jsonb_build_object('ok', false, 'motivo', a.id || ' no está en ICNEA (o es un piso que no se reserva): no se puede cerrar por aquí.');
  end if;
  if idi !~ '^[a-z]{2}$' then idi := 'es'; end if;
  if coalesce(p->>'email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return jsonb_build_object('ok', false, 'motivo', 'falta un email válido (también hace falta para enviarle la factura)'); end if;
  if coalesce(p->>'nombre', '') = '' or coalesce(p->>'telefono', '') = '' then return jsonb_build_object('ok', false, 'motivo', 'faltan nombre o teléfono'); end if;
  if d1 is null or d2 is null or d2 <= d1 then return jsonb_build_object('ok', false, 'motivo', 'fechas no válidas'); end if;
  if d1 < (now() at time zone 'Europe/Madrid')::date then return jsonb_build_object('ok', false, 'motivo', 'la llegada ya ha pasado'); end if;
  if total <= 0 then return jsonb_build_object('ok', false, 'motivo', 'falta el precio total'); end if;
  -- Datos de facturación: por encima de 400 € hace falta factura completa (RD 1619/2012, art. 4.1 y 6.1)
  if total > 400 then
    if coalesce(trim(p->>'fact_nif'), '') = '' then falta := array_append(falta, 'NIF/DNI/NIE o pasaporte'::text); end if;
    if coalesce(p->>'apellidos', '') = '' and coalesce(p->>'fact_nombre', '') = '' then falta := array_append(falta, 'apellidos (o razón social)'::text); end if;
    if coalesce(trim(p->>'fact_direccion'), '') = '' then falta := array_append(falta, 'dirección'::text); end if;
    if coalesce(trim(p->>'fact_cp'), '') = '' then falta := array_append(falta, 'código postal'::text); end if;
    if coalesce(trim(p->>'fact_ciudad'), '') = '' then falta := array_append(falta, 'ciudad'::text); end if;
    if coalesce(trim(p->>'fact_pais'), '') = '' then falta := array_append(falta, 'país'::text); end if;
    if array_length(falta, 1) > 0 then
      return jsonb_build_object('ok', false, 'motivo', 'faltan datos de facturación (más de 400 €, factura completa): ' || array_to_string(falta, ', ')
        || '. Pídeselos al cliente antes de cerrar (R-07.12-DATOS-FACTURACION).');
    end if;
  end if;
  select coalesce(f.plazas_junta, 0) + case when a.propio then 1 else 0 end into plazas from apartamentos_ficha f where f.id = a.id;
  if plazas is not null and plazas < coalesce((p->>'adultos')::int, 1) + coalesce((p->>'ninos')::int, 0) then
    return jsonb_build_object('ok', false, 'motivo', 'supera las plazas del piso (' || plazas || ')');
  end if;
  if exists (select 1 from estancias s where s.apartamento = a.id and s.llegada < d2 and s.salida > d1)
     or exists (select 1 from bloqueos b where b.apartamento = a.id and b.desde < d2 and b.hasta >= d1)
     or exists (select 1 from privado.rec_reservas r where r.apartamento = a.id and r.estado in ('pendiente', 'creando', 'creada') and r.llegada < d2 and r.salida > d1) then
    return jsonb_build_object('ok', false, 'motivo', 'no disponible: ' || a.id || ' tiene reserva o cierre en esas fechas');
  end if;
  insert into privado.rec_reservas(creado_por, apartamento, llegada, salida, adultos, ninos, bebes, nombre, apellidos, email, telefono, precio_total, canal, notas, idioma,
                                   fact_nombre, fact_nif, fact_direccion, fact_cp, fact_ciudad, fact_pais)
  values ('Claude', a.id, d1, d2, coalesce((p->>'adultos')::int, 1), coalesce((p->>'ninos')::int, 0), coalesce((p->>'bebes')::int, 0),
          p->>'nombre', p->>'apellidos', p->>'email', p->>'telefono', total, coalesce(p->>'canal', 'WhatsApp'), p->>'notas', idi,
          nullif(trim(p->>'fact_nombre'), ''), nullif(upper(regexp_replace(coalesce(p->>'fact_nif', ''), '[\s.-]', '', 'g')), ''),
          nullif(trim(p->>'fact_direccion'), ''), nullif(trim(p->>'fact_cp'), ''), nullif(trim(p->>'fact_ciudad'), ''), nullif(trim(p->>'fact_pais'), ''))
  returning id into nid;
  insert into bloqueos(apartamento, desde, hasta, motivo, tipo) values (a.id, d1, d2 - 1, 'Reserva recepción #' || nid || ' (pendiente ICNEA)', 'recepcion');
  if coalesce(p->>'nombre', '') not ilike 'PRUEBA%' then
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', a.id,
      '🆕 Claude ha cerrado una reserva directa (#' || nid || ') · ' || a.id || ' ' || to_char(d1, 'DD/MM') || ' → ' || to_char(d2, 'DD/MM/YYYY')
      || ' · total ' || total || ' €. El programa la crea en ICNEA en 1-2 minutos. No la creéis a mano.', false);
  end if;
  return jsonb_build_object('ok', true, 'id', nid,
    'que_pasa_ahora', 'En 1-2 minutos el programa la crea en ICNEA (Agencia «Página web», Referencia «Claudia»). Consulta estado_reserva {id} para ver el nº de ICNEA.',
    'tu_parte', 'Envía tú al cliente la confirmación y el pago como dice R-07.12-PAGOS-RESERVAS-DIRECTAS (primero el enlace de su Guest App; si no, transferencia Santander con captura). La alarma de 72 h corre sola. Cuando llegue la captura del ingreso: pago_recibido {id}. NO crees ni pagues nada a mano en ICNEA.',
    'factura', case when total > 400 then 'Factura completa: datos de facturación guardados.' else 'Hasta 400 €: vale factura simplificada; si el cliente da sus datos de facturación, se guardan igual.' end);
end $$;
revoke all on function privado.claude_cerrar_reserva(jsonb) from public, anon, authenticated;
