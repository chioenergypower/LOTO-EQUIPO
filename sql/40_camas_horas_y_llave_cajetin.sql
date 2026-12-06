-- 40 · Camas: hora de empezar y de acabar, y llave del cliente en el cajetín · 06/12/2026 (pedido de Chio, por voz)
-- Aplicada: camas_horas_y_llave_cajetin_20261206.
-- ESTRUCTURA: tres columnas nuevas en tareas_limpieza (vacías por defecto; no cambia nada de lo que había):
--   camas_inicio   = hora a la que quien hace camas (Charlie) empieza las camas de ese piso
--   camas_fin      = hora a la que las deja hechas
--   llave_cajetin  = hora a la que marca «llave del cliente dentro del cajetín» (lo primero que hace al llegar)
-- Con eso los compañeros ven dónde está Charlie, si las camas están hechas y que la llave está en el cajetín.

alter table public.tareas_limpieza
  add column if not exists camas_inicio timestamptz,
  add column if not exists camas_fin timestamptz,
  add column if not exists llave_cajetin timestamptz;
comment on column public.tareas_limpieza.camas_inicio is 'Hora a la que el puesto de camas (ajustes.puesto_camas) empieza las camas del piso';
comment on column public.tareas_limpieza.camas_fin is 'Hora a la que deja las camas hechas';
comment on column public.tareas_limpieza.llave_cajetin is 'Hora a la que marca: llave del cliente dentro del cajetín';

