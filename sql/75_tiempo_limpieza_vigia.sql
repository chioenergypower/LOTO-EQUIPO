-- 75 · Vigía del TIEMPO DE LIMPIEZA (08/12/2026, revisión automática de Code, 20:00)
-- Reglas de Chio: R-08.12-CONTROL-TIEMPO-LIMPIEZA y R-08.12-GUARDIAN-DE-LOS-TRABAJADORES.
-- Qué hace: cada 2 minutos, de 09:00 a 20:00, mira las limpiezas de HOY y deja una nota
-- importante SOLO a Claude recepción (rec_notas, de 'sistema' para 'Claude') cuando:
--   A) un piso lleva empezado más de (apartamentos.minutos + 10 min) y no está terminado
--      (una persona sola: 80 min como mínimo; las paradas marcadas en la app no cuentan);
--   B) un equipo terminó un piso hace más de 15 min, le quedan pisos y no ha empezado ninguno
--      (no cuenta si alguien está en parada o ya cerró su jornada).
-- Al equipo NO le escribe el reloj: le escribe Claude recepción. Una sola nota por caso y día.
-- No cambia tablas: solo una función, un reloj y dos claves en «ajustes».
--
-- APAGAR:   insert into ajustes(clave, valor) values ('tiempo_limpieza_activo', to_jsonb(false))
--           on conflict (clave) do update set valor = excluded.valor;
-- DESHACER: select cron.unschedule('tiempo-limpieza-vigia');
--           drop function privado.tiempo_limpieza_vigilar(timestamptz);
--           delete from ajustes where clave in ('tiempo_limpieza_activo', 'tiempo_limpieza_avisos');

