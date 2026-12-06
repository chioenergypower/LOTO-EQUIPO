-- 15 · Botón «Ya he recibido el comprobante de pago» y margen de 8 horas (06/12/2026)
-- Chio 06/12/2026 (tarde): tras el último aviso, 8 horas como máximo; recepción tiene que verlo en su app
-- y poder cortar el flujo con un botón cuando el cliente manda el comprobante.
-- Solo CAMBIA funciones. No cambia ni borra tablas, columnas ni datos.

-- 1) Recepción (botón de la app o el asistente): «ya he recibido el comprobante». Corta la alarma.
create or replace function public.rec_reserva_pago(p_k text, p_id bigint) returns text
language plpgsql security definer set search_path = public, privado as $$
declare yo equipo; r privado.rec_reservas; marca text; cab text; prueba boolean;
begin
  yo := _rec(p_k);
  select * into r from privado.rec_reservas where id = p_id for update;
  if found and r.estado in ('pago avisado', 'pagando', 'pagada') then return 'ya'; end if;   -- pulsado dos veces: no pasa nada
  if not found or r.estado not in ('pendiente', 'creando', 'creada') or coalesce(r.error, '') like 'CODE PAGO%' then
    raise exception 'no_se_puede' using errcode = 'P0001';
  end if;
  marca := '💶 COMPROBANTE RECIBIDO · reserva de recepción #' || r.id || ' · ';
  if exists (select 1 from rec_notas where tipo = 'pago72' and texto like marca || '%') then return 'ya'; end if;
  prueba := r.nombre ilike 'PRUEBA%';
  cab := r.apartamento || ' ' || to_char(r.llegada, 'DD/MM') || ' → ' || to_char(r.salida, 'DD/MM/YYYY') || ' · total ' || r.precio_total || ' €';
  insert into rec_notas(de, para, apartamento, texto, importante, tipo, hecho, hecho_por) values (yo.nombre, 'Claude', r.apartamento,
    marca || cab || case when prueba then ': 🧪 PRUEBA, no hagas nada.'
      else ': ' || yo.nombre || ' ha marcado en la app que ha recibido el comprobante de pago. La alarma de 72 h queda PARADA: no le reclames el pago al cliente. Si el piso lo lleva el programa, el pago se apunta solo en ICNEA; si no, te llegará otra nota para que lo apuntes tú.' end,
    not prueba, 'pago72', case when prueba then now() end, case when prueba then 'Code' end);
  if r.estado = 'creada' and r.icnea_id is not null then
    update privado.rec_reservas set estado = 'pago avisado' where id = r.id;
  end if;
  insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
    case when prueba then '🧪 PRUEBA (no es un cliente real; no hagáis nada). ' else '' end ||
    '💶 Reserva de recepción #' || r.id || ' · ' || cab || ': comprobante de pago recibido (lo ha marcado ' || yo.nombre || '). La alarma de pago queda parada.', false);
  return 'ok';
end $$;

-- 2) El programa coge un pago avisado para apuntarlo en ICNEA (solo en sus pisos). Antes, dos repasos:
create or replace function public.rec_reserva_pago_tomar(p_pisos text[] default null)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
declare r privado.rec_reservas; x record;
begin
  -- a) Comprobante recibido cuando la reserva aún no estaba creada: en cuanto está creada, pasa a «pago avisado».
  update privado.rec_reservas y set estado = 'pago avisado'
   where y.estado = 'creada' and y.icnea_id is not null and coalesce(y.error, '') not like 'CODE PAGO%'
     and exists (select 1 from rec_notas n where n.tipo = 'pago72' and n.texto like '💶 COMPROBANTE RECIBIDO · reserva de recepción #' || y.id || ' · %');
  -- b) Pisos que NO lleva el programa: nota (una sola vez) para que Claude apunte el pago por pantalla.
  if p_pisos is not null then
    for x in select y.* from privado.rec_reservas y
              where y.estado = 'pago avisado' and not (y.apartamento = any (p_pisos)) and y.nombre not ilike 'PRUEBA%'
                and not exists (select 1 from rec_notas n where n.tipo = 'pago72' and n.texto like '💶 APUNTAR PAGO · reserva de recepción #' || y.id || ' · %')
    loop
      insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', x.apartamento,
        '💶 APUNTAR PAGO · reserva de recepción #' || x.id || ' · ' || x.apartamento || ' ' || to_char(x.llegada, 'DD/MM') || ' → ' || to_char(x.salida, 'DD/MM/YYYY')
        || ' · total ' || x.precio_total || ' €' || coalesce(' · ICNEA nº ' || x.icnea_id, '')
        || ': recepción ha recibido el comprobante y este piso NO lo lleva el programa. Mira en ICNEA › Transacciones que recepción no lo haya apuntado ya; si no está, apunta el pago (Añadir pago › PAGO SANTANDER). Después: update privado.rec_reservas set estado = ''pagada'' where id = ' || x.id || '; y avisa «PAGADA Y CERRADA».', true, 'pago72');
    end loop;
  end if;
  select * into r from privado.rec_reservas y
   where y.estado = 'pago avisado' and y.icnea_id is not null and (p_pisos is null or y.apartamento = any (p_pisos))
   order by y.creado limit 1 for update skip locked;
  if not found then return null; end if;
  update privado.rec_reservas set estado = 'pagando' where id = r.id;   -- a partir de aquí no se reintenta sola: nunca dos pagos
  return jsonb_build_object('id', r.id, 'icnea_id', r.icnea_id, 'precio_total', r.precio_total, 'apartamento', r.apartamento);
