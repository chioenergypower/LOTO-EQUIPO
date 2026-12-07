-- 48 · Pagos de las reservas directas (Chio 07/12/2026)
-- «primero la vía del enlace de la Guest App si es más fácil» (tarjeta, se confirma sola en el programa);
-- si no, transferencia a Santander Loto Nevada con captura; también vale el ingreso que se ve en el banco.
-- 72 h para pagar + aviso + 8 h y se cancela sola (eso ya existe: rec_reserva_avisos_pago, sql/16).
-- «siempre Claude tiene que tener un aviso y poner que la reserva la hizo ella».
--
-- 1) Aviso a Claude en cuanto la reserva queda creada en ICNEA (venga de la app de Recepción o de Claude):
--    qué enviar al cliente y quién la cerró.
-- 2) Pago con tarjeta por la Guest App: si ICNEA ya enseña pagado el total (privado.icnea_reservas.prepago,
--    que la sincronización lee de ICNEA), la reserva pasa a «pagada» sola, se para la alarma y se avisa a
--    Claude y a recepción. Pago a medias → aviso a Claude (una vez).
-- Deshacer: drop trigger rec_reserva_aviso_creada on privado.rec_reservas; drop function privado.rec_reserva_aviso_creada();
--           select cron.unschedule('rec-reserva-pago-tarjeta'); drop function privado.rec_reserva_pagos_icnea();

create or replace function privado.rec_reserva_aviso_creada()
returns trigger language plpgsql security definer set search_path = public, privado as $$
begin
  if new.icnea_id is not null and old.icnea_id is null and coalesce(new.nombre, '') not ilike 'PRUEBA%' then
    insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', new.apartamento,
      '📨 ENVIAR CONFIRMACIÓN Y PAGO · reserva de recepción #' || new.id || ' · ' || new.apartamento || ' '
      || to_char(new.llegada, 'DD/MM') || ' → ' || to_char(new.salida, 'DD/MM/YYYY') || ' · total ' || new.precio_total || ' € · ICNEA nº ' || new.icnea_id
      || ' · cerrada por ' || coalesce(new.creado_por, '¿?') || ' (Referencia «Claudia»). Escribe AHORA al cliente (sus datos en privado.rec_reservas #' || new.id
      || ', en su idioma): confirmación + 1) enlace de SU Guest App para pagar con tarjeta (sácalo con icnea_claude(''reserva'', {"numero":"' || new.icnea_id
      || '"}) → guest_app; se confirma solo) y 2) si prefiere transferencia, los datos de Santander Loto Nevada y que mande la captura del ingreso. '
      || 'Plazo: 72 h (si entra antes, el mismo día). Si llega la captura o ves el ingreso en el banco: icnea_claude(''pago_recibido'', {"id":' || new.id || '}). '
      || 'Marca esta nota como hecha cuando el mensaje esté ENVIADO (R-07.12-PAGOS-RESERVAS-DIRECTAS).', true, 'reserva');
  end if;
  return new;
end $$;

drop trigger if exists rec_reserva_aviso_creada on privado.rec_reservas;
create trigger rec_reserva_aviso_creada after update of icnea_id on privado.rec_reservas
  for each row execute function privado.rec_reserva_aviso_creada();

create or replace function privado.rec_reserva_pagos_icnea()
returns integer language plpgsql security definer set search_path = public, privado as $$
declare r record; n integer := 0; cab text; mp text;
begin
  for r in
    select x.id, x.apartamento, x.llegada, x.salida, x.precio_total, x.estado, x.icnea_id, x.nombre, s.prepago
      from privado.rec_reservas x
      join lateral (select s.prepago from privado.icnea_reservas s
                     where s.apartamento = x.apartamento and s.entrada = x.llegada and s.salida = x.salida
                       and s.desaparecida is null and coalesce(s.estado, '') !~* 'cancel|anul'
                     order by s.visto_ultimo desc limit 1) s on true
     where x.estado in ('creada', 'cancelar') and x.icnea_id is not null and coalesce(s.prepago, 0) > 0
  loop
    cab := r.apartamento || ' ' || to_char(r.llegada, 'DD/MM') || ' → ' || to_char(r.salida, 'DD/MM/YYYY') || ' · total ' || r.precio_total || ' € · ICNEA nº ' || r.icnea_id;
    if r.prepago >= r.precio_total - 0.01 then
      update privado.rec_reservas set estado = 'pagada', error = null where id = r.id and estado in ('creada', 'cancelar');
      if r.nombre not ilike 'PRUEBA%' then
        insert into rec_notas(de, para, apartamento, texto, importante, tipo, hecho, hecho_por) values ('Code', 'Claude', r.apartamento,
          '💳 PAGADA EN ICNEA · reserva de recepción #' || r.id || ' · ' || cab || ': ICNEA ya figura pagado el total (' || r.prepago
          || ' €; normalmente tarjeta por la Guest App). Alarma de pago PARADA. No le reclames nada al cliente; si quieres, dale las gracias.', false, 'pago72', now(), 'Code');
        insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
          '💳 Reserva de recepción #' || r.id || ' · ' || cab || ': PAGADA (ICNEA figura pagado el total). La alarma de pago queda parada.', false);
      end if;
      n := n + 1;
    else
      mp := '💳 PAGO PARCIAL EN ICNEA · reserva de recepción #' || r.id || ' · ';
      if r.nombre not ilike 'PRUEBA%' and not exists (select 1 from rec_notas where tipo = 'pago72' and texto like mp || '%') then
        insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
          mp || cab || ': ICNEA figura pagado ' || r.prepago || ' € de ' || r.precio_total || ' €. Mira con el cliente lo que falta (la alarma de 72 h sigue en marcha).', true, 'pago72');
        n := n + 1;
      end if;
    end if;
  end loop;
  return n;
end $$;

revoke all on function privado.rec_reserva_pagos_icnea(), privado.rec_reserva_aviso_creada() from public, anon, authenticated;

select cron.schedule('rec-reserva-pago-tarjeta', '*/5 * * * *', 'select privado.rec_reserva_pagos_icnea();');
