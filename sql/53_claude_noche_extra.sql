-- 53 · Claude recepción puede AÑADIR NOCHES (noche extra) a una reserva de ICNEA (Chio 07/12/2026: «noches extra… Te digo a todo que sí»)
-- Función icnea-claude v6, acción noche_extra: lee la reserva, comprueba que las noches nuevas están libres, manda TODAS las noches
-- (las de antes con su precio y las nuevas con el precio que se diga) con booking_dates_change «update», relee y comprueba.
-- Probado en real el 07/12 en una reserva PRUEBA del piso Loto (salida 24→25/02/2027, total 50→100 €; luego anulada).
-- Puerta: privado.icnea_claude('noche_extra', '{"numero":"<nº ICNEA>","hasta":"<nueva salida>","precio":<€ por noche>,"ensayo":true}')
-- Deshacer: COPIA-ICNEA-CLAUDE-ANTES-53 de privado.reglas_proyecto y desplegar icnea-claude v5.
-- (Aplicado como migración claude_noche_extra_20261207.)
do $$
declare d text; n int;
begin
  d := pg_get_functiondef('privado.icnea_claude(text,jsonb)'::regprocedure);
  insert into privado.reglas_proyecto(clave, titulo, contenido, actualizado)
  values ('COPIA-ICNEA-CLAUDE-ANTES-53', 'Copia de privado.icnea_claude antes del SQL 53', d, now())
  on conflict (clave) do update set contenido = excluded.contenido, actualizado = now();
  n := length(d);
  d := replace(d, $a$  elsif v_accion in ('obs_reserva', 'hora_llegada', 'hora_salida') then$a$,
$b$  elsif v_accion = 'noche_extra' then
    -- SQL 53: añadir noches al final (precio por noche extra según las reglas de Chio)
    v_cuerpo := v_cuerpo || jsonb_build_object('numero', regexp_replace(coalesce(p_params->>'numero', ''), '\D', '', 'g'),
                                               'hasta', p_params->>'hasta', 'precio', nullif(p_params->>'precio', '')::numeric,
                                               'ensayo', coalesce((p_params->>'ensayo')::boolean, false));
    if coalesce((select valor #>> '{}' from ajustes where clave = 'icnea_claude_escritura'), 'prueba') <> 'real' then
      v_cuerpo := v_cuerpo || jsonb_build_object('solo_piso', (select '3105' || a.icnea from apartamentos a where a.id = 'Loto'));
    end if;
    v_extra := jsonb_build_object('recuerda', 'Después: avisa al cliente del nuevo total y cobra la diferencia; la limpieza se mueve sola en 3-5 min; avisa al equipo si es hoy o mañana.');
  elsif v_accion in ('obs_reserva', 'hora_llegada', 'hora_salida') then$b$);
  if length(d) = n then raise exception 'no encontré dónde poner noche_extra'; end if;
  n := length(d);
  d := replace(d, $a$'cerrar_noches {apartamento, desde, hasta, ensayo?}'$a$,
                  $b$'noche_extra {numero, hasta (nueva salida), precio (por noche), ensayo?}', 'cerrar_noches {apartamento, desde, hasta, ensayo?}'$b$);
  if length(d) = n then raise exception 'no encontré la lista de acciones'; end if;
  execute d;
end $$;