end $$;

-- 3) Alarma de pago: 48 h, 72 h y, como máximo 8 h después, el aviso de cancelar. Se corta con el comprobante.
create or replace function public.rec_reserva_avisos_pago() returns integer
language plpgsql security definer set search_path = public, privado as $$
declare r record; n integer := 0; cab text; m48 text; m72 text; mfin text; hecho72 timestamptz;
begin
  for r in
    select x.id, x.apartamento, x.llegada, x.salida, x.precio_total, x.estado, x.icnea_id,
           extract(epoch from (now() - x.creado)) / 3600 as horas
      from privado.rec_reservas x
     where x.estado in ('pendiente', 'creando', 'creada')        -- sin pagar
       and x.nombre not ilike 'PRUEBA%'
       and x.creado < now() - interval '48 hours'
       and x.creado > now() - interval '30 days'
       and x.salida >= current_date
       and not exists (select 1 from rec_notas c where c.tipo = 'pago72' and c.texto like '💶 COMPROBANTE RECIBIDO · reserva de recepción #' || x.id || ' · %')
     order by x.creado
  loop
    cab := 'reserva de recepción #' || r.id || ' · ';
    m48 := '⏳ PAGO · QUEDAN 24 H · ' || cab;
    m72 := '⏰ PAGO · 72 H SIN PAGO · ' || cab;
    mfin := '🔴 PAGO · SIGUE SIN PAGAR · ' || cab;
    cab := r.apartamento || ' ' || to_char(r.llegada, 'DD/MM') || ' → ' || to_char(r.salida, 'DD/MM/YYYY')
           || ' · total ' || r.precio_total || ' €' || coalesce(' · ICNEA nº ' || r.icnea_id, ' · en la app figura SIN crear en ICNEA');
    select min(ts) into hecho72 from rec_notas where tipo = 'pago72' and texto like m72 || '%';

    if hecho72 is not null then
      -- 3) 8 h después del último aviso sigue sin pagar (Chio: 8 horas como máximo)
      if hecho72 < now() - interval '8 hours'
         and not exists (select 1 from rec_notas where tipo = 'pago72' and texto like mfin || '%') then
        insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
          mfin || cab || ': han pasado 8 h desde el último aviso y sigue sin constar el pago. Revisa antes la conversación y el banco. Si de verdad no ha pagado: se cancela la reserva, se abren las fechas y se avisa a Chio (R-06.12-PAGO-72H y R-20.10).', true, 'pago72');
        insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
          '🔴 Reserva de recepción #' || r.id || ' · ' || cab || ': sigue SIN PAGAR 8 h después del último aviso. Toca cancelarla y abrir las fechas. Si tenéis el comprobante, pulsad «Ya he recibido el comprobante».', true);
        n := n + 1;
      end if;
    elsif r.horas >= 72 then
      -- 2) Se cumplen las 72 h
      insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
        m72 || cab || ': se ha cumplido el plazo de 72 h y no consta el pago. Si ya tienes el justificante, apunta el pago y no le escribas. Si no, escríbele AHORA (sus datos están en privado.rec_reservas): «Hola, [nombre]. Le escribimos de Loto Group por su reserva en ' || r.apartamento || ' del ' || to_char(r.llegada, 'DD/MM') || ' al ' || to_char(r.salida, 'DD/MM/YYYY') || '. Ha pasado el plazo de 72 horas y todavía no nos consta el pago de ' || r.precio_total || ' €. Si ya lo ha hecho, envíenos por favor el justificante. Si no recibimos el pago en las próximas 8 horas, la reserva se cancelará automáticamente y las fechas volverán a quedar libres. Gracias.» (R-06.12-PAGO-72H)', true, 'pago72');
      insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
        '⏰ Reserva de recepción #' || r.id || ' · ' || cab || ': han pasado 72 h y no consta el pago. Claude le escribe ahora al cliente: tiene 8 horas para pagar o se cancela. Si tenéis el comprobante, pulsad «Ya he recibido el comprobante».', true);
      n := n + 1;
    elsif not exists (select 1 from rec_notas where tipo = 'pago72' and texto like m48 || '%') then
      -- 1) A las 48 h: quedan 24
      insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
        m48 || cab || ': han pasado 48 h desde que se cerró y no consta el pago. Mira la conversación y el banco. Si no ha pagado, recuérdaselo amablemente: le quedan 24 horas. Si ya tienes el justificante, apunta el pago (R-06.12-PAGO-72H).', true, 'pago72');
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