-- mi_dia: cada tarea trae las tres horas y «camas_de» (nombre de quien hace las camas, si no soy yo);
-- arriba, «camas_ahora» (dónde está ahora) y «camas_ultima» (el último piso que dejó hecho).
do $t$
declare d text; v1 text; v2 text;
begin
  select pg_get_functiondef('public.mi_dia(text)'::regprocedure) into d;
  v1 := $a$'camas_hechas', t.camas_hechas,$a$;
  v2 := $a$    'equipo_hoy', coalesce($a$;
  assert position(v1 in d) > 0, 'v1'; assert position(v2 in d) > 0, 'v2';
  d := replace(d, v1, $a$'camas_hechas', t.camas_hechas,
        'camas_inicio', t.camas_inicio, 'camas_fin', t.camas_fin, 'llave_cajetin', t.llave_cajetin,
        'camas_de', case when t.tipo in ('salida', 'salida-entrada') then (select e.nombre from equipo e
                where e.id <> yo.id and (e.id = any(t.personas) or e.id = any(t.solo_camas))
                  and coalesce((select valor ? e.id from ajustes where clave = 'puesto_camas'), false) order by e.nombre limit 1) end,$a$);
  d := replace(d, v2, $a$    'camas_ahora', coalesce((select jsonb_agg(jsonb_build_object('nombre', e.nombre, 'apartamento', t.apartamento, 'desde', t.camas_inicio) order by t.camas_inicio)
        from tareas_limpieza t join equipo e on (e.id = any(t.personas) or e.id = any(t.solo_camas))
        where t.fecha = h and t.camas_inicio is not null and t.camas_fin is null and not coalesce(t.camas_hechas, false)
          and coalesce((select valor ? e.id from ajustes where clave = 'puesto_camas'), false)), '[]'),
    'camas_ultima', (select jsonb_build_object('nombre', e.nombre, 'apartamento', t.apartamento, 'hora', t.camas_fin)
        from tareas_limpieza t join equipo e on (e.id = any(t.personas) or e.id = any(t.solo_camas))
        where t.fecha = h and t.camas_fin is not null
          and coalesce((select valor ? e.id from ajustes where clave = 'puesto_camas'), false) order by t.camas_fin desc limit 1),
    'equipo_hoy', coalesce($a$);
  execute d;
end $t$;

-- tarea: acciones nuevas «camas_empezar», «camas_empezar_llave» (empieza y marca la llave) y «llave_cajetin»; «camas» guarda la hora de acabar.
create or replace function public.tarea(p_k text, p_id bigint, p_accion text) returns void
language plpgsql security definer set search_path to 'public' as $function$
declare yo equipo; t tareas_limpieza; ini timestamptz; v_acc text := p_accion; v_marca constant jsonb := '"🛋️ Ropa del sofá cama"';
begin
  yo := _quien(p_k);
  select * into t from tareas_limpieza where id = p_id and fecha = _hoy()
     and (yo.id = any(personas) or yo.id = any(solo_camas));
  if not found then raise exception 'tarea_no_asignada'; end if;
  -- Ropa del sofá cama: la app termina con «terminar_sofa» (deja la marca). Si alguien termina sin marcarla, aviso a Recepción y a Claude.
  if v_acc = 'terminar_sofa' then
    update tareas_limpieza set peticiones_hechas = peticiones_hechas || v_marca where id = p_id and not peticiones_hechas @> jsonb_build_array(v_marca);
    v_acc := 'terminar';
  elsif v_acc = 'terminar' and t.fin is null and t.tipo in ('salida', 'salida-entrada')
        and not t.peticiones_hechas @> jsonb_build_array(v_marca)
        and exists (select 1 from apartamentos_ficha f where f.id = t.apartamento and coalesce(f.sofas_cama, 0) > 0) then
    insert into mensajes(de, para, apartamento, texto) values (yo.id, 'recepcion', t.apartamento, '🛋️ Terminado SIN marcar la ropa del sofá cama');
    insert into mensajes(de, para, apartamento, texto) values ('sistema', 'claude', t.apartamento, '🛋️ ' || t.apartamento || ': ' || yo.nombre || ' ha terminado SIN marcar la ropa del sofá cama.');
  end if;
  if v_acc = 'empezar' then update tareas_limpieza set inicio = coalesce(inicio, now()) where id = p_id;
  elsif v_acc = 'terminar' then update tareas_limpieza set fin = now(), inicio = coalesce(inicio, now()),
           activado = case when tipo = 'activar' then coalesce(activado, now()) else activado end,
           activado_por = case when tipo = 'activar' then coalesce(activado_por, yo.id) else activado_por end where id = p_id;
  elsif v_acc = 'reiniciar' then update tareas_limpieza set inicio = null, fin = null,
           activado = case when tipo = 'activar' then null else activado end,
           activado_por = case when tipo = 'activar' then null else activado_por end where id = p_id;
  elsif v_acc = 'camas_empezar' then update tareas_limpieza set camas_inicio = coalesce(camas_inicio, now()) where id = p_id;
  elsif v_acc = 'camas_empezar_llave' then update tareas_limpieza set camas_inicio = coalesce(camas_inicio, now()), llave_cajetin = coalesce(llave_cajetin, now()) where id = p_id;
  elsif v_acc = 'llave_cajetin' then update tareas_limpieza set llave_cajetin = coalesce(llave_cajetin, now()) where id = p_id;
  elsif v_acc = 'camas' then update tareas_limpieza set camas_hechas = true, camas_fin = coalesce(camas_fin, now()), camas_inicio = coalesce(camas_inicio, now()) where id = p_id;
  else raise exception 'accion_no_valida'; end if;
  if t.origen is distinct from 'prueba' and privado._aj('jornada_sola', 'false') = 'true' then
    if v_acc in ('empezar', 'terminar') then
      ini := coalesce(t.inicio, now());
      perform privado.jornada_asegurar(yo.id, ini, yo.id, t.apartamento);
      if yo.id = any(t.personas) then
        perform privado.jornada_asegurar(x, ini, yo.id, t.apartamento) from unnest(t.personas) x where x <> yo.id;
      end if;
    elsif v_acc in ('camas', 'camas_empezar', 'camas_empezar_llave', 'llave_cajetin') then
      perform privado.jornada_asegurar(yo.id, now(), yo.id, t.apartamento);
    end if;
  end if;
end $function$;
