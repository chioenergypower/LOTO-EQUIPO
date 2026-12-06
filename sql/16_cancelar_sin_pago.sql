-- 16 · La reserva sin pagar SE CANCELA SOLA 8 horas después del último aviso (06/12/2026, sobre las 14:00)
-- OK de Chio del 06/12/2026: «La cancelación también deberías de hacerla tú» y «Quiero que se cancele sola la reserva,
-- a las 8 horas sin pago». Y: «prográmalo para que en todos los apartamentos el programa lo apunte».
-- Solo AÑADE y cambia funciones. No cambia ni borra tablas ni columnas.
-- Estados nuevos de privado.rec_reservas: … creada → cancelar → cancelando → anulada.
-- Quien cancela en ICNEA es la función Edge «rec-reserva-icnea» (reloj de cada minuto).
--
-- SEGUROS (el programa NO cancela sola si…):
--   · el último aviso al cliente no consta ENVIADO (nota «⏰ PAGO · 72 H SIN PAGO» sin marcar como hecha);
--     las 8 horas cuentan desde que se envió, no desde que se cumplieron las 72 h;
--   · recepción ha marcado el comprobante, o hay una nota «🤝 ACUERDO DE PAGO · reserva de recepción #N · …»;
--   · el cliente entra hoy o ya está dentro;
--   · la reserva no está creada en ICNEA por el programa (sin número de ICNEA);
--   · en ICNEA figura algún pago, o las fechas de ICNEA no coinciden con las de la app (lo mira la función Edge).
--   En todos esos casos avisa a recepción y a Claude, y no toca nada.

-- 1) Alarma de pago: 48 h, 72 h (último aviso), 2 h antes de cancelar y, 8 h después del aviso enviado, a la cola de cancelar.
create or replace function public.rec_reserva_avisos_pago() returns integer
language plpgsql security definer set search_path = public, privado as $$
declare r record; n integer := 0; ref text; cab text; m48 text; m72 text; mfin text; msin text; m2h text;
        t72 timestamptz; env72 timestamptz;
