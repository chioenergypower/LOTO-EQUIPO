-- 32 · Charlie en el reparto (penúltimo), grupo de 3 y puntos de camas · 06/12/2026 (OK de Chio)
-- Solo funciones y una fila de ajustes. No cambia tablas. Aplicada el 06/12/2026 (migración charlie_reparto_grupo_de_3_y_camas_20261206).
-- Charlie entra en el reparto desde el 20/12/2026. Los días de tres parejas se suma a la que queda en 1 chica + 2 chicos
-- y ese grupo de 3 se lleva los pisos con más camas. Los días de grupo de 3, un bloque va a una pareja si cabe al menos la mitad.

insert into ajustes(clave, valor) values ('reparto_desde', '{"charlie":"2026-12-20"}'::jsonb)
on conflict (clave) do update set valor = excluded.valor;

-- Puntos de camas de un piso: cada cama 1, cada litera 2 más, Galatinos +20 % (la ropa está en Alpes 2)
create or replace function privado.camas_pts(p_apto text)
returns numeric language sql stable set search_path to 'public', 'privado' as $f$
  select round((coalesce(f.camas_matrimonio, 0) + coalesce(f.camas_individuales, 0) + coalesce(f.sofas_cama, 0)
                + 2 * greatest(coalesce(f.literas, 0), case when f.camas ~* 'litera' then 1 else 0 end)
                + case when f.id is null or (f.camas_matrimonio is null and f.camas_individuales is null) then 3 else 0 end)
               * case when a.edificio = 'Galatinos' then 1.2 else 1 end, 1)
  from apartamentos a left join apartamentos_ficha f on f.id = a.id
  where a.id = p_apto
$f$;
revoke all on function privado.camas_pts(text) from public, anon, authenticated;

-- Orden del dinero: Yudi = Julieta > José Luis > Seba > Grishell > Charlie > Denzel
create or replace function privado._necesita(m jsonb, p text)
returns numeric language sql immutable set search_path to 'public', 'privado' as $f$
  select case p
    when 'yudi'      then coalesce((m->>'julieta')::numeric, 0) - coalesce((m->>'yudi')::numeric, 0)
    when 'julieta'   then coalesce((m->>'yudi')::numeric, 0) - coalesce((m->>'julieta')::numeric, 0)
    when 'jose_luis' then least(coalesce((m->>'yudi')::numeric, 0), coalesce((m->>'julieta')::numeric, 0)) - coalesce((m->>'jose_luis')::numeric, 0)
    when 'seba'      then coalesce((m->>'jose_luis')::numeric, 0) - coalesce((m->>'seba')::numeric, 0)
    when 'grishell'  then coalesce((m->>'seba')::numeric, 0) - coalesce((m->>'grishell')::numeric, 0)
    when 'charlie'   then coalesce((m->>'grishell')::numeric, 0) - coalesce((m->>'charlie')::numeric, 0)
    -- Denzel va detrás de Charlie solo cuando Charlie ya cuenta (está en la lista del mes)
    when 'denzel'    then coalesce((m->>(case when m ? 'charlie' then 'charlie' else 'grishell' end))::numeric, 0) - coalesce((m->>'denzel')::numeric, 0)
    else 0 end
$f$;

create or replace function privado.siguiente_refuerzo(p_fecha date default current_date)
returns text language sql stable security definer set search_path to 'public', 'privado' as $f$
  select o.p
  from unnest(array['yudi', 'julieta', 'jose_luis', 'seba', 'grishell', 'charlie', 'denzel']) with ordinality o(p, n)
  join equipo e on e.id = o.p and e.activo
  where not exists (select 1 from tareas_limpieza t where t.fecha = p_fecha and o.p = any(t.personas) and t.origen is distinct from 'prueba')
    and coalesce(((select valor from ajustes where clave = 'reparto_desde') ->> o.p)::date, p_fecha) <= p_fecha
  order by case when o.n <= 2 then 1 else o.n - 1 end,
           privado._minutos_hechos(o.p, date_trunc('month', p_fecha)::date, (date_trunc('month', p_fecha) + interval '1 month')::date)
  limit 1
$f$;

