-- 181 · 21/12/2026 · Orden de Chio: la misma puerta de ICNEA que tiene Claude recepción (sql/180), también en
-- el panel de Chio y en la app de Recepción (Santi y quien lleve el móvil).
-- Una sola función para las dos apps: public.rec_icnea(p_k, p_accion, p)
--   ver               {numero}                       → ficha de ICNEA + lista de pisos
--   cambiar_piso      {numero, apartamento_destino}
--   confirmar_reserva {numero}
--   cambiar_fechas    {numero, entrada, salida, total}
--   cambiar_total     {numero, total}
--   apuntar_pago      {numero, importe}
--   cancelar_reserva  {numero, motivo}
-- Todas aceptan "ensayo": true (comprueba sin cambiar nada). Las apps primero comprueban y luego hacen.
-- Queda en privado.icnea_claude_log con pedido_por = quien lo hizo (chio, santi…).
-- Cuando se hace de verdad, nota a Claude recepción (sin nº de reserva) para que escriba al cliente si hace falta.
-- Además (hecho ya el 21/12 por orden de Chio): ajustes.icnea_claude_canales = "si" (Booking y Airbnb abiertas).

create or replace function public.rec_icnea(p_k text, p_accion text, p jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = public, privado as $f$
declare
  yo equipo; r jsonb; v_acc text := lower(trim(coalesce(p_accion, '')));
  v_num text := regexp_replace(coalesce(p->>'numero', ''), '\D', '', 'g');
  v_ens boolean := coalesce((p->>'ensayo')::boolean, false);
  v_desde text; v_txt text; v_d jsonb;
begin
  yo := _quien(p_k);
  if yo.id <> 'chio' and yo.rol <> 'recepcion' then raise exception 'solo_recepcion' using errcode = 'P0001'; end if;
  if v_num !~ '^\d{3,9}$' then return jsonb_build_object('ok', false, 'motivo', 'Escribe el nº de reserva de ICNEA (solo cifras).'); end if;
  v_desde := case when yo.id = 'chio' then 'su panel' else 'la app de Recepción' end;

  if v_acc = 'ver' then
    r := privado.icnea_claude('reserva', jsonb_build_object('numero', v_num));
    return r || jsonb_build_object('pisos', (select jsonb_agg(a.id order by a.id) from apartamentos a where a.icnea is not null and a.id <> 'KOMODIN'));
  end if;

  if v_acc not in ('cambiar_piso', 'confirmar_reserva', 'cambiar_fechas', 'cambiar_total', 'apuntar_pago', 'cancelar_reserva') then
    return jsonb_build_object('ok', false, 'motivo', 'Esa acción no existe aquí.');
  end if;

  r := privado.icnea_claude(v_acc,
         jsonb_build_object('numero', v_num, 'ensayo', v_ens, 'pedido_por', yo.id, 'orden', 'Lo ha hecho ' || yo.nombre || ' desde ' || v_desde)
         || jsonb_strip_nulls(jsonb_build_object(
              'apartamento_destino', p->>'apartamento_destino', 'entrada', p->>'entrada', 'salida', p->>'salida',
              'total', nullif(p->>'total', '')::numeric, 'importe', nullif(p->>'importe', '')::numeric,
              'fecha', p->>'fecha', 'motivo', left(coalesce(p->>'motivo', ''), 200))));

  if coalesce((r->>'ok')::boolean, false) and not v_ens and not coalesce((r->>'sin_cambios')::boolean, false) then
    v_d := coalesce(r->'despues', r->'ahora', '{}');
    v_txt := case v_acc
      when 'cambiar_piso' then 'ha CAMBIADO DE PISO una reserva: ahora en ' || coalesce(v_d->>'apartamento', p->>'apartamento_destino', '?')
      when 'confirmar_reserva' then 'ha CONFIRMADO una reserva de ' || coalesce(v_d->>'apartamento', r->>'apartamento', '?')
      when 'cambiar_fechas' then 'ha CAMBIADO LAS FECHAS de una reserva de ' || coalesce(v_d->>'apartamento', '?')
      when 'cambiar_total' then 'ha CAMBIADO EL TOTAL de una reserva de ' || coalesce(r->>'apartamento', '?') || ' a ' || coalesce(r->>'total_despues', p->>'total') || ' €'
      when 'apuntar_pago' then 'ha APUNTADO UN PAGO de ' || coalesce(p->>'importe', '?') || ' € en una reserva de ' || coalesce(r->>'apartamento', '?')
      else 'ha CANCELADO una reserva de ' || coalesce(v_d->>'apartamento', '?') end;
    if v_d ? 'entrada' then v_txt := v_txt || ' (' || to_char((v_d->>'entrada')::date, 'DD/MM') || ' → ' || to_char((v_d->>'salida')::date, 'DD/MM') || ')'; end if;
    insert into rec_notas (de, para, apartamento, texto, importante, tipo)
    values (yo.nombre, 'Claude', coalesce(v_d->>'apartamento', r->>'apartamento'),
            '✏️ ' || upper(yo.nombre) || ' ' || v_txt || ' desde ' || v_desde || '. Ya está hecho en ICNEA: no lo repitas. Si hace falta, escribe al cliente.',
            false, 'aviso');
  end if;
  return r;
end $f$;
revoke all on function public.rec_icnea(text, text, jsonb) from public;
grant execute on function public.rec_icnea(text, text, jsonb) to anon, authenticated;
