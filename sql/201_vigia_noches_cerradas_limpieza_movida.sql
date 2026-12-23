-- 201 · Chio 23/12: Alejandro ha ABIERTO en ICNEA la noche del 30/12 en los 14 pisos que teníamos cerrados
-- (su limpieza pasada al 31). El planner se queda como estaba (30 y 31). Si entra una reserva de última hora,
-- la limpieza se tiene que mover sola y avisar. Esto vale para cualquier noche cerrada con la limpieza movida (auto158).
--
-- Antes: (a) noche vendida con entrada ese día → la sync creaba la limpieza del 30 pero NO quitaba la del 31
--            (el equipo iría a limpiar con clientes dentro);
--        (b) llegada al día siguiente → la sync convertía la limpieza del 31 en «activar» (piso sin limpiar).

-- 1) La sync ya no convierte en «activar» una limpieza movida por noche cerrada (la vigía la pasa a salida-entrada)
do $$
declare d text; d2 text;
begin
  d := pg_get_functiondef('privado.icnea_a_limpieza(boolean,integer,boolean)'::regprocedure);
  d2 := replace(d,
    'where t2.tipo <> e.tipo and t2.origen is distinct from ''prueba'' and t2.tipo in (''activar'', ''salida'', ''salida-entrada'')',
    'where t2.tipo <> e.tipo and t2.origen is distinct from ''prueba'' and t2.tipo in (''activar'', ''salida'', ''salida-entrada'')
      -- sql/201: limpieza movida por noche cerrada + llegada ese día → no pasa a «activar» (la vigía la deja en salida-entrada)
      and not (e.tipo = ''activar'' and t2.tipo in (''salida'', ''salida-entrada'')
               and exists (select 1 from bloqueos b where b.apartamento = e.apartamento and b.tipo = ''cierre'' and e.fecha - 1 between b.desde and b.hasta))');
  if d2 = d then raise exception 'no cambió icnea_a_limpieza'; end if;
  execute d2;
end $$;

-- 2) Vigía: noches cerradas (limpieza movida al día siguiente) que se venden o con llegada al día siguiente
create or replace function privado.cierres_movidos_vigilar(p_aplicar boolean default true) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $$
declare h date := _hoy(); b record; r record; t record; t0 record; out jsonb := '[]'::jsonb; txt text;
begin
  for b in select * from bloqueos where tipo = 'cierre' and desde = hasta and desde >= h and motivo like 'auto158%' order by desde, apartamento loop
    -- a) noche vendida (reserva confirmada que duerme esa noche)
    select * into r from privado.icnea_reservas x where x.apartamento = b.apartamento and x.desaparecida is null
       and x.estado in ('confirmed','pre_paid','reminded','arrived') and x.entrada <= b.desde and x.salida > b.desde order by x.entrada limit 1;
    if found then
      select * into t from tareas_limpieza where fecha = b.desde + 1 and apartamento = b.apartamento and tipo in ('salida','salida-entrada')
         and inicio is null and fin is null limit 1;
      select * into t0 from tareas_limpieza where fecha = b.desde and apartamento = b.apartamento limit 1;
      if r.entrada = b.desde and t.id is not null then
        out := out || jsonb_build_object('piso', b.apartamento, 'accion', 'noche_vendida', 'limpieza', to_char(b.desde, 'DD/MM'));
        if p_aplicar then
          if t0.id is not null then
            insert into privado.icnea_cambios(accion, fecha, apartamento, detalle) values ('tarea_quitada', t.fecha, t.apartamento, to_jsonb(t));
            delete from tareas_limpieza where id = t.id;
          else
            update tareas_limpieza set fecha = b.desde, tipo = 'salida-entrada', personas = privado.pareja_con_menos(b.desde, b.apartamento), sincronizado = now() where id = t.id;
          end if;
        end if;
      end if;
      if p_aplicar and not exists (select 1 from privado.icnea_cambios c where c.accion = 'cierre_vendido' and c.fecha = b.desde and c.apartamento = b.apartamento) then
        txt := '🛏️ ' || upper(b.apartamento) || ': se ha VENDIDO la noche del ' || to_char(b.desde, 'DD/MM') || ' (la teníamos cerrada, entra ' || to_char(r.entrada, 'DD/MM') || ', sale ' || to_char(r.salida, 'DD/MM') || ', ' || coalesce(r.canal, '') || '). '
          || case when r.entrada = b.desde then 'La limpieza pasa SOLA del ' || to_char(b.desde + 1, 'DD/MM') || ' al ' || to_char(b.desde, 'DD/MM') || ' (salida-entrada).'
                  else 'Es una ampliación: revisad la limpieza de ese piso.' end;
        insert into privado.icnea_cambios(accion, fecha, apartamento, detalle) values ('cierre_vendido', b.desde, b.apartamento, jsonb_build_object('entrada', r.entrada, 'salida', r.salida));
        update bloqueos set motivo = '✅ VENDIDA ' || to_char(now() at time zone 'Europe/Madrid', 'DD/MM HH24:MI') || ' · ' || motivo where id = b.id;
        perform privado.avisar('chio', txt, true);
        insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'Claude', b.apartamento,
          txt || ' Tú: revisa equipo y hora, avisa al grupo y manda la información de llegada al cliente.', true, 'aviso');
        insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', b.apartamento, txt, true);
      end if;
      continue;
    end if;
    -- b) reserva SOLICITADA (sin confirmar) en esa noche → solo aviso
    select * into r from privado.icnea_reservas x where x.apartamento = b.apartamento and x.desaparecida is null
       and x.estado = 'requested' and x.entrada <= b.desde and x.salida > b.desde limit 1;
    if found and p_aplicar and not exists (select 1 from privado.icnea_cambios c where c.accion = 'cierre_solicitada' and c.fecha = b.desde and c.apartamento = b.apartamento) then
      txt := '⚠️ ' || upper(b.apartamento) || ': hay una reserva SOLICITADA (sin confirmar) en la noche cerrada del ' || to_char(b.desde, 'DD/MM') || '. Si se confirma, la limpieza pasa sola al ' || to_char(b.desde, 'DD/MM') || '.';
      insert into privado.icnea_cambios(accion, fecha, apartamento, detalle) values ('cierre_solicitada', b.desde, b.apartamento, jsonb_build_object('entrada', r.entrada, 'salida', r.salida));
      perform privado.avisar('chio', txt, false);
      insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'Claude', b.apartamento, txt, true, 'aviso');
      out := out || jsonb_build_object('piso', b.apartamento, 'accion', 'solicitada');
    end if;
    -- c) llegada el día siguiente (noche libre, entra alguien el día de la limpieza movida) → limpiar y dejar listo
    select * into r from privado.icnea_reservas x where x.apartamento = b.apartamento and x.desaparecida is null
       and x.estado in ('confirmed','pre_paid','reminded') and x.entrada = b.desde + 1 limit 1;
    if found then
      select * into t from tareas_limpieza where fecha = b.desde + 1 and apartamento = b.apartamento and tipo in ('salida', 'salida-entrada') and inicio is null and fin is null limit 1;
      if t.id is not null and not exists (select 1 from privado.icnea_cambios c where c.accion = 'cierre_llegada' and c.fecha = b.desde + 1 and c.apartamento = b.apartamento) then
        out := out || jsonb_build_object('piso', b.apartamento, 'accion', 'llegada_dia_siguiente');
        if p_aplicar then
          if t.tipo = 'salida' then update tareas_limpieza set tipo = 'salida-entrada', sincronizado = now() where id = t.id; end if;
          if not exists (select 1 from privado.icnea_cambios c where c.accion = 'cierre_llegada' and c.fecha = b.desde + 1 and c.apartamento = b.apartamento) then
            txt := '🛬 ' || upper(b.apartamento) || ': entra un cliente el ' || to_char(b.desde + 1, 'DD/MM') || '. La limpieza de ese día queda como salida-entrada (limpiar y dejar listo para la llegada).';
            insert into privado.icnea_cambios(accion, fecha, apartamento, detalle) values ('cierre_llegada', b.desde + 1, b.apartamento, jsonb_build_object('salida', r.salida));
            perform privado.avisar('chio', txt, false);
            insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'Claude', b.apartamento,
              txt || ' Tú: hora de llegada, equipo y documentación de llegada al cliente.', true, 'aviso');
          end if;
        end if;
      end if;
    end if;
  end loop;
  return jsonb_build_object('ok', true, 'cambios', out);
end $$;
revoke all on function privado.cierres_movidos_vigilar(boolean) from public, anon, authenticated;

-- 3) Cada 5 minutos, justo después de la sincronización de limpieza
select cron.schedule('cierres-movidos-vigia', '2-59/5 * * * *', 'select privado.cierres_movidos_vigilar(true)');

-- Aplicado 23/12 ~11:40 (execute_sql; la confirmación de apply_migration caducaba). Ensayo con reservas de mentira (deshecho): Aire vendida 30 → limpieza al 30 y fuera la del 31;
-- Alma con llegada 31 → salida-entrada y aviso; Copo solicitada → aviso; segunda pasada sin repetir. Reloj id 47.
