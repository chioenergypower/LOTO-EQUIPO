-- 128 · Reparto de limpieza con el EQUIPO DE 4 (Chio 11/12/2026, regla R-11.12-EQUIPO-4)
-- Orden: Yudi, Julieta, Charlie, José Luis. Denzel, Grishell y Seba parados (salvo 13/12 y 20/12, que se dejan como estaban).
--   · 3 pisos o menos  → una pareja: los dos de Yudi/Julieta/Charlie que menos llevan ese mes (iguala sueldos).
--   · 4 a 6 pisos      → trío Yudi + Julieta + Charlie.
--   · 7 pisos o más    → Yudi + José Luis y Julieta + Charlie. Si José Luis no puede ese día → un solo grupo y «REVISAR: pedir refuerzo».
-- Todo se gobierna desde ajustes.reparto_equipo (sin tocar programa):
--   orden               = quiénes y en qué orden (los 3 primeros = grupo base; el 4.º = segunda pareja en días grandes)
--   dias_como_estaban   = días que el planificador NO toca
--   jl_sin_limpieza_dow = días de la semana (1 = lunes … 7 = domingo) en que el 4.º no limpia (martes y miércoles cuando Chio lo confirme: [2,3])
-- Ya no hay «día libre» automático de Yudi y Julieta ni «domingo todos» (eran del equipo de 7).
--
-- DESHACER: ejecutar el texto guardado en privado.reglas_proyecto, clave 'CODE-COPIA-128-FUNCIONES-REPARTO-ANTES' (las funciones de antes),
--           delete from ajustes where clave = 'reparto_equipo';
--           update ajustes set valor = '{"charlie": "2026-12-20"}' where clave = 'reparto_desde';

insert into ajustes(clave, valor) values ('reparto_equipo',
  '{"orden": ["yudi", "julieta", "charlie", "jose_luis"], "dias_como_estaban": ["2026-12-13", "2026-12-20"], "jl_sin_limpieza_dow": []}')
on conflict (clave) do nothing;

-- Charlie cuenta desde el 12/12 (antes: desde el 20/12)
update ajustes set valor = jsonb_set(valor, '{charlie}', '"2026-12-12"') where clave = 'reparto_desde';

create or replace function privado._reparto_orden() returns text[]
language sql stable security definer set search_path to 'public', 'privado' as $function$
  select coalesce(nullif(array(select jsonb_array_elements_text(coalesce((select valor -> 'orden' from ajustes where clave = 'reparto_equipo'), '[]'))), '{}'),
                  array['yudi', 'julieta', 'charlie', 'jose_luis'])
$function$;
revoke all on function privado._reparto_orden() from public, anon, authenticated;

create or replace function privado.siguiente_refuerzo(p_fecha date default current_date)
returns text language sql stable security definer set search_path to 'public', 'privado' as $function$
  select o.p
  from unnest(privado._reparto_orden()) with ordinality o(p, n)
  join equipo e on e.id = o.p and e.activo
  where not exists (select 1 from tareas_limpieza t where t.fecha = p_fecha and o.p = any(t.personas) and t.origen is distinct from 'prueba')
    and o.p <> all(privado.ausentes_dia(p_fecha))
    and coalesce(((select valor from ajustes where clave = 'reparto_desde') ->> o.p)::date, p_fecha) <= p_fecha
  order by case when o.n <= 2 then 1 else o.n - 1 end,
           privado._minutos_hechos(o.p, date_trunc('month', p_fecha)::date, (date_trunc('month', p_fecha) + interval '1 month')::date)
  limit 1
$function$;

create or replace function privado.pareja_con_menos(p_fecha date, p_apartamento text)
returns text[] language sql stable security definer set search_path to 'public', 'privado' as $function$
  with n as (
    select edificio, portal from apartamentos where id = p_apartamento
  ), g as (
    select (select array_agg(x order by x) from unnest(t.personas) x) as clave,
           (min(t.personas::text))::text[] as pareja,
           sum(coalesce(a.minutos, 60)) as minutos,
           coalesce(bool_or(a.edificio = (select edificio from n) and a.portal is not distinct from (select portal from n)), false) as mismo_portal,
           coalesce(bool_or(a.edificio = (select edificio from n)), false) as mismo_edificio
    from tareas_limpieza t
    left join apartamentos a on a.id = t.apartamento
    where t.fecha = p_fecha and t.tipo in ('salida', 'salida-entrada')
      and t.origen is distinct from 'prueba'
      and t.apartamento <> p_apartamento
      and cardinality(t.personas) > 0
    group by 1
  )
  select coalesce(
    (select pareja from g where not pareja && privado.ausentes_dia(p_fecha)
      order by minutos, mismo_portal desc, mismo_edificio desc, pareja::text limit 1),
    nullif(array(select p from unnest(privado._reparto_orden()) with ordinality q(p, o)
                 join equipo e on e.id = p and e.activo
                 where p <> all(privado.ausentes_dia(p_fecha)) order by o limit 2), '{}'::text[]),
    array['yudi', 'julieta'])
