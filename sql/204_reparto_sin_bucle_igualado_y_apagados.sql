-- 204 · 24/12/2026 · Notas 1740, 1800, 1805 de Claude recepción (PROMPT-CODE-LIMPIEZA-24.12 y R-24.12-REPARTO-SIEMPRE-IGUALADO).
-- 1) BUCLE: el reparto general (_aplicar_reparto) ponía una pareja que chocaba con una tarea fija y el autoarreglo la quitaba, en cada pasada.
--    Ahora el reparto no pone una pareja que choca con una tarea fija, y «hoy y mañana quietos» se cuenta con la hora de Madrid (antes UTC).
-- 2) AVISOS al equipo: uno solo por persona con el cambio FINAL, desde el reloj de cada 10 min, nunca entre las 0:00 y las 8:00.
-- 3) Lo puesto a mano no lo toca el autoarreglo por solape. Una obra y otra tarea, las dos puestas a mano = ayuda ordenada, no es solape.
-- 4) REPARTO IGUALADO: máximo 1 piso de diferencia entre parejas.
-- 5) Toda salida sin entrada ese día, apagada (también las de Alpes).
-- 6) Reserva nueva que entra hoy en un salida-entrada: el aviso ya no dice «activar».
-- 7) En salida-entrada, una hora pedida anterior a la salida no se pone como hora de entrada (sigue en la nota).
-- Deshacer: volver a crear las funciones con el texto de sql/143, 157, 183-187 y la vista de sql/186.

do $m$
declare
  procedure_ok boolean; d text; n text;
begin
  -- _aplicar_reparto
  d := pg_get_functiondef('privado._aplicar_reparto(date,date)'::regprocedure);
  n := replace(d, $a$r.personas_plan is distinct from r.personas_antes then$a$,
$b$r.personas_plan is distinct from r.personas_antes
       and not (r.personas_plan <@ coalesce(r.personas_antes, '{}') and r.personas_plan @> coalesce(r.personas_antes, '{}'))  -- 204: mismo equipo en otro orden
       and not (r.tipo in ('salida', 'salida-entrada', 'limpieza') and exists (  -- 204: no chocar con lo que ya está fijo ese día
             select 1 from tareas_limpieza b where b.fecha = r.fecha and b.id <> r.tarea_id and b.origen is distinct from 'prueba' and b.apartamento <> 'Casa Chio'
                and b.tipo in ('salida', 'salida-entrada', 'obra', 'limpieza') and (b.personas_manual or b.inicio is not null or b.tipo = 'obra')
                and b.personas && r.personas_plan and not (b.personas @> r.personas_plan and b.personas <@ r.personas_plan)
                and not (b.tipo = 'obra' and (b.personas <@ r.personas_plan or r.personas_plan <@ b.personas)))) then$b$);
  if n = d then raise exception '204: _aplicar_reparto'; end if;
  execute n;

  -- repartir_activaciones: día de Madrid
  d := pg_get_functiondef('privado.repartir_activaciones(date)'::regprocedure);
  n := replace(d, 'fecha < current_date + v_cong', 'fecha < _hoy() + v_cong');
  n := replace(n, 'greatest(p_desde, current_date + v_cong), current_date + v_dias - 1', 'greatest(p_desde, _hoy() + v_cong), _hoy() + v_dias - 1');
  if n = d or n ilike '%current_date + v_%' then raise exception '204: repartir_activaciones'; end if;
  execute n;

  -- reparto_autoarreglo
  d := pg_get_functiondef('privado.reparto_autoarreglo(boolean)'::regprocedure);
  n := replace(d, $a$           or not privado.equipo_vale(t.fecha, t.personas)
           or not privado.equipo_vale_piso(t.apartamento, t.personas)
           or t.id in (select s.tarea_b from privado.solapes_personas s where s.fecha = t.fecha))$a$,
$b$           or (not t.personas_manual  -- 204: lo puesto a mano se respeta (el vigilante sí lo avisa)
               and (not privado.equipo_vale(t.fecha, t.personas)
                    or not privado.equipo_vale_piso(t.apartamento, t.personas)
                    or t.id in (select s.tarea_b from privado.solapes_personas s where s.fecha = t.fecha))))$b$);
  if n = d then raise exception '204: autoarreglo a'; end if;
  d := n;
  n := replace(n, $a$jsonb_build_object('antes', r.personas, 'ahora', v_new));
      if r.fecha <= h + 1 then$a$,
