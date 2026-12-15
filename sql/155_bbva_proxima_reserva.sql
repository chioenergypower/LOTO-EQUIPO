-- 155 · La PRÓXIMA reserva directa que cierre Claude se cobra por BBVA (una sola vez).
-- Regla R-15.12-PROXIMA-RESERVA-PAGO-A-BBVA (mientras empiece por «ESTADO: PENDIENTE»). Aplicado 16/12/2026.
-- Cambios (con replace sobre la función viva): privado.rec_pago_bbva(id) nueva;
-- privado.rec_reserva_aviso_creada: nota «ENVIAR CONFIRMACIÓN Y PAGO» con BBVA;
-- public.rec_reserva_pago_tomar: el programa NO apunta ese pago (nota «APUNTAR PAGO … PAGO BBVA»);
-- public.rec_reserva_icnea_fin: «las formas de pago que diga la nota».
-- Deshacer (sin tocar código): poner la regla en «ESTADO: USADA» antes de que se cierre la reserva.
create or replace function privado.rec_pago_bbva(p_id bigint) returns boolean language sql stable security definer set search_path to 'public','privado' as
$f$ select exists(select 1 from rec_notas where texto like '📨 ENVIAR CONFIRMACIÓN Y PAGO · reserva de recepción #' || p_id || ' · %BBVA (excepción única%') $f$;
revoke all on function privado.rec_pago_bbva(bigint) from public;