$function$;

create or replace function privado.plan_reparto(p_desde date default current_date, p_hasta date default (current_date + 13))
returns table(fecha date, tarea_id bigint, apartamento text, tipo text, personas_antes text[], personas_plan text[], fija boolean, nota text, minutos integer)
language plpgsql security definer set search_path to 'public', 'privado' as $function$
#variable_conflict use_column
declare
  v_cfg jsonb := coalesce((select valor from ajustes where clave = 'reparto_equipo'), '{}');
  ord text[] := privado._reparto_orden();
  v_quietos date[] := array(select (jsonb_array_elements_text(coalesce(v_cfg -> 'dias_como_estaban', '[]')))::date);
  v_jl_no int[] := array(select (jsonb_array_elements_text(coalesce(v_cfg -> 'jl_sin_limpieza_dow', '[]')))::int);
  v_hombres text[] := coalesce((select array(select jsonb_array_elements_text(valor)) from ajustes where clave = 'reparto_hombres'), '{}');
  v_desde jsonb := coalesce((select valor from ajustes where clave = 'reparto_desde'), '{}');
  v_act text[] := privado._activadores();
  v_mins jsonb; v_mes date; d date; pp text;
  v_av text[]; v_core text[]; v_g text[]; v_jl boolean; v_rev text;
  v_na int; v_nl int; v_tm numeric;
  v_pairs jsonb; v_np int; v_rot int; v_load numeric[]; v_tgt numeric; v_tg numeric[];
  i int; k int; kc int; x record; u record; v_pair text[];
