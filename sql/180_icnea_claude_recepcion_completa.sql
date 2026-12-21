-- 180 · Puerta de ICNEA de Claude recepción: todo lo que hace recepción en el panel (orden de Chio del 21/12/2026).
-- Acciones nuevas: cambiar_piso, confirmar_reserva, cambiar_fechas / quitar_noches, cancelar_reserva, apuntar_pago, cambiar_total.
-- abrir_noches (y su alias «desbloquear»): Claude solo abre noches que cerró él, o con orden de Chio.
-- La función de antes se conserva como privado.icnea_claude_v8 y sigue haciendo todo lo demás.
-- Va con la función icnea-claude v9.

-- 1) Registro: quién lo pidió y los datos de la acción (fechas, piso de destino…; nunca datos del cliente)
alter table privado.icnea_claude_log add column if not exists pedido_por text, add column if not exists detalle jsonb;

-- 2) Modos (empiezan cerrados): las acciones nuevas solo en reservas PRUEBA del piso Loto, y nada sobre Booking/Airbnb
insert into ajustes(clave, valor) values ('icnea_claude_escritura_nuevas', '"prueba"'), ('icnea_claude_canales', '"no"') on conflict (clave) do nothing;

-- 3) La función de antes pasa a llamarse icnea_claude_v8 (sin cambios)
alter function privado.icnea_claude(text, jsonb) rename to icnea_claude_v8;