$b$jsonb_build_object('antes', r.personas, 'ahora', v_new, 'tarea', r.id)
              || case when r.fecha <= h + 1 then '{"avisar":"pendiente"}'::jsonb else '{}'::jsonb end);  -- 204: avisa reparto_avisar_cambios
      if false then$b$);
  if n = d then raise exception '204: autoarreglo b'; end if;
  execute n;

  -- reparto_reglas_vigilar
  d := pg_get_functiondef('privado.reparto_reglas_vigilar()'::regprocedure);
  n := replace(d, 'perform privado.reparto_autoarreglo();', 'perform privado.reparto_autoarreglo(); perform privado.reparto_avisar_cambios();');
  if n = d then raise exception '204: vigilar'; end if;
  execute n;

  -- plan_reparto: máximo 1 piso de diferencia
  d := pg_get_functiondef('privado.plan_reparto(date,date)'::regprocedure);
  n := replace(d, 'v_pf jsonb;  -- 185/186b/187', 'v_pf jsonb; v_kmax int; v_kmin int; v_cmax int; v_cmin int;  -- 185/186b/187/204');
  if n = d then raise exception '204: plan a'; end if;
  d := n;
  n := replace(n, '    -- 184: Suite Avalanch solo con un grupo que vale',
$b$    -- 204 (Chio 24/12): todas las parejas con los mismos pisos, como mucho 1 de diferencia; se mueve el de la zona más cercana
    if v_np > 1 then
      for i in 1..20 loop
        select (array_agg(z.k order by z.c desc, z.k))[1], max(z.c), (array_agg(z.k order by z.c, z.k))[1], min(z.c)
          into v_kmax, v_cmax, v_kmin, v_cmin
        from (select q.k, (select count(*) from _plan p where p.fecha = d and p.tarea_id is not null and p.tipo in ('salida', 'salida-entrada')
                             and p.personas_plan @> array(select jsonb_array_elements_text(v_pairs -> (q.k - 1)))
                             and p.personas_plan <@ array(select jsonb_array_elements_text(v_pairs -> (q.k - 1))))::int c
              from generate_series(1, v_np) q(k)) z;
        exit when v_cmax - v_cmin <= 1;
        v_pair := array(select jsonb_array_elements_text(v_pairs -> (v_kmin - 1)));
        v_tid := null;
        select p.tarea_id into v_tid from _plan p
         where p.fecha = d and p.tarea_id is not null and not p.fija and p.tipo in ('salida', 'salida-entrada')
           and p.apartamento not in ('Atlas', 'Nature') and privado.equipo_vale_piso(p.apartamento, v_pair)
           and p.personas_plan @> array(select jsonb_array_elements_text(v_pairs -> (v_kmax - 1)))
           and p.personas_plan <@ array(select jsonb_array_elements_text(v_pairs -> (v_kmax - 1)))
         order by exists (select 1 from _plan p2 where p2.fecha = d and p2.tipo in ('salida', 'salida-entrada') and p2.zona = p.zona and p2.personas_plan @> v_pair and p2.personas_plan <@ v_pair) desc,
                  p.minutos, p.ord_k limit 1;
        exit when v_tid is null;
        update _plan p set personas_plan = v_pair, nota = concat_ws(' · ', p.nota, 'igualado') where p.tarea_id = v_tid;
      end loop;
    end if;
    -- 184: Suite Avalanch solo con un grupo que vale$b$);
  if n = d then raise exception '204: plan b'; end if;
  execute n;

  -- icnea_esperado: salida sin entrada = apagado siempre
  d := pg_get_functiondef('privado.icnea_esperado(date,date)'::regprocedure);
  n := replace(d, $a$(case when a.propio and a.edificio like 'Alpes%' then null else 'off' end)$a$, $b$'off'$b$);
  if n = d then raise exception '204: esperado'; end if;
  execute n;

  -- avisos_reloj: salida-entrada no se activa
  d := pg_get_functiondef('privado.avisos_reloj(timestamptz)'::regprocedure);
  n := replace(d, $a$upper(r.apartamento) || ': 🔔 Reserva NUEVA que entra HOY. Hay que preparar y activar el piso ya.'$a$,
    $b$upper(r.apartamento) || case when exists (select 1 from tareas_limpieza t9 where t9.apartamento = r.apartamento and t9.fecha = h and t9.tipo = 'salida-entrada') then ': 🔔 Reserva NUEVA que entra HOY. Es salida y entrada: solo limpieza, no hay que activarlo.' else ': 🔔 Reserva NUEVA que entra HOY. Hay que preparar y activar el piso ya.' end$b$);
  if n = d then raise exception '204: avisos a'; end if;
  d := n;
  n := replace(n, $a$upper(r.apartamento) || ': 🔔 Reserva nueva para MAÑANA (ha entrado después de las 20:00). Revisad la limpieza y la activación de mañana.'$a$,
    $b$upper(r.apartamento) || ': 🔔 Reserva nueva para MAÑANA (ha entrado después de las 20:00). ' || case when exists (select 1 from tareas_limpieza t9 where t9.apartamento = r.apartamento and t9.fecha = h + 1 and t9.tipo = 'salida-entrada') then 'Es salida y entrada: solo limpieza, no hay que activarlo.' else 'Revisad la limpieza y la activación de mañana.' end$b$);
  if n = d then raise exception '204: avisos b'; end if;
  execute n;

  -- icnea_obs_a_limpieza: hora de entrada imposible
  d := pg_get_functiondef('privado.icnea_obs_a_limpieza(boolean,integer)'::regprocedure);
  n := replace(d, $a$        if r.obs_limpieza is not null then v_pets := v_pets || ('📋 ' || left(regexp_replace(r.obs_limpieza, '^[|\s]+', ''), 300)); end if;
        if r.obs_llegada$a$,
$b$        if t.tipo = 'salida-entrada' and v_hora <= lpad(coalesce(t.hora_salida, '11:00'), 5, '0') then v_hora := null; end if;  -- 204: antes de la salida es imposible
        if r.obs_limpieza is not null then v_pets := v_pets || ('📋 ' || left(regexp_replace(r.obs_limpieza, '^[|\s]+', ''), 300)); end if;
        if r.obs_llegada$b$);
  if n = d then raise exception '204: obs'; end if;
  execute n;
