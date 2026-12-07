-- 52 · Claude recepción puede CERRAR y ABRIR noches en ICNEA (Chio 07/12/2026: «Cerrar o abrir noches… Te digo a todo que sí»)
-- Usa la función icnea-cerrar-fechas (EN REAL desde el 05/12: comprueba en la base y en ICNEA que las noches están libres,
-- cierra/abre con availability_block, vuelve a leer y anota todo en privado.icnea_cambios).
-- Puerta: privado.icnea_claude('cerrar_noches' | 'abrir_noches', '{"apartamento":"Loto","desde":"2026-12-20","hasta":"2026-12-20","ensayo":false}')
--   desde y hasta son NOCHES, las dos incluidas. ensayo:true = lo comprueba todo y no cambia nada.
-- Deshacer: volver a la copia COPIA-ICNEA-CLAUDE-ANTES-52 de privado.reglas_proyecto.

do $$
declare d text; n int;
begin
  d := pg_get_functiondef('privado.icnea_claude(text,jsonb)'::regprocedure);
  insert into privado.reglas_proyecto(clave, titulo, contenido, actualizado)
  values ('COPIA-ICNEA-CLAUDE-ANTES-52', 'Copia de privado.icnea_claude antes del SQL 52', d, now())
  on conflict (clave) do update set contenido = excluded.contenido, actualizado = now();

  n := length(d);
  d := replace(d, $a$  select jsonb_object_agg('3105' || a.icnea, a.id) into v_pisos from apartamentos a where a.icnea is not null;$a$,
$b$  -- 2 ter) Cerrar y abrir noches (SQL 52, Chio 07/12): por la función icnea-cerrar-fechas, que lo comprueba todo antes y después
  if v_accion in ('cerrar_noches', 'abrir_noches') then
    select a.id into v_apto from apartamentos a where a.icnea is not null and lower(a.id) = lower(trim(coalesce(p_params->>'apartamento', '')));
    if v_apto is null then return jsonb_build_object('ok', false, 'motivo', 'no conozco ese piso en ICNEA: ' || left(coalesce(p_params->>'apartamento', ''), 40)); end if;
    perform http_set_curlopt('CURLOPT_TIMEOUT_MS', '90000');
    begin
      select * into r from http(('POST', 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/icnea-cerrar-fechas',
        array[http_header('x-reloj-clave', (select decrypted_secret from vault.decrypted_secrets where name = 'reloj_clave'))],
        'application/json', jsonb_build_object('accion', case when v_accion = 'cerrar_noches' then 'cerrar' else 'abrir' end, 'apartamento', v_apto,
          'desde', p_params->>'desde', 'hasta', coalesce(p_params->>'hasta', p_params->>'desde'),
          'ensayo', coalesce((p_params->>'ensayo')::boolean, false))::text)::http_request);
      v_res := r.content::jsonb;
    exception when others then
      insert into privado.icnea_claude_log(accion, apartamento, ok, llamadas, ms, resultado)
      values (v_accion, v_apto, false, 0, (extract(epoch from clock_timestamp() - v_t) * 1000)::int, 'error: la función no contesta');
      return jsonb_build_object('ok', false, 'error', 'la función de cierres no contesta; repite en un minuto');
    end;
    insert into privado.icnea_claude_log(accion, apartamento, ok, llamadas, ms, resultado)
    values (v_accion, v_apto, coalesce((v_res->>'ok')::boolean, false), 2, (extract(epoch from clock_timestamp() - v_t) * 1000)::int,
            case when coalesce((v_res->>'ok')::boolean, false) then 'ok' else left(coalesce(v_res->>'motivo', v_res->>'error', 'estado ' || r.status), 120) end);
    return v_res || jsonb_build_object('recuerda', 'desde y hasta son NOCHES (las dos incluidas). Abre solo noches que sepas por qué se cerraron; si las cerró Chio o es un propietario, pregúntale.');
  end if;

  select jsonb_object_agg('3105' || a.icnea, a.id) into v_pisos from apartamentos a where a.icnea is not null;$b$);
  if length(d) = n then raise exception 'no encontré dónde poner cerrar/abrir noches'; end if;

  n := length(d);
  d := replace(d, $a$'pago_recibido {id, nota?}', 'estado_reserva {id}'));$a$,
                  $b$'pago_recibido {id, nota?}', 'estado_reserva {id}', 'cerrar_noches {apartamento, desde, hasta, ensayo?}', 'abrir_noches {apartamento, desde, hasta, ensayo?}'));$b$);
  if length(d) = n then raise exception 'no encontré la lista de acciones'; end if;

  execute d;
end $$;
