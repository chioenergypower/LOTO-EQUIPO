-- 175 · Chio 18/12: cuando CLAUDE crea una reserva (y ya tiene nº de ICNEA), Santi recibe un mensaje para comprobarla.
-- Solo las de Claude. No es urgente: sale en «💬 Mensajes» de Recepción.
create or replace function privado.rec_reserva_aviso_claude() returns trigger
language plpgsql security definer set search_path = public, privado as $f$
begin
  if coalesce(new.creado_por, '') = 'Claude' and new.icnea_id is not null
     and (tg_op = 'INSERT' or old.icnea_id is null)
     and coalesce(new.nombre, '') not ilike 'PRUEBA%' then
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', new.apartamento,
      '🆕 Claude ha creado una reserva nueva · ' || new.apartamento || ' · ' || to_char(new.llegada, 'DD/MM/YYYY') || ' → '
      || to_char(new.salida, 'DD/MM/YYYY') || ' · ' || coalesce(new.adultos, 0) + coalesce(new.ninos, 0) || ' pers. · '
      || coalesce(new.precio_total::text || ' €', 'sin precio') || ' · ICNEA nº ' || new.icnea_id
      || '. Compruébala en ICNEA: piso, fechas, personas y precio.', false);
  end if;
  return new;
end $f$;
revoke all on function privado.rec_reserva_aviso_claude() from public;
create trigger rec_reserva_aviso_claude after insert or update of icnea_id on privado.rec_reservas
  for each row execute function privado.rec_reserva_aviso_claude();
