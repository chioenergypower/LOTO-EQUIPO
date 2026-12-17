-- 173 · Chio 17/12: «quita este bloqueo para que no le vuelva a pasar a Claude».
-- Claude no podía cerrar reservas del Lidl por dos datos viejos:
--   1) pisos sin plazas_junta (NULL) → «supera las plazas del piso (0)»;
--   2) estancias de la lista de ICNEA del 27/11 que luego se cancelaron o cambiaron de piso
--      → «no disponible» aunque en ICNEA el piso estaba libre.
-- Arreglo:
--   a) plazas_junta = plazas_reales en los pisos de propietario que no la tenían;
--   b) claude_cerrar_reserva: si falta plazas_junta usa plazas_reales; la disponibilidad
--      la decide ICNEA (privado.icnea_reservas, cada 5 min); una estancia de ICNEA que ya no
--      está viva en ICNEA no bloquea. Si la sincronización llevara >30 min parada, se vuelve
--      a mirar todo como antes (más vale no reservar que reservar encima);
--   c) privado.estancias_huerfanas(): cada hora mira las estancias futuras que ICNEA ya no
--      tiene vivas, lo pregunta en vivo a ICNEA y quita las canceladas / mueve las cambiadas
--      (lo mismo que ya hace icnea_a_limpieza con las que vio nacer).

-- a)
update apartamentos_ficha f set plazas_junta = f.plazas_reales
  from apartamentos a
 where a.id = f.id and a.icnea is not null and f.plazas_junta is null and f.plazas_reales is not null;