-- plan_reparto: se retoca sobre su definición (no se reescribe entera)
do $m$
declare d text; viejo text; nuevo text; r record;
begin
  select pg_get_functiondef('privado.plan_reparto(date,date)'::regprocedure) into d;
  if d like '%v_trio%' then raise notice 'plan_reparto ya estaba retocada'; return; end if;
  for r in select * from (values
    (1, $a$'grishell', 'denzel']$a$, $b$'grishell', 'charlie', 'denzel']$b$),
    (2, $a$v_av @> array['jose_luis', 'seba', 'grishell', 'charlie', 'denzel']$a$, $b$v_av @> array['jose_luis', 'seba', 'grishell', 'denzel']$b$),
    (3, $a$'seba', 'denzel']$a$, $b$'seba', 'charlie', 'denzel']$b$),
    (4, $a$v_act text[] := privado._activadores();$a$,
        $b$v_trio int := 0; v_tg numeric[]; v_desde jsonb := coalesce((select valor from ajustes where clave = 'reparto_desde'), '{}'); v_act text[] := privado._activadores();$b$),
    (5, $a$where not p = any(v_off));$a$, $b$where not p = any(v_off) and (not v_desde ? p or (v_desde->>p)::date <= d));$b$),
    (6, $a$into v_mins from unnest(ord) p;
    end if;$a$,
        $b$into v_mins from unnest(ord) p where not v_desde ? p or (v_desde->>p)::date < v_mes;
    end if;
    -- Quien empieza a mitad de mes entra en la cuenta el día que empieza, y entra con lo que lleva quien va
    -- justo delante en el orden (si no, pasaría por delante de todos hasta «alcanzarles»).
    for pp in select p from unnest(ord) p where v_desde ? p and (v_desde->>p)::date <= d and not v_mins ? p loop
      v_mins := v_mins || jsonb_build_object(pp,
        privado._minutos_hechos(pp, v_mes, greatest(v_mes, least(d, p_desde)))
        + case when (v_desde->>pp)::date > p_desde then coalesce((v_mins->>ord[array_position(ord, pp) - 1])::numeric, 0)
               else privado._minutos_hechos(ord[array_position(ord, pp) - 1], v_mes, (v_desde->>pp)::date) end);
    end loop;$b$),
    (7, $a$    v_np := jsonb_array_length(v_pairs);$a$,
        $b$    -- Grupo de 3: los días de tres parejas, si Charlie trabaja, se suma a la pareja que queda en 1 chica + 2 chicos
    v_trio := 0;
    if jsonb_array_length(v_pairs) = 3 and 'charlie' = any(v_av) and not v_pairs::text like '%"charlie"%' then
      select q.k into v_trio from generate_series(1, 3) q(k)
      where (select count(*) from jsonb_array_elements_text(v_pairs -> (q.k - 1)) e where not e = any(v_hombres)) = 1
      order by q.k limit 1;
      v_trio := coalesce(v_trio, 0);
      if v_trio > 0 then v_pairs := jsonb_set(v_pairs, array[(v_trio - 1)::text], (v_pairs -> (v_trio - 1)) || '"charlie"'::jsonb); end if;
    end if;

    v_np := jsonb_array_length(v_pairs);$b$),
    (8, $a$e = any(v_hombres)) desc, v_load[q.k], q.k limit 1;$a$, $b$e = any(v_hombres)) desc, (q.k = v_trio), v_load[q.k], q.k limit 1;$b$),
    (9, $a$and p.tipo in ('salida', 'salida-entrada') and p.apartamento not in ('Atlas', 'Nature')),$a$,
        $b$and p.tipo in ('salida', 'salida-entrada') and p.apartamento not in ('Atlas', 'Nature') and p.personas_plan is null),$b$),
    (10, $a$    v_tgt := v_tgt / v_np;
    i := 1;$a$,
        $b$    -- cada grupo, su parte según cuántos son (un grupo de 3 lleva más pisos que una pareja)
    v_tg := array(select v_tgt * jsonb_array_length(v_pairs -> (q.k - 1))
                         / (select count(*) from jsonb_array_elements(v_pairs) g2(v), jsonb_array_elements(g2.v) e2)
                  from generate_series(1, v_np) q(k) order by q.k);
    v_tgt := v_tgt / v_np;
    -- El grupo de 3 elige primero: los bloques con más camas (literas sobre todo)
    if v_trio > 0 then
      for u in
        with c as (select p.tarea_id, p.zona, p.ord_k, p.minutos, privado.camas_pts(p.apartamento) cp from _plan p
                   where p.fecha = d and p.tarea_id is not null and not p.fija
                     and p.tipo in ('salida', 'salida-entrada') and p.apartamento not in ('Atlas', 'Nature')),
             g as (select c.zona, sum(c.minutos) gm from c group by c.zona)
        select sum(c.minutos) um, array_agg(c.tarea_id) ids, avg(c.cp) cm
        from c join g on g.zona = c.zona
        group by case when g.gm > v_tg[v_trio] then c.zona || '#' || c.ord_k else c.zona end
        order by 3 desc, 1 desc
      loop
        continue when v_load[v_trio] + u.um > v_tg[v_trio] + 15;
        update _plan p set personas_plan = array(select jsonb_array_elements_text(v_pairs -> (v_trio - 1))),
                           nota = 'limpieza (grupo de 3: los pisos con más camas)' where p.tarea_id = any(u.ids);
        v_load[v_trio] := v_load[v_trio] + u.um;
      end loop;
    end if;
    i := 1;$b$),
    (11, $a$exit when i >= v_np or v_load[k] < v_tgt - 15;$a$, $b$exit when i >= v_np or (case when v_trio > 0 then v_load[k] + u.um / 2.0 <= v_tg[k] else v_load[k] < v_tg[k] - 15 end);$b$)
  ) v(n, viejo, nuevo) order by n loop
    if position(r.viejo in d) = 0 then raise exception 'plan_reparto: no encuentro el trozo %', r.n; end if;
    d := replace(d, r.viejo, r.nuevo);
  end loop;
  execute d;
end $m$;