-- 4) La app de Recepción ve cómo va el pago de cada reserva (plazo, último aviso, comprobante).
--    Es la función rec_panel de siempre; solo se añaden cuatro datos a cada reserva de la lista.
create or replace function public.rec_panel(p_k text, p_fecha date default null::date)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare yo equipo; f date;
begin
  yo := _rec(p_k);
  f := coalesce(p_fecha, _hoy());
  return jsonb_build_object(
    'yo', jsonb_build_object('id', yo.id, 'nombre', yo.nombre),
    'fecha', f, 'ahora', now(),
    'pisos', (select coalesce(jsonb_agg(e.j || jsonb_build_object('edificio', a.edificio, 'portal', a.portal, 'propio', a.propio,
                 'planta', a.planta, 'puerta', a.puerta, 'parking', a.parking, 'cajetin', a.cajetin, 'codigo', a.codigo,
                 'wifi', fi.wifi_datos, 'plazas', coalesce(fi.plazas_junta, fi.capacidad_icnea),
                 'instrucciones', case when (e.j->>'llega')::boolean then fi.instrucciones_llegada end,
                 'entra', (select jsonb_build_object('cliente', s.cliente, 'reserva', s.reserva, 'salida', s.salida) from estancias s where s.apartamento = a.id and s.llegada = f limit 1),
                 'sale', (select jsonb_build_object('cliente', s.cliente, 'reserva', s.reserva) from estancias s where s.apartamento = a.id and s.salida = f limit 1))
                order by a.edificio, a.id), '[]')
              from apartamentos a left join apartamentos_ficha fi on fi.id = a.id
              cross join lateral (select _estado_piso(a.id, f) j) e),
    'llegadas_manana', (select coalesce(jsonb_agg(jsonb_build_object('apartamento', s.apartamento, 'hora', s.hora_entrada, 'noches', s.salida - s.llegada, 'cliente', s.cliente) order by s.hora_entrada nulls last), '[]')
                from estancias s where s.llegada = f + 1),
    'salidas_manana', (select coalesce(jsonb_agg(jsonb_build_object('apartamento', s.apartamento)), '[]') from estancias s where s.salida = f + 1),
    'notas', (select coalesce(jsonb_agg(to_jsonb(n) order by n.importante desc, n.ts desc), '[]') from rec_notas n
                where n.hecho is null or n.hecho > now() - interval '2 days'),
    'reservas', (select coalesce(jsonb_agg(jsonb_build_object('id', r.id, 'creado', r.creado, 'creado_por', r.creado_por,
                 'apartamento', r.apartamento, 'llegada', r.llegada, 'salida', r.salida, 'nombre', r.nombre,
                 'precio_total', r.precio_total, 'estado', r.estado, 'error', r.error,
                 'icnea_id', r.icnea_id, 'vence', r.creado + interval '72 hours',
                 'aviso72', (select min(n.ts) from rec_notas n where n.tipo = 'pago72' and n.texto like '⏰ PAGO · 72 H SIN PAGO · reserva de recepción #' || r.id || ' · %'),
                 'comprobante', exists (select 1 from rec_notas n where n.tipo = 'pago72' and n.texto like '💶 COMPROBANTE RECIBIDO · reserva de recepción #' || r.id || ' · %')
                 ) order by r.creado desc), '[]')
                from privado.rec_reservas r where r.creado > now() - interval '14 days'),
    'partes', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'apartamento', p.apartamento, 'descripcion', p.descripcion,
                 'urgente', p.urgente, 'estado', p.estado, 'creado', p.creado) order by p.urgente desc, p.creado desc), '[]')
                from partes p where p.estado not in ('hecho','cerrado','terminado','anulado')),
    'mensajes_equipo', (select coalesce(jsonb_agg(to_jsonb(m) order by m.ts desc), '[]') from (
                select * from mensajes m where m.ts > now() - interval '3 days' order by m.ts desc limit 40) m),
    'ultima_sync', (select max(actualizado) from estancias)
  );
end $function$;
