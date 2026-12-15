-- 155 · Apuntar en ICNEA un pago recibido (transferencia) en cualquier reserva (Chio 16/12/2026: el grupo de ene–feb 2027 ha pagado).
-- Función Edge icnea-apuntar-pago: booking_payments_change; nunca paga de más (si ya está pagada no hace nada); relee y comprueba
-- que lo pagado sube justo el importe. Sin importe = lo que falta. Sin fecha = ahora (UTC, como rec-reserva-icnea).
-- OJO: ICNEA no apunta un pago con fecha anterior a la de la reserva (prueba del 16/12 con una reserva recién creada).
-- Uso: select privado.icnea_apuntar_pago('<nº ICNEA>', null /*importe*/, null /*fecha*/, true /*ensayo*/, false /*solo prueba*/);
create or replace function privado.icnea_apuntar_pago(p_numero text, p_importe numeric default null, p_fecha date default null, p_ensayo boolean default true, p_solo_prueba boolean default false)
returns jsonb language plpgsql security definer set search_path to 'public','privado','extensions' as $$
declare v_t timestamptz := clock_timestamp(); r record; v_res jsonb; v_pisos jsonb;
begin
  select jsonb_object_agg('3105' || a.icnea, a.id) into v_pisos from apartamentos a where a.icnea is not null;
  perform http_set_curlopt('CURLOPT_TIMEOUT_MS', '90000');
  select * into r from http(('POST', 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/icnea-apuntar-pago',
    array[http_header('x-reloj-clave', (select decrypted_secret from vault.decrypted_secrets where name = 'reloj_clave'))],
    'application/json', jsonb_build_object('numero', regexp_replace(coalesce(p_numero,''), '\D', '', 'g'), 'importe', p_importe, 'fecha', p_fecha, 'ensayo', p_ensayo,
      'pisos', v_pisos, 'solo_prueba', p_solo_prueba, 'solo_piso', (select '3105' || a.icnea from apartamentos a where a.id = 'Loto'))::text)::http_request);
  v_res := r.content::jsonb;
  insert into privado.icnea_claude_log(accion, apartamento, ok, llamadas, ms, resultado)
  values (case when p_ensayo then 'apuntar_pago (ensayo)' else 'apuntar_pago' end, v_res->>'apartamento', coalesce((v_res->>'ok')::boolean, false), 3,
          (extract(epoch from clock_timestamp() - v_t) * 1000)::int,
          left(coalesce(v_res->>'motivo', v_res->>'error', 'pagado ' || (v_res->>'pagado_antes') || ' → ' || coalesce(v_res->>'pagado_despues', '?')), 120));
  return v_res;
end $$;
revoke all on function privado.icnea_apuntar_pago(text, numeric, date, boolean, boolean) from public, anon, authenticated;