begin
  for r in
    select x.id, x.apartamento, x.llegada, x.salida, x.precio_total, x.estado, x.icnea_id,
           extract(epoch from (now() - x.creado)) / 3600 as horas
      from privado.rec_reservas x
     where x.estado in ('pendiente', 'creando', 'creada')
       and x.nombre not ilike 'PRUEBA%'
       and coalesce(x.error, '') not like 'CODE CANCELAR%'
       and x.creado < now() - interval '48 hours'
       and x.creado > now() - interval '30 days'
       and x.salida >= current_date
       and not exists (select 1 from rec_notas c where c.tipo = 'pago72'
                        and (c.texto like '💶 COMPROBANTE RECIBIDO · reserva de recepción #' || x.id || ' · %'
                          or c.texto like '🤝 ACUERDO DE PAGO · reserva de recepción #' || x.id || ' · %'))
     order by x.creado
  loop
    ref := 'reserva de recepción #' || r.id || ' · ';
    m48 := '⏳ PAGO · QUEDAN 24 H · ' || ref;
    m72 := '⏰ PAGO · 72 H SIN PAGO · ' || ref;
    msin := '⚠️ PAGO · ÚLTIMO AVISO SIN ENVIAR · ' || ref;
    m2h := '⌛ PAGO · EN 2 H SE CANCELA SOLA · ' || ref;
    mfin := '🔴 PAGO · SIGUE SIN PAGAR · ' || ref;
    cab := r.apartamento || ' ' || to_char(r.llegada, 'DD/MM') || ' → ' || to_char(r.salida, 'DD/MM/YYYY')
           || ' · total ' || r.precio_total || ' €' || coalesce(' · ICNEA nº ' || r.icnea_id, ' · en la app figura SIN crear en ICNEA');
    select q.ts, q.hecho into t72, env72 from rec_notas q where q.tipo = 'pago72' and q.texto like m72 || '%' order by q.ts limit 1;

    if t72 is not null and env72 is null then
      -- El último aviso está pedido pero no consta enviado: las 8 horas todavía no corren.
      if t72 < now() - interval '1 hour' and not exists (select 1 from rec_notas where tipo = 'pago72' and texto like msin || '%') then
        insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
          msin || cab || ': hace más de 1 hora que toca enviar al cliente el último aviso de pago (nota «⏰ PAGO · 72 H SIN PAGO») y no consta enviado. Envíalo YA y marca ESA nota como hecha: desde ese momento corren las 8 horas y el programa cancela sola la reserva. Si ya ha pagado, apunta el pago.', true, 'pago72');
        insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
          '⚠️ Reserva de recepción #' || r.id || ' · ' || cab || ': han pasado las 72 h sin pago y el ÚLTIMO AVISO al cliente todavía no consta enviado (lo envía Claude). Hasta que se envíe no empiezan las 8 horas ni se cancela. Si tenéis el comprobante, pulsad «Ya he recibido el comprobante».', true);
        n := n + 1;
      end if;

    elsif env72 is not null then
      if env72 < now() - interval '8 hours' then
        if r.estado = 'creada' and r.icnea_id is not null and r.llegada > _hoy() then
          -- A la cola: el programa la cancela en ICNEA en 1-2 minutos (y vuelve a comprobar que no haya ningún pago).
          update privado.rec_reservas set estado = 'cancelar' where id = r.id and estado = 'creada';
          n := n + 1;
        elsif not exists (select 1 from rec_notas where tipo = 'pago72' and texto like mfin || '%') then
          insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
            mfin || cab || ': han pasado 8 h desde el último aviso y sigue sin constar el pago. El programa NO la cancela sola porque '
            || case when r.llegada <= _hoy() then 'el cliente entra hoy o ya está dentro' else 'no la creó el programa en ICNEA (sin número de ICNEA)' end
            || '. Revisa la conversación y el banco y decidid con recepción y Chio (R-06.12-PAGO-72H).', true, 'pago72');
          insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
            '🔴 Reserva de recepción #' || r.id || ' · ' || cab || ': sigue SIN PAGAR 8 h después del último aviso. El programa NO la cancela sola porque '
            || case when r.llegada <= _hoy() then 'el cliente entra hoy o ya está dentro' else 'no está creada en ICNEA por el programa' end
            || '. Decidid vosotros. Si tenéis el comprobante, pulsad «Ya he recibido el comprobante».', true);
          n := n + 1;
        end if;
      elsif env72 < now() - interval '6 hours' and not exists (select 1 from rec_notas where tipo = 'pago72' and texto like m2h || '%') then
        insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
          m2h || cab || ': última comprobación. Mira AHORA la conversación, el banco y la Guest App. Si ha pagado, apunta el pago ya (o avisa a recepción para que pulse el comprobante). Si no, en 2 horas el programa cancela la reserva en ICNEA.', true, 'pago72');
        insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
          '⌛ Reserva de recepción #' || r.id || ' · ' || cab || ': en 2 HORAS SE CANCELA SOLA por falta de pago. Si el cliente ha pagado (transferencia o tarjeta), pulsad ya «Ya he recibido el comprobante» o avisad a Claude.', true);
        n := n + 1;
      end if;

    elsif r.horas >= 72 then
      insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
        m72 || cab || ': se ha cumplido el plazo de 72 h y no consta el pago. Si ya tienes el justificante, apunta el pago y no le escribas. Si no, escríbele AHORA (sus datos están en privado.rec_reservas): «Hola, [nombre]. Le escribimos de Loto Group por su reserva en ' || r.apartamento || ' del ' || to_char(r.llegada, 'DD/MM') || ' al ' || to_char(r.salida, 'DD/MM/YYYY') || '. Ha pasado el plazo de 72 horas y todavía no nos consta el pago de ' || r.precio_total || ' €. Si ya lo ha hecho, envíenos por favor el justificante. Si no recibimos el pago en las próximas 8 horas, la reserva se cancelará automáticamente y las fechas volverán a quedar libres. Gracias.» 🔴 Marca ESTA nota como hecha SOLO cuando el mensaje esté ENVIADO de verdad: desde ese momento corren las 8 horas y el programa CANCELA SOLA la reserva en ICNEA (R-06.12-PAGO-72H).', true, 'pago72');
      insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
        '⏰ Reserva de recepción #' || r.id || ' · ' || cab || ': han pasado 72 h y no consta el pago. Claude le envía ahora al cliente el último aviso: tiene 8 horas para pagar o la reserva SE CANCELA SOLA. Si tenéis el comprobante, pulsad «Ya he recibido el comprobante».', true);
      n := n + 1;

    elsif not exists (select 1 from rec_notas where tipo = 'pago72' and texto like m48 || '%') then
      insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
        m48 || cab || ': han pasado 48 h desde que se cerró y no consta el pago. Mira la conversación y el banco. Si no ha pagado, recuérdaselo amablemente: le quedan 24 horas. Si ya tienes el justificante, apunta el pago (R-06.12-PAGO-72H).', true, 'pago72');
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

