-- 154 · Cambiar el TOTAL de una reserva en ICNEA (Chio 15/12/2026: «te quito la regla, puedes cambiar el precio»).
-- Función Edge icnea-cambiar-total (v1): booking_dates_change «update» con LAS MISMAS noches y el precio por noche
-- repartido a partes iguales; relee antes y después (mismas fechas, nada más cambiado, total = el pedido).
-- Probado el 15/12 en una reserva de PRUEBA del piso Loto (300 → 345,50 €, luego anulada) y usado en el grupo
-- de ene–feb 2027: Loto, Luz y Montaña 6.045 → 6.778,75; Valle 5.545 → 6.278,75 (total del grupo = 62.500, igual que la factura).
-- Uso: select privado.icnea_cambiar_total('<nº ICNEA>', <total>, true /*ensayo*/, false /*solo prueba*/);
create or replace function privado.icnea_cambiar_total(p_numero text, p_total numeric, p_ensayo boolean default true, p_solo_prueba boolean default false)
returns jsonb language plpgsql security definer set search_path to 'public','privado','extensions' as $$
declare v_t timestamptz := clock_timestamp(); r record; v_res jsonb; v_pisos jsonb;
begin
  select jsonb_object_agg('3105' || a.icnea, a.id) into v_pisos from apartamentos a where a.icnea is not null;
  perform http_set_curlopt('CURLOPT_TIMEOUT_MS', '90000');
  select * into r from http(('POST', 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/icnea-cambiar-total',
    array[http_header('x-reloj-clave', (select decrypted_secret from vault.decrypted_secrets where name = 'reloj_clave'))],
    'application/json', jsonb_build_object('numero', regexp_replace(coalesce(p_numero,''), '\D', '', 'g'), 'total', p_total, 'ensayo', p_ensayo,
      'pisos', v_pisos, 'solo_prueba', p_solo_prueba, 'solo_piso', (select '3105' || a.icnea from apartamentos a where a.id = 'Loto'))::text)::http_request);
  v_res := r.content::jsonb;
  insert into privado.icnea_claude_log(accion, apartamento, ok, llamadas, ms, resultado)
  values (case when p_ensayo then 'cambiar_total (ensayo)' else 'cambiar_total' end, v_res->>'apartamento', coalesce((v_res->>'ok')::boolean, false), 3,
          (extract(epoch from clock_timestamp() - v_t) * 1000)::int,
          left(coalesce(v_res->>'motivo', v_res->>'aviso', v_res->>'error', (v_res->>'total_antes') || ' → ' || coalesce(v_res->>'total_despues', v_res->>'total_pedido')), 120));
  return v_res;
end $$;
revoke all on function privado.icnea_cambiar_total(text, numeric, boolean, boolean) from public, anon, authenticated;