create or replace function privado.tiempo_limpieza_vigilar(p_ahora timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'privado', 'pg_temp'
as $function$
declare
  ahora timestamptz := coalesce(p_ahora, now());
  h date := (coalesce(p_ahora, now()) at time zone 'Europe/Madrid')::date;
  hm time := (coalesce(p_ahora, now()) at time zone 'Europe/Madrid')::time;
  v_solo int := coalesce(nullif(privado._aj('refuerzo_min_solo', ''), '')::int, 80);
  v_est jsonb; v_claves jsonb; r record; k text; lim int; llevan int; n_a int := 0; n_b int := 0;
begin
  if privado._aj('tiempo_limpieza_activo', 'true') <> 'true' then return jsonb_build_object('activo', false); end if;
  if hm < time '09:00' or hm > time '20:00' then return jsonb_build_object('fuera_de_hora', true); end if;

  select valor into v_est from ajustes where clave = 'tiempo_limpieza_avisos';
  v_claves := case when v_est->>'fecha' = h::text then coalesce(v_est->'claves', '[]'::jsonb) else '[]'::jsonb end;

  -- A) piso empezado que pasa de su duración + 10 min
  for r in
    select t.id, t.apartamento, t.personas, t.inicio, coalesce(a.minutos, 60) as minutos,
           coalesce((select min(privado._pausa_min(p.x, h, ahora) - privado._pausa_min(p.x, h, t.inicio))
                       from unnest(t.personas) p(x)), 0) as pausa,
           (select bool_and(exists (select 1 from privado.jornada_pausas jp
                                     where jp.persona = p.x and jp.fecha = h and jp.fin is null))
              from unnest(t.personas) p(x)) as todos_parados
      from tareas_limpieza t left join apartamentos a on a.id = t.apartamento
     where t.fecha = h and t.tipo in ('salida', 'salida-entrada') and t.inicio is not null and t.fin is null
       and t.origen is distinct from 'prueba' and coalesce(cardinality(t.personas), 0) > 0
  loop
    continue when coalesce(r.todos_parados, false);
    lim := case when cardinality(r.personas) = 1 then greatest(r.minutos, v_solo) else r.minutos end;
    llevan := floor(extract(epoch from (ahora - r.inicio)) / 60 - r.pausa);
    k := 'dura:' || r.id;
    if llevan > lim + 10 and not v_claves ? k then
      insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'Claude', r.apartamento,
        '⏱️ TIEMPO DE LIMPIEZA · ' || upper(r.apartamento) || ' · ' || coalesce(privado._nombres(r.personas), '?')
        || ' · empezado a las ' || to_char(r.inicio at time zone 'Europe/Madrid', 'HH24:MI') || ', llevan ' || llevan
        || ' min y lo normal son ' || lim || ' min'
        || case when r.pausa >= 1 then ' (descontada la parada de ' || round(r.pausa) || ' min)' else '' end
        || '. Regla de Chio: pregúntales YA qué pasa, por qué tardan y si necesitan algo; pide fotos si el piso está más sucio. Apunta la respuesta en la nota de la tarea ' || r.id || ' y en el informe.',
        true, 'aviso');
      v_claves := v_claves || to_jsonb(k); n_a := n_a + 1;
    end if;
  end loop;

  -- B) más de 15 min entre terminar un piso y empezar el siguiente
  for r in
    with pend as (
      select t.personas, string_agg(upper(t.apartamento), ', ' order by t.id) as pisos
        from tareas_limpieza t
       where t.fecha = h and t.tipo in ('salida', 'salida-entrada') and t.inicio is null and t.fin is null
         and t.origen is distinct from 'prueba' and coalesce(cardinality(t.personas), 0) > 0
       group by t.personas)
    select q.personas, q.pisos, u.ult, u.piso_ult
      from pend q
      cross join lateral (
        select t2.fin as ult, t2.apartamento as piso_ult from tareas_limpieza t2
         where t2.fecha = h and t2.fin is not null and t2.personas && q.personas and t2.origen is distinct from 'prueba'
         order by t2.fin desc limit 1) u
     where not exists (select 1 from tareas_limpieza t3 where t3.fecha = h and t3.inicio is not null and t3.fin is null
                          and t3.personas && q.personas and t3.origen is distinct from 'prueba')
       and not exists (select 1 from privado.jornada_pausas jp where jp.fecha = h and jp.persona = any(q.personas)
                          and (jp.fin is null or jp.fin > u.ult))
       and not exists (select 1 from jornadas j where j.fecha = h and j.persona = any(q.personas) and j.fin is not null)
       and u.ult < ahora - interval '15 minutes'
  loop
    k := 'hueco:' || array_to_string(r.personas, '+') || ':' || to_char(r.ult at time zone 'Europe/Madrid', 'HH24MI');
    if not v_claves ? k then
      insert into rec_notas(de, para, texto, importante, tipo) values ('sistema', 'Claude',
        '⏱️ ENTRE PISO Y PISO · ' || coalesce(privado._nombres(r.personas), '?') || ' · terminaron ' || upper(r.piso_ult)
        || ' a las ' || to_char(r.ult at time zone 'Europe/Madrid', 'HH24:MI') || ' y ' || floor(extract(epoch from (ahora - r.ult)) / 60)
        || ' min después no han empezado el siguiente (les queda: ' || r.pisos
        || '). Regla de Chio: hasta 15 min es normal; pasado eso, pregúntales qué pasa.',
        true, 'aviso');
      v_claves := v_claves || to_jsonb(k); n_b := n_b + 1;
    end if;
  end loop;

  if n_a + n_b > 0 or v_est is null or v_est->>'fecha' is distinct from h::text then
    insert into ajustes(clave, valor) values ('tiempo_limpieza_avisos', jsonb_build_object('fecha', h, 'claves', v_claves))
    on conflict (clave) do update set valor = excluded.valor;
  end if;
  return jsonb_build_object('activo', true, 'duracion', n_a, 'entre_pisos', n_b);
end $function$;

revoke all on function privado.tiempo_limpieza_vigilar(timestamptz) from public, anon, authenticated;

select cron.schedule('tiempo-limpieza-vigia', '*/2 * * * *', 'select privado.tiempo_limpieza_vigilar()');