-- 2) El programa coge la siguiente reserva que toca cancelar (o una concreta, para mirarla).
create or replace function public.rec_reserva_cancelar_tomar(p_id bigint default null, p_marcar boolean default true)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
declare r privado.rec_reservas;
begin
  select * into r from privado.rec_reservas x
   where case when p_id is not null then x.id = p_id
              else x.icnea_id is not null and (x.estado = 'cancelar'
                   -- una que se quedó a medias hace rato se vuelve a intentar (cancelar dos veces no hace daño: se relee antes)
                   or (x.estado = 'cancelando' and case when x.error like 'CANCELANDO %' then substr(x.error, 12)::timestamptz < now() - interval '10 minutes' else false end)) end
   order by x.creado limit 1 for update skip locked;
  if not found then return null; end if;
  if p_marcar then
    if r.estado not in ('cancelar', 'cancelando') then return jsonb_build_object('id', r.id, 'estado', r.estado, 'no', 'no está para cancelar'); end if;
    -- Última mirada: si en este minuto ha entrado el comprobante o un acuerdo de pago, no se cancela.
    if exists (select 1 from rec_notas c where c.tipo = 'pago72'
                and (c.texto like '💶 COMPROBANTE RECIBIDO · reserva de recepción #' || r.id || ' · %'
                  or c.texto like '🤝 ACUERDO DE PAGO · reserva de recepción #' || r.id || ' · %')) then
      update privado.rec_reservas set estado = 'creada', error = null where id = r.id;
      return jsonb_build_object('id', r.id, 'estado', 'creada', 'no', 'ha entrado el comprobante');
    end if;
    update privado.rec_reservas set estado = 'cancelando', error = 'CANCELANDO ' || now()::text where id = r.id;
  end if;
  return jsonb_build_object('id', r.id, 'estado', r.estado, 'apartamento', r.apartamento,
    'icnea', (select a.icnea from apartamentos a where a.id = r.apartamento),
    'llegada', r.llegada, 'salida', r.salida, 'adultos', r.adultos, 'ninos', r.ninos, 'bebes', r.bebes,
    'nombre', trim(r.nombre || ' ' || coalesce(r.apellidos, '')), 'precio_total', r.precio_total, 'creado_por', r.creado_por, 'icnea_id', r.icnea_id);
end $$;

