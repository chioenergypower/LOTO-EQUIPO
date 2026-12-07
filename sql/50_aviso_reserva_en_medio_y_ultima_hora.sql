-- 50 · Reserva que entra en medio y reservas de última hora: AVISO a Claude recepción y a Recepción (Chio 07/12/2026)
-- Chio: «Reserva que entra en medio. El caso de Hamsa. Tiene que cambiar sola la limpieza.»
-- La sincronización (privado.icnea_a_limpieza, cada 5 min) YA cambia sola el tipo (paso 4: salida → salida-entrada,
-- activar → salida-entrada) y crea las tareas nuevas (paso 3). Lo comprobado: Hamsa 09/12 pasó sola de «activar» a
-- «salida-entrada» el 07/12 a las 17:05. Lo que faltaba es que nadie se enteraba.
-- Esto añade, SOLO para hoy y mañana:
--   · paso 4 (tipo cambiado): nota para Claude (rec_notas) + mensaje a recepción.
--   · paso 3 (tarea nueva de última hora, no recuperada): nota para Claude + mensaje a recepción.
-- Sin datos de clientes (solo piso, fecha, tipo y personas del equipo). No cambia nada más de la función.
-- Deshacer: volver a aplicar la definición anterior (guardada en privado.reglas_proyecto, clave COPIA-ICNEA-A-LIMPIEZA-ANTES-50).

do $$
declare d text; n int;
begin
  d := pg_get_functiondef('privado.icnea_a_limpieza(boolean,integer,boolean)'::regprocedure);
  insert into privado.reglas_proyecto(clave, titulo, contenido, actualizado) values ('COPIA-ICNEA-A-LIMPIEZA-ANTES-50', 'Copia de icnea_a_limpieza antes del SQL 50', d, now())
    on conflict (clave) do update set contenido = excluded.contenido, actualizado = now();

  -- paso 4: tipo cambiado
  n := length(d);
  d := replace(d,
$a$insert into privado.icnea_cambios(accion, fecha, apartamento, detalle) values ('tarea_tipo', x.fecha, x.apartamento, jsonb_build_object('antes', x.tipo_hay, 'ahora', x.tipo));$a$,
$b$insert into privado.icnea_cambios(accion, fecha, apartamento, detalle) values ('tarea_tipo', x.fecha, x.apartamento, jsonb_build_object('antes', x.tipo_hay, 'ahora', x.tipo));
        if x.fecha <= h + 1 then  -- 50: aviso de reserva que entra en medio (hoy o mañana)
          insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'Claude', x.apartamento,
            '🔄 RESERVA EN MEDIO · ' || x.apartamento || ' ' || to_char(x.fecha, 'DD/MM') || ': la limpieza ha pasado SOLA de «' || x.tipo_hay || '» a «' || x.tipo
            || '» (ICNEA). Equipo puesto: ' || coalesce((select array_to_string(t3.personas, ' y ') from tareas_limpieza t3 where t3.id = x.id), '—')
            || '. Tú: revisa equipo y hora de entrada, pregunta la hora de llegada si falta y avisa al grupo (R-07.12-ULTIMA-HORA-LIMPIEZA-LA-ORGANIZA-CLAUDE). No se activa: queda activo tras limpiar.', true, 'aviso');
          insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', x.apartamento,
            '🔄 ' || x.apartamento || ' ' || to_char(x.fecha, 'DD/MM') || ': ha entrado una reserva en medio. La limpieza ya está cambiada a «' || x.tipo || '». Claude lo organiza.', false);
        end if;$b$);
  if length(d) = n then raise exception 'no encontré el paso 4 (tarea_tipo)'; end if;

  -- paso 3: tarea nueva de última hora
  n := length(d);
  d := replace(d,
$a$insert into privado.icnea_cambios(accion, fecha, apartamento, detalle) values ('tarea_nueva', x.fecha, x.apartamento, jsonb_build_object('tipo', x.tipo));$a$,
$b$insert into privado.icnea_cambios(accion, fecha, apartamento, detalle) values ('tarea_nueva', x.fecha, x.apartamento, jsonb_build_object('tipo', x.tipo));
      if x.fecha <= h + 1 and v_old is null and x.tipo in ('activar', 'salida-entrada') then  -- 50: última hora
        insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'Claude', x.apartamento,
          '🆕 ÚLTIMA HORA · ' || x.apartamento || ' ' || to_char(x.fecha, 'DD/MM') || ': reserva nueva → tarea «' || x.tipo || '» creada sola'
          || case when cardinality(v_pers) > 0 then ' (equipo: ' || array_to_string(v_pers, ' y ') || ')' else ' (activar: se reparte sola)' end
          || '. Tú: documentación de llegada al cliente si no la recibió (R-07.12-RESERVA-DIA-ANTES-INFO-COMPLETA), hora de llegada y avisar al equipo.', true, 'aviso');
        insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', x.apartamento,
          '🆕 ' || x.apartamento || ' ' || to_char(x.fecha, 'DD/MM') || ': reserva de última hora. Tarea «' || x.tipo || '» creada. Claude lo organiza.', false);
      end if;$b$);
  if length(d) = n then raise exception 'no encontré el paso 3 (tarea_nueva)'; end if;

  execute d;
end $$;
