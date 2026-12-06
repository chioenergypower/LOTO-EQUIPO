-- 14 · Alarma de pago de las reservas directas: 72 horas (06/12/2026)
-- Regla de Chio del 06/12/2026: toda reserva que hagamos nosotros o Claude se paga en 72 horas;
-- Claude tiene una alarma; si pasan las 72 h se le escribe al cliente que o paga en las próximas
-- horas o la reserva se cancela automáticamente.
-- Solo AÑADE una función y un reloj. No cambia ni borra tablas, columnas ni datos.
-- El programa SOLO avisa (notas para Claude y mensajes para recepción). No escribe al cliente ni cancela nada.

create or replace function public.rec_reserva_avisos_pago() returns integer
language plpgsql security definer set search_path = public, privado as $$
declare r record; n integer := 0; cab text; m48 text; m72 text; m96 text; hecho72 timestamptz;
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
     order by x.creado
  loop
    cab := 'reserva de recepción #' || r.id || ' · ';
    m48 := '⏳ PAGO · QUEDAN 24 H · ' || cab;
    m72 := '⏰ PAGO · 72 H SIN PAGO · ' || cab;
    m96 := '🔴 PAGO · SIGUE SIN PAGAR · ' || cab;
    cab := r.apartamento || ' ' || to_char(r.llegada, 'DD/MM') || ' → ' || to_char(r.salida, 'DD/MM/YYYY')
           || ' · total ' || r.precio_total || ' €' || coalesce(' · ICNEA nº ' || r.icnea_id, ' · en la app figura SIN crear en ICNEA');
    select min(ts) into hecho72 from rec_notas where tipo = 'pago72' and texto like m72 || '%';

    if hecho72 is not null then
      -- 3) 24 h después del último aviso sigue sin pagar
      if hecho72 < now() - interval '24 hours'
         and not exists (select 1 from rec_notas where tipo = 'pago72' and texto like m96 || '%') then
        insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
          m96 || cab || ': 24 h después del último aviso sigue sin constar el pago. Revisa antes la conversación y el banco. Si de verdad no ha pagado: se cancela la reserva, se abren las fechas y se avisa a Chio (R-06.12-PAGO-72H y R-20.10).', true, 'pago72');
        insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
          '🔴 Reserva de recepción #' || r.id || ' · ' || cab || ': sigue SIN PAGAR después del último aviso. Llamad al cliente; si no paga, se cancela y se abren las fechas.', true);
        n := n + 1;
      end if;
    elsif r.horas >= 72 then
      -- 2) Se cumplen las 72 h
      insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
        m72 || cab || ': se ha cumplido el plazo de 72 h y no consta el pago. Si ya tienes el justificante, apunta el pago y no le escribas. Si no, escríbele HOY (sus datos están en privado.rec_reservas): «Hola, [nombre]. Le escribimos de Loto Group por su reserva en ' || r.apartamento || ' del ' || to_char(r.llegada, 'DD/MM') || ' al ' || to_char(r.salida, 'DD/MM/YYYY') || '. Ha pasado el plazo de 72 horas y todavía no nos consta el pago de ' || r.precio_total || ' €. Si ya lo ha hecho, envíenos por favor el justificante. Si no recibimos el pago en las próximas horas, la reserva se cancelará automáticamente y las fechas volverán a quedar libres. Gracias.» (R-06.12-PAGO-72H)', true, 'pago72');
      insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
        '⏰ Reserva de recepción #' || r.id || ' · ' || cab || ': han pasado 72 h y no consta el pago. Claude le escribe hoy al cliente: o paga en las próximas horas o se cancela.', false);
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

revoke all on function public.rec_reserva_avisos_pago() from public, anon, authenticated;
grant execute on function public.rec_reserva_avisos_pago() to service_role;

-- Reloj: cada 15 minutos. Para pararlo: select cron.unschedule('rec-reserva-pago-72h');
select cron.schedule('rec-reserva-pago-72h', '*/15 * * * *', $cron$ select public.rec_reserva_avisos_pago(); $cron$);