-- 3) Apuntar cómo ha ido la cancelación y dejar los avisos (sin datos personales del cliente).
create or replace function public.rec_reserva_cancelar_fin(p_id bigint, p_ok boolean, p_nota text)
returns void language plpgsql security definer set search_path = public, privado as $$
declare r privado.rec_reservas; cab text; prueba boolean; pr text := '';
begin
  select * into r from privado.rec_reservas where id = p_id for update;
  if not found or r.estado <> 'cancelando' then return; end if;
  prueba := r.nombre ilike 'PRUEBA%';
  if prueba then pr := '🧪 PRUEBA (no es un cliente real; no hagáis nada). '; end if;
  cab := r.apartamento || ' ' || to_char(r.llegada, 'DD/MM') || ' → ' || to_char(r.salida, 'DD/MM/YYYY') || ' · total ' || r.precio_total || ' € · ICNEA nº ' || r.icnea_id;
  if p_ok then
    update privado.rec_reservas set estado = 'anulada',
           error = 'CANCELADA SOLA por falta de pago el ' || to_char(now() at time zone 'Europe/Madrid', 'DD/MM HH24:MI') where id = p_id;
    -- Si aún quedaba el bloqueo provisional de la app, se quita: las fechas vuelven a estar libres.
    delete from bloqueos b where b.tipo = 'recepcion' and b.apartamento = r.apartamento and b.motivo like 'Reserva recepción #' || r.id || ' (%';
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
      pr || '❌ Reserva de recepción #' || p_id || ' · ' || cab || ': CANCELADA SOLA por falta de pago (72 h + 8 h desde el último aviso). El programa la ha cancelado en ICNEA y lo ha comprobado. Las fechas vuelven a estar libres. Claude se lo comunica al cliente y avisa a Chio.', not prueba);
    if not prueba then insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
      '❌ RESERVA CANCELADA POR FALTA DE PAGO · reserva de recepción #' || p_id || ' · ' || cab || ': el programa YA la ha cancelado en ICNEA (comprobado). No la canceles otra vez. Te toca: 1) escribir al cliente que su reserva ha quedado cancelada por no haber recibido el pago en plazo (sus datos están en privado.rec_reservas); 2) avisar a Chio por WhatsApp.', true, 'pago72'); end if;
  else
    update privado.rec_reservas set estado = 'creada', error = 'CODE CANCELAR: ' || left(coalesce(p_nota, 'fallo'), 200) where id = p_id;
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
      pr || '⚠️ Reserva de recepción #' || p_id || ' · ' || cab || ': sigue sin constar el pago 8 h después del último aviso, pero el programa NO la ha cancelado (' || left(coalesce(p_nota, 'fallo'), 160) || '). Revisadla en ICNEA: si está pagada, pulsad «Ya he recibido el comprobante» (no se apunta dos veces); si de verdad no ha pagado, hay que cancelarla a mano en ICNEA.', not prueba);
    if not prueba then insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
      '⚠️ CANCELACIÓN SIN HACER · reserva de recepción #' || p_id || ' · ' || cab || ': tocaba cancelarla por falta de pago y el programa NO lo ha hecho (' || left(coalesce(p_nota, 'fallo'), 160) || '). Mírala en ICNEA. Si figura pagada: update privado.rec_reservas set estado = ''pagada'', error = null where id = ' || p_id || '; Si no ha pagado: cancélala a mano, pon estado ''anulada'' y avisa al cliente y a Chio.', true, 'pago72'); end if;
  end if;
end $$;

revoke all on function public.rec_reserva_cancelar_tomar(bigint, boolean), public.rec_reserva_cancelar_fin(bigint, boolean, text) from public, anon, authenticated;
grant execute on function public.rec_reserva_cancelar_tomar(bigint, boolean), public.rec_reserva_cancelar_fin(bigint, boolean, text) to service_role;

