-- 171 · Extras de cliente y reposición los lleva LIMPIEZA (regla R-17.12-EXTRAS-Y-PAPEL-LOS-LLEVA-LIMPIEZA, Chio 17/12)
-- Cuando el piso solo tiene ACTIVACIÓN ese día (sin salida/entrada/salida-entrada), las peticiones de cliente
-- (edredón, almohadas, cuna, trona, cama extra…) y la reposición (papel, toallas, sábanas…) pasan a la tarjeta
-- «👕 FALTA POR LLEVAR» de la app de Limpieza desde el DÍA ANTES, para que lleguen antes de la activación.
-- No cambia el campo tipo ni los equipos ni los repartos. Solo añade columnas (no borra nada).

alter table privado.faltas
  add column if not exists para date,        -- día en que tiene que estar en el piso (antes de la activación)
  add column if not exists tarea_id bigint,  -- tarea de activación de la que sale
  add column if not exists extra boolean not null default false;  -- true = petición del cliente / reposición para una entrada

create unique index if not exists faltas_tarea_objeto on privado.faltas (tarea_id, objeto) where tarea_id is not null;

-- ¿Esta petición es un extra/reposición que lleva Limpieza? (no: horas de entrada, pellet…)
create or replace function privado._es_extra(t text) returns boolean language sql immutable as $$
  select coalesce(t, '') ~* '(edred|almohad|\mcuna|trona|cama extra|supletori|sof[aá] ?cama|manta|n[oó]rdico|papel|toalla|s[aá]bana|funda|coj[ií]n|barrera|exprimidor|cafetera|hervidor|tostadora|secador|plancha|calefactor|vaso|copa|olla|sart[eé]n)'
     and coalesce(t, '') !~* '(entrada anticipada|entrada temprana|salida tard|pellet)'
$$;

-- Pasa los extras de las activaciones de hoy a dentro de 3 días a «Falta por llevar». Devuelve cuántos nuevos.
create or replace function privado.extras_a_limpieza() returns int
language plpgsql security definer set search_path = public, privado as $$
declare r record; p text; n int := 0; c int; h date := _hoy();
begin
  for r in select t.id, t.fecha, t.apartamento, t.peticiones, t.peticiones_hechas from tareas_limpieza t
           where t.tipo = 'activar' and t.fecha between h and h + 3
             and not exists (select 1 from tareas_limpieza o where o.apartamento = t.apartamento and o.fecha = t.fecha
                             and o.tipo in ('salida', 'entrada', 'salida-entrada'))
  loop
    for p in select jsonb_array_elements_text(case when jsonb_typeof(r.peticiones) = 'array' then r.peticiones else '[]'::jsonb end) loop
      continue when not privado._es_extra(p);
      continue when coalesce(r.peticiones_hechas, '[]'::jsonb) ? p;
      insert into privado.faltas (apartamento, objeto, cantidad, por, para, tarea_id, extra)
      values (r.apartamento, left(p, 300), 1, 'Petición del cliente', r.fecha, r.id, true)
      on conflict (tarea_id, objeto) where tarea_id is not null do nothing;
      get diagnostics c = row_count; n := n + c;
    end loop;
  end loop;
  return n;
end $$;

-- Para Claude (recepción/limpieza): apuntar a mano un extra o reposición que tiene que estar en un piso un día.
create or replace function privado.extra_a_limpieza(p_apartamento text, p_para date, p_objeto text, p_cantidad int default 1)
returns bigint language plpgsql security definer set search_path = public, privado as $$
declare i bigint;
begin
  if not exists (select 1 from apartamentos where id = p_apartamento) then raise exception 'piso_no_existe: %', p_apartamento; end if;
  insert into privado.faltas (apartamento, objeto, cantidad, por, para, extra)
  values (p_apartamento, left(p_objeto, 300), greatest(coalesce(p_cantidad, 1), 1), 'Recepción', p_para, true) returning id into i;
  return i;
end $$;

revoke all on function privado.extras_a_limpieza() from public;
revoke all on function privado.extra_a_limpieza(text, date, text, int) from public;

-- Lista de la app: los extras salen desde el día antes de su fecha y hasta el día siguiente si nadie los tacha.
create or replace function public.faltas_lista(p_k text) returns jsonb
language plpgsql security definer set search_path = public, privado as $$
declare yo equipo; h date := _hoy();
begin
  yo := _quien(p_k);
  return coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'apartamento', f.apartamento, 'objeto', f.objeto, 'cantidad', f.cantidad, 'por', f.por,
            'dia', (f.ts at time zone 'Europe/Madrid')::date, 'de_hoy', (f.ts at time zone 'Europe/Madrid')::date = h,
            'para', f.para, 'extra', f.extra,
            'hecho', f.hecho is not null, 'hecho_por', f.hecho_por)
            order by f.hecho is not null, f.extra desc, f.para nulls last, f.apartamento, f.ts)
    from privado.faltas f
    where (f.hecho is null and (f.para is null or f.para between h - 1 and h + 1))
       or (f.hecho at time zone 'Europe/Madrid')::date = h), '[]'::jsonb);
end $$;

do $$ begin
  perform cron.unschedule('extras-a-limpieza') where exists (select 1 from cron.job where jobname = 'extras-a-limpieza');
  perform cron.schedule('extras-a-limpieza', '*/10 * * * *', 'select privado.extras_a_limpieza()');
end $$;
