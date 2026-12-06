-- 37 · Ropa del sofá cama obligatoria y puesto de camas (Charlie) · 06/12/2026 (OK de Chio)
-- Aplicada: sofa_cama_obligatorio_y_puesto_camas_20261206. Solo funciones y una fila de ajustes. No cambia tablas.
--  · mi_dia: cada tarea trae «sofa_cama» (n.º de sofás cama del piso), «sofa_ok», «camas» (texto de la ficha) y «dif_camas».
--    Quien está en ajustes.puesto_camas ve sus limpiezas en modo camas («solo_camas») y recibe «puesto_camas» = true.
--  · tarea: acción nueva «terminar_sofa» (deja la marca «🛋️ Ropa del sofá cama» en peticiones_hechas y termina).
--    Si alguien termina un piso con sofá cama sin la marca (app antigua), aviso a Recepción y a Claude.
--    «camas» también arranca la jornada de quien la pulsa.

insert into ajustes(clave, valor) values ('puesto_camas', '["charlie"]') on conflict (clave) do nothing;

do $t$
declare d text; v1 text; v2 text; v3 text; v4 text;
begin
  select pg_get_functiondef('public.mi_dia(text)'::regprocedure) into d;
  v1 := $a$'solo_camas', yo.id = any(t.solo_camas), 'camas_hechas', t.camas_hechas,$a$;
  v2 := E'join apartamentos a on a.id = t.apartamento\n      where t.fecha = h and (yo.id = any(t.personas)';
  v3 := 'declare yo equipo; h date := _hoy(); res jsonb;';
  v4 := E'    ''fecha'', h,\n';
  assert position(v1 in d) > 0, 'v1'; assert position(v2 in d) > 0, 'v2'; assert position(v3 in d) > 0, 'v3'; assert position(v4 in d) > 0, 'v4';
  d := replace(d, v1, $a$'solo_camas', yo.id = any(t.solo_camas) or (v_camas and t.tipo in ('salida', 'salida-entrada')), 'camas_hechas', t.camas_hechas,
        'sofa_cama', case when t.tipo in ('salida', 'salida-entrada') then coalesce(f.sofas_cama, 0) else 0 end,
        'sofa_ok', t.peticiones_hechas @> '["🛋️ Ropa del sofá cama"]'::jsonb,
        'camas', nullif(trim(regexp_replace(coalesce(f.camas, ''), '\s*\([^)]*\)', '', 'g')), ''),
        'dif_camas', (select c.dificultad_camas from privado.apartamentos_camas c where c.apartamento = t.apartamento),$a$);
  d := replace(d, v2, E'join apartamentos a on a.id = t.apartamento left join apartamentos_ficha f on f.id = a.id\n      where t.fecha = h and (yo.id = any(t.personas)');
  d := replace(d, v3, 'declare yo equipo; h date := _hoy(); res jsonb; v_camas boolean;');
  d := replace(d, 'yo := _quien(p_k); perform privado.app_latido', 'yo := _quien(p_k); v_camas := coalesce((select valor ? yo.id from ajustes where clave = ''puesto_camas''), false); perform privado.app_latido');
  d := replace(d, v4, E'    ''fecha'', h, ''puesto_camas'', v_camas,\n');
  assert position('v_camas := coalesce' in d) > 0, 'v5';
  execute d;
end $t$;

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
  elsif v_acc = 'camas' then update tareas_limpieza set camas_hechas = true where id = p_id;
  else raise exception 'accion_no_valida'; end if;
  if t.origen is distinct from 'prueba' and privado._aj('jornada_sola', 'false') = 'true' then
    if v_acc in ('empezar', 'terminar') then
      ini := coalesce(t.inicio, now());
      perform privado.jornada_asegurar(yo.id, ini, yo.id, t.apartamento);
      if yo.id = any(t.personas) then
        perform privado.jornada_asegurar(x, ini, yo.id, t.apartamento) from unnest(t.personas) x where x <> yo.id;
      end if;
    elsif v_acc = 'camas' then
      perform privado.jornada_asegurar(yo.id, now(), yo.id, t.apartamento);
    end if;
  end if;
end $function$;

-- Recepción: la lista de pisos y el buscador de disponibilidad traen «sofas_cama» para enseñar «su ropa queda siempre preparada en el piso».
do $t$
declare d text; v text;
begin
  select pg_get_functiondef('public.rec_apartamentos(text)'::regprocedure) into d;
  v := $a$'altillo',f.altillo,$a$;
  assert position(v in d) > 0, 'rec_apartamentos';
  execute replace(d, v, $a$'altillo',f.altillo,'sofas_cama',coalesce(f.sofas_cama,0),$a$);
  select pg_get_functiondef('public.rec_disponibles(text, date, date, integer)'::regprocedure) into d;
  v := $a$'camas', f.camas,$a$;
  assert position(v in d) > 0, 'rec_disponibles';
  execute replace(d, v, $a$'camas', f.camas, 'sofas_cama', coalesce(f.sofas_cama, 0),$a$);
end $t$;