-- 4) El botón «Ya he recibido el comprobante» también vale si la reserva acaba de entrar en la cola de cancelar.
create or replace function public.rec_reserva_pago(p_k text, p_id bigint) returns text
language plpgsql security definer set search_path = public, privado as $$
declare yo equipo; r privado.rec_reservas; marca text; cab text; prueba boolean;
begin
  yo := _rec(p_k);
  select * into r from privado.rec_reservas where id = p_id for update;
  if found and r.estado in ('pago avisado', 'pagando', 'pagada') then return 'ya'; end if;   -- pulsado dos veces: no pasa nada
  if found and r.estado = 'cancelar' then   -- llegó a tiempo: sale de la cola de cancelar
    update privado.rec_reservas set estado = 'creada' where id = r.id;
    r.estado := 'creada';
  end if;
  if not found or r.estado not in ('pendiente', 'creando', 'creada') or coalesce(r.error, '') like 'CODE PAGO%' then
    raise exception 'no_se_puede' using errcode = 'P0001';
  end if;
  marca := '💶 COMPROBANTE RECIBIDO · reserva de recepción #' || r.id || ' · ';
  if exists (select 1 from rec_notas where tipo = 'pago72' and texto like marca || '%') then return 'ya'; end if;
  prueba := r.nombre ilike 'PRUEBA%';
  cab := r.apartamento || ' ' || to_char(r.llegada, 'DD/MM') || ' → ' || to_char(r.salida, 'DD/MM/YYYY') || ' · total ' || r.precio_total || ' €';
  insert into rec_notas(de, para, apartamento, texto, importante, tipo, hecho, hecho_por) values (yo.nombre, 'Claude', r.apartamento,
    marca || cab || case when prueba then ': 🧪 PRUEBA, no hagas nada.'
      else ': ' || yo.nombre || ' ha marcado en la app que ha recibido el comprobante de pago. La alarma de 72 h queda PARADA: no le reclames el pago al cliente. El pago lo apunta el programa en ICNEA; no lo apuntes tú.' end,
    not prueba, 'pago72', case when prueba then now() end, case when prueba then 'Code' end);
  if r.estado = 'creada' and r.icnea_id is not null then
    if coalesce(r.error, '') like 'CODE CANCELAR: en ICNEA figura un pago%' then
      -- El pago ya está en ICNEA (tarjeta): se da por pagada sin apuntarlo otra vez.
      update privado.rec_reservas set estado = 'pagada', error = null where id = r.id;
    else
      update privado.rec_reservas set estado = 'pago avisado', error = null where id = r.id;
    end if;
  end if;
  insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
    case when prueba then '🧪 PRUEBA (no es un cliente real; no hagáis nada). ' else '' end ||
    '💶 Reserva de recepción #' || r.id || ' · ' || cab || ': comprobante de pago recibido (lo ha marcado ' || yo.nombre || '). La alarma de pago queda parada.', false);
  return 'ok';
end $$;

-- 5) La app de Recepción cuenta las 8 horas desde que el último aviso se ENVIÓ (antes: desde que se pidió).
--    Solo cambia ese dato de rec_panel y añade «aviso72_pedido»; el resto de la función queda igual.
do $$
declare d text := pg_get_functiondef('public.rec_panel(text, date)'::regprocedure);
        viejo text := $v$'aviso72', (select min(n.ts) from rec_notas n where n.tipo = 'pago72' and n.texto like '⏰ PAGO · 72 H SIN PAGO · reserva de recepción #' || r.id || ' · %'),$v$;
        nuevo text := $v$'aviso72', (select min(n.hecho) from rec_notas n where n.tipo = 'pago72' and n.texto like '⏰ PAGO · 72 H SIN PAGO · reserva de recepción #' || r.id || ' · %'),
                 'aviso72_pedido', (select min(n.ts) from rec_notas n where n.tipo = 'pago72' and n.texto like '⏰ PAGO · 72 H SIN PAGO · reserva de recepción #' || r.id || ' · %'),$v$;
begin
  if position('aviso72_pedido' in d) > 0 then return; end if;       -- ya aplicado
  if position(viejo in d) = 0 then raise exception 'rec_panel no es como se esperaba: no se toca'; end if;
  execute replace(d, viejo, nuevo);
end $$;