begin
  drop table if exists _plan;
  create temp table _plan (fecha date, tarea_id bigint, apartamento text, tipo text, personas_antes text[], personas_plan text[],
                           fija boolean, nota text, minutos integer, zona text, ord_k text) on commit drop;

  for d in select g::date from generate_series(p_desde, p_hasta, interval '1 day') g loop
    if v_mes is distinct from date_trunc('month', d)::date then
      v_mes := date_trunc('month', d)::date;
      select jsonb_object_agg(p, privado._minutos_hechos(p, v_mes, greatest(v_mes, least(d, p_desde)))) into v_mins
      from unnest(ord) p where not v_desde ? p or (v_desde->>p)::date < v_mes;
      v_mins := coalesce(v_mins, '{}');
    end if;
    -- Quien empieza a mitad de mes entra en la cuenta el día que empieza, con lo que lleva quien va justo delante en el orden
    for pp in select p from unnest(ord) p where v_desde ? p and (v_desde->>p)::date <= d and not v_mins ? p loop
      v_mins := v_mins || jsonb_build_object(pp,
        privado._minutos_hechos(pp, v_mes, greatest(v_mes, least(d, p_desde)))
        + case when (v_desde->>pp)::date > p_desde then coalesce((v_mins->>ord[array_position(ord, pp) - 1])::numeric, 0)
               else coalesce(privado._minutos_hechos(ord[array_position(ord, pp) - 1], v_mes, (v_desde->>pp)::date), 0) end);
    end loop;

    insert into _plan
    select t.fecha, t.id, t.apartamento, t.tipo, t.personas, null,
           (t.personas_manual or t.inicio is not null or t.fin is not null or t.activado is not null
            or t.origen is distinct from 'icnea' or t.tipo not in ('activar', 'salida', 'salida-entrada')),
           null, privado._min_tarea(t.tipo, t.apartamento, a.minutos), privado._zona(t.apartamento),
           privado._planta_k(a.planta) || coalesce(a.puerta, '') || t.apartamento
    from tareas_limpieza t left join apartamentos a on a.id = t.apartamento
    where t.fecha = d and t.origen is distinct from 'prueba';
    update _plan p set personas_plan = personas_antes, nota = 'fija (a mano, empezada o no es de ICNEA)' where p.fecha = d and p.fija and p.tarea_id is not null;
    -- Días que Chio dijo que se dejan como estaban: no se toca nada
    if d = any(v_quietos) then
      update _plan p set fija = true, personas_plan = personas_antes, nota = 'día que se deja como estaba (Chio)'
       where p.fecha = d and p.tarea_id is not null and not p.fija;
    end if;

    -- lo fijo cuenta para el dinero
    for x in select unnest(personas_antes) per, minutos from _plan p where p.fecha = d and p.fija and p.tarea_id is not null and p.tipo in ('salida', 'salida-entrada') loop
      if v_mins ? x.per then v_mins := jsonb_set(v_mins, array[x.per], to_jsonb((v_mins->>x.per)::numeric + x.minutos)); end if;
    end loop;

    v_av := array(select p from unnest(ord) p join equipo e on e.id = p and e.activo
                  where not p = any(privado.ausentes_dia(d)) and (not v_desde ? p or (v_desde->>p)::date <= d));

    -- Activaciones: SOLO Recepción (ajuste activadores). Uno: todas; varios: bloques por zona. No cuentan para el dinero de limpieza.
    select count(*) into v_na from _plan p where p.fecha = d and p.tarea_id is not null and p.tipo = 'activar' and not p.fija;
    for x in select p.tarea_id, row_number() over (order by p.zona, p.ord_k) rn from _plan p
             where p.fecha = d and p.tarea_id is not null and p.tipo = 'activar' and not p.fija loop
      if cardinality(v_act) = 0 then
        update _plan p set personas_plan = '{}'::text[], nota = 'REVISAR: no hay nadie de Recepción para activar (ajuste activadores)' where p.tarea_id = x.tarea_id;
        continue;
      end if;
      pp := v_act[least(cardinality(v_act), ceil(x.rn * cardinality(v_act)::numeric / v_na)::int)];
      update _plan p set personas_plan = array[pp], nota = 'activar (Recepción)' where p.tarea_id = x.tarea_id;
    end loop;

    -- Limpiezas: los grupos del día según cuántos pisos hay (cuentan también los fijos)
    select count(*) into v_nl from _plan p where p.fecha = d and p.tarea_id is not null and p.tipo in ('salida', 'salida-entrada');
    select coalesce(sum(p.minutos), 0) into v_tm from _plan p where p.fecha = d and p.tarea_id is not null and p.tipo in ('salida', 'salida-entrada') and not p.fija;
    continue when v_tm = 0;

    v_core := array(select p from unnest(ord[1:3]) p where p = any(v_av));
    v_jl := ord[4] is not null and ord[4] = any(v_av) and not (extract(isodow from d)::int = any(v_jl_no));
    v_rev := null;
    if v_nl <= 3 then
      -- pareja: los dos que menos llevan este mes (así Charlie rota con Yudi y Julieta y los sueldos se igualan)
      v_g := array(select q.p from unnest(v_core) with ordinality q(p, o) order by coalesce((v_mins->>q.p)::numeric, 0), q.o limit 2);
      v_g := array(select p from unnest(ord) p where p = any(v_g));
      if cardinality(v_g) < 2 and v_jl then v_g := v_g || ord[4]; end if;
      v_pairs := jsonb_build_array(to_jsonb(v_g));
    elsif v_nl <= 6 or not v_jl or cardinality(v_core) < 3 then
      v_g := v_core;
      if v_jl and (cardinality(v_g) < 2 or v_nl > 6) then v_g := v_g || ord[4]; end if;
      v_pairs := jsonb_build_array(to_jsonb(v_g));
      if v_nl > 6 then v_rev := 'REVISAR: ' || v_nl || ' pisos y un solo grupo, pedir refuerzo a Chio'; end if;
    else
      v_pairs := jsonb_build_array(jsonb_build_array(ord[1], ord[4]), jsonb_build_array(ord[2], ord[3]));
    end if;
    if jsonb_array_length(v_pairs -> 0) = 0 then
      update _plan p set nota = 'REVISAR: nadie disponible ese día (ausencias)'
       where p.fecha = d and p.tarea_id is not null and not p.fija and p.tipo in ('salida', 'salida-entrada');
      continue;
    end if;
    if jsonb_array_length(v_pairs) = 1 and jsonb_array_length(v_pairs -> 0) = 1 then
      v_rev := 'REVISAR: solo hay 1 persona disponible ese día';
    end if;

    v_np := jsonb_array_length(v_pairs);
    v_rot := (d - date '2026-01-05') % v_np;   -- rota quién empieza por el portal 1 y quién por el 2
    v_load := array_fill(0::numeric, array[v_np]);
    -- lo que cada grupo ya tiene fijo ese día cuenta en su carga
    v_tm := 0;
    for k in 1..v_np loop
      select coalesce(sum(p.minutos), 0) into v_tgt from _plan p
       where p.fecha = d and p.tarea_id is not null and p.fija and p.tipo in ('salida', 'salida-entrada')
         and array(select e from unnest(p.personas_antes) e order by 1) = array(select e from jsonb_array_elements_text(v_pairs -> (k - 1)) e order by 1);
      v_load[k] := v_tgt; v_tm := v_tm + v_tgt;
    end loop;

    -- Externos (Atlas, Nature): al grupo con más «hombres» según ajustes; si no, al menos cargado
    for x in select p.tarea_id, p.minutos from _plan p where p.fecha = d and p.tarea_id is not null and not p.fija
             and p.tipo in ('salida', 'salida-entrada') and p.apartamento in ('Atlas', 'Nature') loop
      select q.k into k from generate_series(1, v_np) q(k)
      order by (select count(*) from jsonb_array_elements_text(v_pairs -> (q.k - 1)) e where e = any(v_hombres)) desc, v_load[q.k], q.k limit 1;
      v_pair := array(select jsonb_array_elements_text(v_pairs -> (k - 1)));
      update _plan p set personas_plan = v_pair, nota = concat_ws(' · ', 'externo: 2 personas, mínimo 2 h', v_rev) where p.tarea_id = x.tarea_id;
      v_load[k] := v_load[k] + x.minutos;
    end loop;

    -- El resto, por bloques de zona seguidos; cada grupo, su parte según cuántos son
    select coalesce(sum(p.minutos), 0) into v_tgt from _plan p where p.fecha = d and p.tarea_id is not null and not p.fija
      and p.tipo in ('salida', 'salida-entrada');
    v_tgt := v_tgt + v_tm;
    v_tg := array(select v_tgt * jsonb_array_length(v_pairs -> (q.k - 1))
                         / (select count(*) from jsonb_array_elements(v_pairs) g2(v), jsonb_array_elements(g2.v) e2)
                  from generate_series(1, v_np) q(k) order by q.k);
    v_tgt := v_tgt / v_np;
    kc := null;
    for u in
      with c as (select p.tarea_id, p.zona, p.ord_k, p.minutos from _plan p where p.fecha = d and p.tarea_id is not null and not p.fija
                   and p.tipo in ('salida', 'salida-entrada') and p.apartamento not in ('Atlas', 'Nature') and p.personas_plan is null),
           g as (select c.zona, sum(c.minutos) gm from c group by c.zona)
      select c.zona || '#' || c.ord_k unidad,
             sum(c.minutos) um, array_agg(c.tarea_id) ids, min(c.zona) z, min(c.ord_k) o
      from c join g on g.zona = c.zona group by 1 order by 4, 5
    loop
      -- se sigue la ruta (zona, planta) con el mismo grupo hasta que llega a su parte; entonces pasa al que va más por debajo
      if kc is null then kc := v_rot + 1; end if;
      if v_load[kc] >= v_tg[kc] - 15 then
        select q.k into kc from generate_series(1, v_np) q(k) order by v_load[q.k] - v_tg[q.k], q.k limit 1;
      end if;
      k := kc;
      v_pair := array(select jsonb_array_elements_text(v_pairs -> (k - 1)));
      update _plan p set personas_plan = v_pair, nota = concat_ws(' · ', 'limpieza', v_rev) where p.tarea_id = any(u.ids);
      v_load[k] := v_load[k] + u.um;
    end loop;

    -- sumar al dinero lo repartido hoy
    for x in select unnest(personas_plan) per, minutos from _plan p where p.fecha = d and p.tarea_id is not null and not p.fija
             and p.tipo in ('salida', 'salida-entrada') loop
      if v_mins ? x.per then v_mins := jsonb_set(v_mins, array[x.per], to_jsonb((v_mins->>x.per)::numeric + x.minutos)); end if;
    end loop;
  end loop;

  return query select p.fecha, p.tarea_id, p.apartamento, p.tipo, p.personas_antes, p.personas_plan, p.fija, p.nota, p.minutos
               from _plan p order by p.fecha, p.tipo, p.personas_plan, p.apartamento;
end $function$;

-- Previsión de personal: «sin margen» = trabaja todo el equipo de limpieza (antes: 6 o más de 7)
-- (solo cambia «d.personas >= 6» por «d.personas >= cardinality(privado._reparto_orden())»; el resto es igual que en sql/40)

-- Probado el 11/12 ~19:00 con los 21 días siguientes (sin marcas a mano, con ausencias de mentira y con martes/miércoles sin José Luis),
-- todo dentro de pruebas que se deshacen solas. Con los datos reales no cambiaba ninguna tarea. Después: ajustes.reparto_auto = "real".