create or replace function privado.icnea_claude(p_accion text, p_params jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = public, privado, extensions as $f$
declare
  -- Lo que sigue prohibido (sql/180 quitó cambiar_piso, cancelar_reserva y desbloquear, que ya están programadas)
  prohibidas constant text[] := array['cancelar', 'pago', 'pagos', 'pago_anadir', 'pago_borrar', 'anadir_pago', 'borrar_pago',
                                      'precio', 'precios', 'cambiar_precio', 'crear', 'crear_reserva', 'no_show', 'noshow'];
  con_orden constant text[] := array['cambiar_fechas', 'quitar_noches', 'cancelar_reserva', 'apuntar_pago', 'cambiar_total'];
  v_accion text := lower(trim(coalesce(p_accion, '')));
  v_t timestamptz := clock_timestamp();
  v_ctx text; v_dentro boolean;
  v_pedido text := lower(trim(coalesce(p_params->>'pedido_por', '')));
  v_orden text := left(trim(coalesce(p_params->>'orden', '')), 200);
  v_ensayo boolean := coalesce((p_params->>'ensayo')::boolean, false);
  v_num text := regexp_replace(coalesce(p_params->>'numero', ''), '\D', '', 'g');
  v_prueba boolean := coalesce((select valor #>> '{}' from ajustes where clave = 'icnea_claude_escritura_nuevas'), 'prueba') <> 'real';
  v_canales boolean := coalesce((select valor #>> '{}' from ajustes where clave = 'icnea_claude_canales'), 'no') = 'si';
  v_loto text := (select '3105' || a.icnea from apartamentos a where a.id = 'Loto');
  v_pisos jsonb; v_cuerpo jsonb; v_res jsonb; v_det jsonb; v_apto text; v_dest text; v_plazas int; r record; v_f jsonb;
  v_d1 date; v_d2 date; v_maxid bigint;
begin
  -- ¿Lo llama Claude directamente o lo llama otra función de la base (panel de Chio, portal, relojes)?
  get diagnostics v_ctx = pg_context;
  v_dentro := position(E'\n' in coalesce(v_ctx, '')) > 0;
  if v_accion = 'desbloquear' then v_accion := 'abrir_noches'; end if;
  if v_accion = 'quitar_noches' then v_accion := 'cambiar_fechas'; end if;

  if v_accion = any(prohibidas) then
    insert into privado.icnea_claude_log(accion, ok, llamadas, ms, resultado, pedido_por) values (left(v_accion, 40), false, 0, 0, 'prohibida', nullif(v_pedido, ''));
    return jsonb_build_object('ok', false, 'prohibida', true, 'motivo',
      'Esa acción no está en la puerta. Para pagos usa apuntar_pago, para el precio cambiar_total, para crear cerrar_reserva y para cancelar cancelar_reserva (con orden de Chio).');
  end if;

  -- Acciones que solo se hacen con orden de Chio: tiene que venir pedido_por = chio y la orden en sus palabras
  if v_accion = any(con_orden) and not v_dentro and (v_pedido <> 'chio' or length(v_orden) < 5) then
    insert into privado.icnea_claude_log(accion, ok, llamadas, ms, resultado, pedido_por) values (v_accion, false, 0, 0, 'sin orden de Chio', nullif(v_pedido, ''));
    return jsonb_build_object('ok', false, 'motivo', v_accion || ' solo se hace con orden de Chio: pon pedido_por = "chio" y en «orden» lo que te ha dicho (sin datos del cliente).');
  end if;

  -- abrir_noches: si lo pide Claude, solo noches que cerró él (registro de cerrar_noches) o con orden de Chio
  if v_accion = 'abrir_noches' and not v_dentro and v_pedido <> 'chio' then
    v_d1 := (p_params->>'desde')::date; v_d2 := coalesce((p_params->>'hasta')::date, v_d1);
    if not exists (select 1 from privado.icnea_claude_log l where l.accion = 'cerrar_noches' and l.ok
                     and lower(l.apartamento) = lower(trim(coalesce(p_params->>'apartamento', '')))
                     and coalesce((l.detalle->>'ensayo')::boolean, false) = false
                     and (l.detalle->>'desde')::date <= v_d1 and coalesce(l.detalle->>'hasta', l.detalle->>'desde')::date >= v_d2) then
      insert into privado.icnea_claude_log(accion, apartamento, ok, llamadas, ms, resultado, detalle)
      values ('abrir_noches', p_params->>'apartamento', false, 0, 0, 'no las cerró Claude', jsonb_build_object('desde', v_d1, 'hasta', v_d2));
      return jsonb_build_object('ok', false, 'motivo', 'Esas noches no las cerraste tú por esta puerta. Solo se abren con orden de Chio: pon pedido_por = "chio" y su orden en «orden».');
    end if;
  end if;

  -- Todo lo de antes lo sigue haciendo la función v8. cerrar_noches y abrir_noches quedan apuntadas con sus fechas.
  if v_accion not in ('cambiar_piso', 'confirmar_reserva', 'cambiar_fechas', 'cancelar_reserva', 'apuntar_pago', 'cambiar_total') then
    select coalesce(max(id), 0) into v_maxid from privado.icnea_claude_log;   -- 180b: la fila que escriba v8 será posterior
    v_res := privado.icnea_claude_v8(v_accion, p_params);
    if v_accion in ('cerrar_noches', 'abrir_noches') then
      update privado.icnea_claude_log set detalle = jsonb_build_object('desde', p_params->>'desde', 'hasta', coalesce(p_params->>'hasta', p_params->>'desde'), 'ensayo', v_ensayo),
             pedido_por = coalesce(nullif(v_pedido, ''), case when v_dentro then 'base' else 'claude' end)
       where id = (select max(id) from privado.icnea_claude_log where accion = v_accion and id > v_maxid);
    end if;
    return v_res;
  end if;

  if v_num !~ '^\d{3,9}$' then return jsonb_build_object('ok', false, 'motivo', 'falta el número de reserva de ICNEA (solo cifras)'); end if;
  v_det := jsonb_build_object('ensayo', v_ensayo, 'orden', nullif(v_orden, ''));
  select jsonb_object_agg('3105' || a.icnea, a.id) into v_pisos from apartamentos a where a.icnea is not null;

  -- Pagos y total: funciones de Code ya probadas; antes se mira en ICNEA el canal y si es de prueba
  if v_accion in ('apuntar_pago', 'cambiar_total') then
    v_f := privado.icnea_claude_v8('reserva', jsonb_build_object('numero', v_num));
    if not coalesce((v_f->>'ok')::boolean, false) then return jsonb_build_object('ok', false, 'motivo', 'no encuentro esa reserva en ICNEA'); end if;
    if (v_f #>> '{reserva,canal}') ~* 'booking|airbnb' and not v_canales then
      v_res := jsonb_build_object('ok', false, 'canal', v_f #>> '{reserva,canal}', 'motivo', 'Es de ' || (v_f #>> '{reserva,canal}') || ': todavía no está probado que no descuadre el canal. Hazlo desde el canal y avisa a Chio.');
    elsif v_prueba and not ((v_f #>> '{reserva,apartamento}') = 'Loto' and (v_f #>> '{reserva,cliente,nombre}') like 'PRUEBA%') then
      v_res := jsonb_build_object('ok', false, 'motivo', 'Estas acciones están todavía en modo PRUEBA: solo en reservas de prueba del piso Loto.');
    elsif v_accion = 'cambiar_total' then
      if coalesce((p_params->>'total')::numeric, 0) <= 0 then return jsonb_build_object('ok', false, 'motivo', 'falta «total»: el total nuevo que ha dicho Chio'); end if;
      v_det := v_det || jsonb_build_object('total', (p_params->>'total')::numeric);
      v_res := privado.icnea_cambiar_total(v_num, (p_params->>'total')::numeric, v_ensayo, v_prueba);
    else
      if coalesce((p_params->>'importe')::numeric, 0) <= 0 then return jsonb_build_object('ok', false, 'motivo', 'falta «importe»'); end if;
      v_det := v_det || jsonb_build_object('importe', (p_params->>'importe')::numeric, 'fecha', p_params->>'fecha');
      v_res := privado.icnea_apuntar_pago(v_num, (p_params->>'importe')::numeric, (p_params->>'fecha')::date, v_ensayo, v_prueba)
               || jsonb_build_object('ojo', 'ICNEA a veces no enseña el pago hasta que la reserva cambia. NO lo repitas aunque «pagado» siga igual: apunta que ya está hecho y avisa a Chio.');
    end if;
    insert into privado.icnea_claude_log(accion, apartamento, ok, llamadas, ms, resultado, pedido_por, detalle)
    values (v_accion, v_f #>> '{reserva,apartamento}', coalesce((v_res->>'ok')::boolean, false), 1, (extract(epoch from clock_timestamp() - v_t) * 1000)::int,
            case when coalesce((v_res->>'ok')::boolean, false) then 'ok' else left(coalesce(v_res->>'motivo', v_res->>'error', 'error'), 120) end, nullif(v_pedido, ''), v_det);
    return v_res;
  end if;

  -- cambiar_piso, confirmar_reserva, cambiar_fechas y cancelar_reserva: función icnea-claude v9
  v_cuerpo := jsonb_build_object('accion', v_accion, 'pisos', v_pisos, 'numero', v_num, 'ensayo', v_ensayo, 'canales_ok', v_canales)
              || case when v_prueba then jsonb_build_object('solo_piso', v_loto) else '{}' end;
  if v_accion = 'cambiar_piso' then
    select a.id, '3105' || a.icnea, coalesce(f.plazas_reales, f.plazas_junta) into v_apto, v_dest, v_plazas
      from apartamentos a left join apartamentos_ficha f on f.id = a.id
     where a.icnea is not null and a.id <> 'KOMODIN' and lower(a.id) = lower(trim(coalesce(p_params->>'apartamento_destino', p_params->>'destino', '')));
    if v_dest is null then return jsonb_build_object('ok', false, 'motivo', 'no conozco ese piso de destino en ICNEA: ' || left(coalesce(p_params->>'apartamento_destino', ''), 40)); end if;
    v_cuerpo := v_cuerpo || jsonb_build_object('destino', v_dest, 'plazas_destino', v_plazas);
    v_det := v_det || jsonb_build_object('destino', v_apto, 'plazas', v_plazas);
  elsif v_accion = 'cambiar_fechas' then
    v_cuerpo := v_cuerpo || jsonb_build_object('entrada', p_params->>'entrada', 'salida', p_params->>'salida', 'total', nullif(p_params->>'total', '')::numeric);
    v_det := v_det || jsonb_build_object('entrada', p_params->>'entrada', 'salida', p_params->>'salida', 'total', p_params->>'total');
  elsif v_accion = 'cancelar_reserva' then
    v_det := v_det || jsonb_build_object('motivo', left(coalesce(p_params->>'motivo', ''), 200));
  end if;

  perform http_set_curlopt('CURLOPT_TIMEOUT_MS', '140000');
  begin
    select * into r from http(('POST', 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/icnea-claude',
      array[http_header('x-reloj-clave', (select decrypted_secret from vault.decrypted_secrets where name = 'reloj_clave'))],
      'application/json', v_cuerpo::text)::http_request);
    v_res := r.content::jsonb;
  exception when others then
    insert into privado.icnea_claude_log(accion, ok, llamadas, ms, resultado, pedido_por, detalle)
    values (v_accion, false, 0, (extract(epoch from clock_timestamp() - v_t) * 1000)::int, 'error: la función no contesta', nullif(v_pedido, ''), v_det);
    return jsonb_build_object('ok', false, 'error', 'la función de ICNEA no contesta; mira la ficha antes de repetir');
  end;
  insert into privado.icnea_claude_log(accion, apartamento, ok, llamadas, ms, resultado, pedido_por, detalle)
  values (v_accion, coalesce(v_res #>> '{antes,apartamento}', v_res #>> '{ahora,apartamento}', v_res->>'apartamento', v_apto), coalesce((v_res->>'ok')::boolean, false), coalesce((v_res->>'llamadas')::int, 0),
          (extract(epoch from clock_timestamp() - v_t) * 1000)::int,
          case when coalesce((v_res->>'ok')::boolean, false) then 'ok' else left(coalesce(v_res->>'motivo', v_res->>'aviso', v_res->>'icnea_dice', v_res->>'error', 'estado ' || r.status), 120) end,
          coalesce(nullif(v_pedido, ''), 'claude'), v_det || jsonb_build_object('despues', v_res->'despues'));
  return v_res || case when v_prueba then jsonb_build_object('modo', 'PRUEBA: solo reservas de prueba del piso Loto') else '{}' end;
end $f$;
revoke all on function privado.icnea_claude(text, jsonb) from public, anon, authenticated;
revoke all on function privado.icnea_claude_v8(text, jsonb) from public, anon, authenticated;

-- 180b (aplicado el mismo 21/12): la fila del registro se busca por id (no por hora) para apuntar las fechas de cerrar/abrir noches,
-- y el piso se apunta también en ensayos y confirmaciones. Pruebas del 21/12 en la reserva PRUEBA de Loto (ICNEA 101962, cancelada).
-- Después de probar: update ajustes set valor = '"real"' where clave = 'icnea_claude_escritura_nuevas';  (Booking/Airbnb siguen en "no")