end $m$;

-- Ayuda ordenada (obra + otra tarea, las dos puestas a mano) no cuenta como solape
create or replace view privado.solapes_personas as
 select distinct a.fecha, a.id as tarea_a, a.apartamento as piso_a, a.personas as equipo_a, b.id as tarea_b, b.apartamento as piso_b, b.personas as equipo_b
   from tareas_limpieza a
   join tareas_limpieza b on a.fecha = b.fecha and a.id < b.id and a.personas && b.personas and not (a.personas @> b.personas and a.personas <@ b.personas)
        and not ((a.tipo = 'obra' or b.tipo = 'obra') and (a.personas <@ b.personas or b.personas <@ a.personas or (a.personas_manual and b.personas_manual)))
  where a.tipo = any (array['salida','salida-entrada','obra','limpieza']) and b.tipo = any (array['salida','salida-entrada','obra','limpieza'])
    and a.origen is distinct from 'prueba' and b.origen is distinct from 'prueba' and a.apartamento <> 'Casa Chio' and b.apartamento <> 'Casa Chio';

-- Un solo aviso por persona, con el resultado final, y nunca de 0:00 a 8:00
create or replace function privado.reparto_avisar_cambios(p_ahora timestamptz default now())
 returns integer language plpgsql security definer set search_path to 'public', 'privado'
as $f$
declare h date := (p_ahora at time zone 'Europe/Madrid')::date; r record; t record; p text; n int := 0;
begin
  if (p_ahora at time zone 'Europe/Madrid')::time < time '08:00' then return 0; end if;
  for r in select (c.detalle->>'tarea')::bigint as tid, array_agg(c.id) as ids,
                  (array_agg(array(select jsonb_array_elements_text(case when jsonb_typeof(c.detalle->'antes') = 'array' then c.detalle->'antes' else '[]'::jsonb end))::text order by c.id))[1]::text[] as antes
             from privado.icnea_cambios c
            where c.accion = 'reparto_autoarreglo' and c.detalle->>'avisar' = 'pendiente' group by 1 loop
    select x.fecha, x.apartamento, x.personas, x.inicio into t from tareas_limpieza x where x.id = r.tid;
    if found and t.fecha between h and h + 1 and t.inicio is null then
      for p in select distinct u from unnest(r.antes || coalesce(t.personas, '{}')) u
                where u <> all(r.antes) or u <> all(coalesce(t.personas, '{}')) loop
        insert into mensajes(de, para, apartamento, texto)
        values ('recepcion', p, t.apartamento, '🔄 Cambio en el reparto de ' || case when t.fecha = h then 'hoy' else 'mañana' end || ': ' || upper(t.apartamento)
                || case when p = any(t.personas) then ' pasa a ti (' || privado._nombres(t.personas) || ').' else ' ya no es tuyo; lo hacen ' || privado._nombres(t.personas) || '.' end);
        n := n + 1;
      end loop;
    end if;
    update privado.icnea_cambios set detalle = detalle || '{"avisar":"hecho"}'::jsonb where id = any(r.ids);
  end loop;
  return n;
end $f$;
revoke all on function privado.reparto_avisar_cambios(timestamptz) from public, anon, authenticated;

-- Salidas ya creadas sin entrada: apagadas
update tareas_limpieza set energia = 'off'
 where fecha >= _hoy() and tipo = 'salida' and energia is null and fin is null and apartamento <> 'KOMODIN' and origen = 'icnea';