-- b)
create or replace function privado.claude_cerrar_reserva(p jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'privado'
as $function$
declare nid bigint; d1 date := (p->>'llegada')::date; d2 date := (p->>'salida')::date;
  idi text := lower(trim(coalesce(p->>'idioma', ''))); a apartamentos; plazas int; total numeric := coalesce((p->>'precio_total')::numeric, 0);
  falta text[] := '{}'; sync_ok boolean; choque text;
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
  if privado.reserva_minima(a.id) is not null and total < privado.reserva_minima(a.id) then
    return jsonb_build_object('ok', false, 'motivo', 'precio por debajo del mínimo: ' || a.id || ' es de un propietario y no se puede reservar por menos de '
      || privado.reserva_minima(a.id) || ' € en total (regla de Chio 10/12). Ofrece más noches, otro piso u otra fecha.');
  end if;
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
  -- 173: si falta la cifra oficial, las plazas reales; si no hay ninguna, no se bloquea por plazas
  select case when f.plazas_junta is not null then f.plazas_junta + case when a.propio then 1 else 0 end else f.plazas_reales end
    into plazas from apartamentos_ficha f where f.id = a.id;
  if plazas is not null and plazas < coalesce((p->>'adultos')::int, 1) + coalesce((p->>'ninos')::int, 0) then
    return jsonb_build_object('ok', false, 'motivo', 'supera las plazas del piso (' || plazas || ')');
  end if;
  -- 173: la disponibilidad la manda ICNEA
  sync_ok := (select max(visto_ultimo) from privado.icnea_reservas) > now() - interval '30 minutes';
  select 'reserva en ICNEA ' || to_char(r.entrada, 'DD/MM') || '→' || to_char(r.salida, 'DD/MM') into choque
    from privado.icnea_reservas r
   where r.apartamento = a.id and r.desaparecida is null and r.estado not in ('cancelled', 'canceled')
     and r.entrada < d2 and r.salida > d1 limit 1;
  if choque is null then
    select 'estancia ' || to_char(s.llegada, 'DD/MM') || '→' || to_char(s.salida, 'DD/MM') into choque
      from estancias s
     where s.apartamento = a.id and s.llegada < d2 and s.salida > d1
       and (not sync_ok
            or lower(coalesce(s.origen, '')) not in ('icnea', 'icnea listado')
            or exists (select 1 from privado.icnea_reservas r where r.apartamento = s.apartamento and r.entrada = s.llegada and r.desaparecida is null))
     limit 1;
  end if;
  if choque is null then
    select 'cierre ' || to_char(b.desde, 'DD/MM') || '→' || to_char(b.hasta, 'DD/MM') into choque
      from bloqueos b where b.apartamento = a.id and b.desde < d2 and b.hasta >= d1 limit 1;
  end if;
  if choque is null then
    select 'otra reserva de recepción #' || r.id into choque
      from privado.rec_reservas r where r.apartamento = a.id and r.estado in ('pendiente', 'creando', 'creada') and r.llegada < d2 and r.salida > d1 limit 1;
  end if;
  if choque is not null then
    return jsonb_build_object('ok', false, 'motivo', 'no disponible: ' || a.id || ' tiene ' || choque
      || case when sync_ok then '' else ' (la sincronización con ICNEA lleva más de 30 min parada: se mira todo)' end);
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
end $function$;

-- c) estancias que ICNEA ya no tiene: se pregunta a ICNEA en vivo y se corrige
create or replace function privado.estancias_huerfanas(p_aplicar boolean default true, p_max int default 15)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'privado'
as $function$
declare e record; x jsonb; est text; piso text; ent date; sal date; hecho jsonb := '[]'; h date := (now() at time zone 'Europe/Madrid')::date;
begin
  if (select max(visto_ultimo) from privado.icnea_reservas) < now() - interval '30 minutes' then
    return jsonb_build_object('ok', false, 'motivo', 'sincronización con ICNEA parada: no se toca nada');
  end if;
  for e in
    select s.* from estancias s
     where s.salida >= h and s.llegado is null and s.reserva is not null
       and lower(coalesce(s.origen, '')) in ('icnea', 'icnea listado')
       and coalesce(s.actualizado, now() - interval '1 day') < now() - interval '15 minutes'
       and not exists (select 1 from privado.icnea_reservas r where r.apartamento = s.apartamento and r.entrada = s.llegada and r.desaparecida is null)
       and not exists (select 1 from bandeja b where b.estancia = s.id)
     order by s.llegada limit p_max
  loop
    x := privado.icnea_claude('reserva', jsonb_build_object('numero', e.reserva));
    if not coalesce((x->>'ok')::boolean, false) or not coalesce((x#>>'{reserva,encontrada}')::boolean, false) then continue; end if;
    est := x#>>'{reserva,estado}'; piso := x#>>'{reserva,apartamento}'; ent := (x#>>'{reserva,entrada}')::date; sal := (x#>>'{reserva,salida}')::date;
    if est in ('cancelled', 'canceled') then
      hecho := hecho || jsonb_build_object('id', e.id, 'piso', e.apartamento, 'llegada', e.llegada, 'que', 'cancelada en ICNEA: quitada', 'fila', to_jsonb(e));
      if p_aplicar then delete from estancias where id = e.id; end if;
    elsif piso is not null and (piso, ent, sal) is distinct from (e.apartamento, e.llegada, e.salida) then
      if exists (select 1 from estancias s2 where s2.apartamento = piso and s2.llegada = ent and s2.id <> e.id) then
        hecho := hecho || jsonb_build_object('id', e.id, 'piso', e.apartamento, 'llegada', e.llegada, 'que', 'movida a ' || piso || ' (ya estaba allí): copia quitada', 'fila', to_jsonb(e));
        if p_aplicar then
          update estancias s2 set reserva = coalesce(s2.reserva, e.reserva), cliente = coalesce(s2.cliente, e.cliente), telefono = coalesce(s2.telefono, e.telefono)
           where s2.apartamento = piso and s2.llegada = ent and s2.id <> e.id;
          delete from estancias where id = e.id;
        end if;
      else
        hecho := hecho || jsonb_build_object('id', e.id, 'piso', e.apartamento, 'llegada', e.llegada, 'que', 'movida a ' || piso || ' ' || ent || '→' || sal);
        if p_aplicar then update estancias set apartamento = piso, llegada = ent, salida = sal, actualizado = now() where id = e.id; end if;
      end if;
    end if;
  end loop;
  if p_aplicar and jsonb_array_length(hecho) > 0 then
    insert into privado.reglas_proyecto(clave, titulo, contenido, origen, fecha)
    values ('LOG-ESTANCIAS-HUERFANAS', 'Estancias corregidas solas (las canceladas/movidas en ICNEA)', '[]', 'Code', current_date)
    on conflict (clave) do nothing;
    update privado.reglas_proyecto set contenido = ((contenido::jsonb) || jsonb_build_object('ts', now(), 'cambios', hecho))::text, actualizado = now()
     where clave = 'LOG-ESTANCIAS-HUERFANAS';
  end if;
  return jsonb_build_object('ok', true, 'cambios', jsonb_array_length(hecho), 'detalle', hecho);
end $function$;

revoke all on function privado.estancias_huerfanas(boolean, int) from public, anon, authenticated;

select cron.schedule('estancias-huerfanas', '17 * * * *', $$select privado.estancias_huerfanas(true, 15)$$);
