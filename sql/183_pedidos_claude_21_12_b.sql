-- 183 · Más pedidos de Claude recepción (21/12/2026), Chio: «haz los 12 puntos».
-- 5) Ampliar noches = reserva DIRECTA nueva (R-21.12-AMPLIAR-NOCHES-RESERVA-DIRECTA, nota 1400):
--    privado.icnea_claude('crear_reserva_ampliacion', {numero, entrada, salida, total, pedido_por santi|chio, orden, [email, telefono, fact_*], ensayo})
--    copia los datos de la reserva original, abre las noches cerradas, la crea por el camino de cerrar_reserva y NO pone limpieza
--    en el día en que se juntan las dos reservas (tabla nueva privado.sin_limpieza_dias, que respeta icnea_esperado).
-- 6) Fotos de jornada: columna nueva foto_mini (miniatura de ~240 px que manda la app) y privado.fichajes_mini(fecha) para Claude (nota 1382).
-- 7) Vuelta al cuartito: los avisos de jornada esperan 45 min (ajuste vuelta_cuartito_min) y no 10–20 (R-21.12-TIEMPO-VUELTA-AL-CUARTITO, nota 1383).
-- 10) Aviso al móvil: si ntfy no contesta bien, se reintenta una vez (nota 1256).
-- 11) privado.fac_por_enviar: columna cliente (nombre del huésped) para no tener que buscarlo (nota 1256). Solo la lee Claude.
-- Deshacer: drop function privado.claude_ampliar_reserva, privado.fichajes_mini; volver a crear icnea_esperado, icnea_claude,
-- jornada_fichar, avisar, los dos vigías y la vista de antes (historial del repo). La tabla y la columna nuevas se pueden dejar.

-- 5) -----------------------------------------------------------------------------------------------
create table if not exists privado.sin_limpieza_dias (
  id bigserial primary key, apartamento text not null, fecha date not null, motivo text, creado timestamptz default now(),
  unique (apartamento, fecha));
alter table privado.sin_limpieza_dias enable row level security;

do $d$
declare v text := pg_get_functiondef('privado.icnea_esperado(date,date)'::regprocedure);
        a text := '    and not (d.entra and not d.sale and d.apartamento = any (array[''Cielo'']))';
begin
  if position(a in v) = 0 then raise exception 'icnea_esperado: no encuentro el ancla'; end if;
  execute replace(v, a, a || chr(10) || '    and not exists (select 1 from privado.sin_limpieza_dias s where s.apartamento = d.apartamento and s.fecha = d.fecha)  -- 183: ampliación de reserva');
end $d$;

create or replace function privado.claude_ampliar_reserva(p jsonb)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $f$
declare v_pedido text := lower(trim(coalesce(p->>'pedido_por', '')));
        v_orden text := left(trim(coalesce(p->>'orden', '')), 200);
        v_num text := regexp_replace(coalesce(p->>'numero', ''), '\D', '', 'g');
        v_ensayo boolean := coalesce((p->>'ensayo')::boolean, false);
        d1 date := (p->>'entrada')::date; d2 date := (p->>'salida')::date; total numeric := (p->>'total')::numeric;
        o jsonb; c jsonb; apto text; e0 date; s0 date; junta date; ab jsonb; r jsonb; b record;
begin
  if v_pedido not in ('santi', 'chio') or length(v_orden) < 5 then
    return jsonb_build_object('ok', false, 'motivo', 'Ampliar noches solo cuando lo pidan Santi o Chio: pon "pedido_por" (santi o chio) y en "orden" lo que han pedido.');
  end if;
  if length(v_num) < 3 then return jsonb_build_object('ok', false, 'motivo', 'falta el número de la reserva original'); end if;
  if d1 is null or d2 is null or d2 <= d1 then return jsonb_build_object('ok', false, 'motivo', 'fechas de las noches nuevas no válidas (entrada y salida)'); end if;
  if coalesce(total, 0) <= 0 then return jsonb_build_object('ok', false, 'motivo', 'falta el total de las noches nuevas'); end if;
  o := privado.icnea_claude('reserva', jsonb_build_object('numero', v_num));
  if not coalesce((o#>>'{reserva,encontrada}')::boolean, false) then return jsonb_build_object('ok', false, 'motivo', 'no encuentro esa reserva en ICNEA'); end if;
  apto := o#>>'{reserva,apartamento}'; e0 := (o#>>'{reserva,entrada}')::date; s0 := (o#>>'{reserva,salida}')::date;
  if (o#>>'{reserva,estado}') in ('cancelled', 'canceled') then return jsonb_build_object('ok', false, 'motivo', 'la reserva original está cancelada'); end if;
  junta := case when d2 = e0 then e0 when d1 = s0 then s0 end;
  if junta is null then
    return jsonb_build_object('ok', false, 'motivo', 'las noches nuevas tienen que ir pegadas a la reserva (' || e0 || ' → ' || s0 || '): o salen el día que entra, o entran el día que sale');
  end if;
  c := o#>'{reserva,cliente}';
  if v_ensayo then
    return jsonb_build_object('ok', true, 'ensayo', true, 'piso', apto, 'noches_nuevas', d1 || ' → ' || d2, 'total', total,
      'reserva_original', e0 || ' → ' || s0, 'sin_limpieza_el', junta,
      'que_hara', 'abrir las noches cerradas en ' || apto || ', crear la reserva directa nueva con los datos del cliente y no poner limpieza el ' || to_char(junta, 'DD/MM'));
  end if;
  -- 1) quitar el bloqueo: en ICNEA y el de la base (solo los cierres dentro de las noches nuevas)
  ab := privado.icnea_claude('abrir_noches', jsonb_build_object('apartamento', apto, 'desde', d1, 'hasta', d2 - 1));
  for b in select * from bloqueos where apartamento = apto and desde >= d1 and hasta <= d2 - 1 and coalesce(tipo, '') <> 'recepcion' loop
    insert into privado.icnea_cambios(accion, fecha, apartamento, detalle) values ('bloqueo_quitado_ampliacion', b.desde, apto, to_jsonb(b));
    delete from bloqueos where id = b.id;
  end loop;
  -- 2) la reserva directa nueva, por el camino de siempre (comprueba que está libre, 72 h de pago, aviso a recepción)
  r := privado.claude_cerrar_reserva(jsonb_build_object(
         'apartamento', apto, 'llegada', d1, 'salida', d2,
         'adultos', coalesce((o#>>'{reserva,personas,adultos}')::int, 1), 'ninos', coalesce((o#>>'{reserva,personas,ninos}')::int, 0),
         'bebes', coalesce((o#>>'{reserva,personas,bebes}')::int, 0),
         'nombre', coalesce(nullif(p->>'nombre', ''), c->>'nombre'), 'apellidos', coalesce(p->>'apellidos', ''),
         'email', coalesce(nullif(p->>'email', ''), c->>'email'), 'telefono', coalesce(nullif(p->>'telefono', ''), c->>'telefono'),
         'precio_total', total, 'canal', 'Ampliación de reserva', 'idioma', coalesce(c->>'idioma', 'es'),
         'notas', 'Ampliación de la reserva nº ' || v_num || ' (' || coalesce(o#>>'{reserva,canal}', '') || '). Sin limpieza el ' || to_char(junta, 'DD/MM') || '. Pedido por ' || v_pedido || ': ' || v_orden)
       || (select coalesce(jsonb_object_agg(k, p->k), '{}') from unnest(array['fact_nombre','fact_nif','fact_direccion','fact_cp','fact_ciudad','fact_pais']) k where p ? k));
  if coalesce((r->>'ok')::boolean, false) then
    insert into privado.sin_limpieza_dias(apartamento, fecha, motivo)
    values (apto, junta, 'ampliación de la reserva nº ' || v_num || ' (recepción #' || (r->>'id') || ')')
    on conflict (apartamento, fecha) do nothing;
    -- si la limpieza de ese día ya estaba creada y nadie la ha empezado, se quita
    for b in select * from tareas_limpieza where apartamento = apto and fecha = junta and inicio is null and fin is null and origen = 'icnea' loop
      insert into privado.icnea_cambios(accion, fecha, apartamento, detalle) values ('tarea_quitada', b.fecha, apto, to_jsonb(b) || '{"motivo":"ampliación de reserva"}');
      delete from tareas_limpieza where id = b.id;
    end loop;
  end if;
  insert into privado.icnea_claude_log(accion, ok, llamadas, ms, resultado, pedido_por, detalle)
  values ('crear_reserva_ampliacion', coalesce((r->>'ok')::boolean, false), 0, 0, left(coalesce(r->>'motivo', 'ok'), 200), v_pedido,
          jsonb_build_object('apartamento', apto, 'desde', d1, 'hasta', d2, 'total', total, 'orden', v_orden, 'rec', r->>'id'));
  return r || jsonb_build_object('abrir_noches', ab, 'sin_limpieza_el', junta,
    'ojo', 'Manda tú al cliente el precio y las formas de pago (R-07.12-PAGOS-RESERVAS-DIRECTAS). La reserva del portal NO se toca.');
end $f$;

do $d$
declare v text := pg_get_functiondef('privado.icnea_claude(text,jsonb)'::regprocedure);
        a text := '  if v_accion = ''quitar_noches'' then v_accion := ''cambiar_fechas''; end if;';
begin
  if position(a in v) = 0 then raise exception 'icnea_claude: no encuentro el ancla'; end if;
  execute replace(v, a, a || chr(10) || '  if v_accion in (''crear_reserva_ampliacion'', ''ampliar_reserva'') then return privado.claude_ampliar_reserva(p_params); end if;  -- 183');
end $d$;

-- 6) -----------------------------------------------------------------------------------------------
alter table privado.jornada_fichajes add column if not exists foto_mini text;

drop function if exists public.jornada_fichar(text, text, text, text, timestamptz, double precision, double precision, double precision, text, boolean);
create or replace function public.jornada_fichar(p_k text, p_momento text, p_datos text, p_huella text default null, p_foto_hecha timestamptz default null,
  p_lat double precision default null, p_lon double precision default null, p_prec double precision default null, p_gps text default null,
  p_hacer boolean default true, p_mini text default null)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare yo equipo; h date := _hoy(); z jsonb; dist int; m text; rep bigint; casi bigint; rep_quien text; casi_quien text;
  raros text[] := '{}'; nid bigint; hm text := privado._hm(now()); que text; det jsonb := '{}'::jsonb; vieja int;
begin
  yo := _quien(p_k);
  if p_momento not in ('inicio', 'fin') then raise exception 'no_valido'; end if;
  if p_datos is null or p_datos !~ '^data:image/(jpeg|png|webp);base64,' then raise exception 'foto_no_valida'; end if;
  if length(p_datos) > 1500000 then raise exception 'foto_muy_grande'; end if;
  m := md5(p_datos);
  que := case when p_momento = 'inicio' then 'EMPEZAR' else 'TERMINAR' end;
  select coalesce(valor, '{}'::jsonb) into z from ajustes where clave = 'jornada_foto_zona';
  if p_lat is not null and p_lon is not null and z ? 'lat' then
    dist := privado._metros((z ->> 'lat')::float8, (z ->> 'lon')::float8, p_lat, p_lon);
  end if;
  select f.id, e.nombre into rep, rep_quien from privado.jornada_fichajes f left join equipo e on e.id = f.persona
   where f.md5 = m order by f.id desc limit 1;
  if rep is null and p_huella ~ '^[0-9a-f]{16}$' then
    select f.id, e.nombre into casi, casi_quien from privado.jornada_fichajes f left join equipo e on e.id = f.persona
     where f.evento = 'foto' and f.huella is not null and f.fecha > h - 60 and f.fecha < h
       and privado._huella_dif(f.huella, p_huella) <= 2
     order by f.id desc limit 1;
  end if;
  if rep is not null then det := det || jsonb_build_object('repetida_de', rep);
    raros := raros || ('la foto es EXACTAMENTE la misma que una anterior' || case when rep_quien is distinct from yo.nombre then ' de ' || coalesce(rep_quien, '?') else '' end); end if;
  if casi is not null then det := det || jsonb_build_object('casi_igual_a', casi);
    raros := raros || ('la foto es casi idéntica a una de otro día' || case when casi_quien is distinct from yo.nombre then ' (de ' || coalesce(casi_quien, '?') || ')' else '' end || ': mírala'); end if;
  if dist is not null and dist > coalesce((z ->> 'radio_m')::int, 3000) then
    raros := raros || ('el móvil dice que está a ' || round(dist / 1000.0, 1) || ' km de ' || coalesce(z ->> 'nombre', 'la zona de trabajo')); end if;
  if coalesce(p_gps, '') = 'denegado' then raros := raros || 'no ha dejado que la app vea su ubicación (GPS)'::text; end if;
  if p_foto_hecha is not null then
    vieja := floor(extract(epoch from (now() - p_foto_hecha)) / 60);
    if vieja > 10 then det := det || jsonb_build_object('foto_hace_min', vieja); raros := raros || ('la foto se hizo hace ' || vieja || ' min'); end if;
  end if;
  insert into privado.jornada_fichajes(persona, fecha, momento, evento, foto, md5, huella, foto_hecha, lat, lon, precision_m, gps, distancia_m, detalle, foto_mini)
  values (yo.id, h, p_momento, 'foto', p_datos, m, case when p_huella ~ '^[0-9a-f]{16}$' then p_huella end, p_foto_hecha,
          p_lat, p_lon, p_prec, nullif(p_gps, ''), dist, det,
          case when p_mini ~ '^data:image/(jpeg|png|webp);base64,' and length(p_mini) <= 60000 then p_mini end)
  returning id into nid;
  if p_hacer then
    perform public.jornada(p_k, case when p_momento = 'inicio' then 'empezar' else 'terminar' end);
  end if;
  if cardinality(raros) > 0 then
    perform privado._fj_aviso('fj_raro:' || nid, yo.id,
      '📸 ' || yo.nombre || ' · ' || que || ' jornada a las ' || hm || ': ' || array_to_string(raros, '; ') || '. Míralo en Recepción › Equipo › 📸 Fichajes.');
  end if;
  return jsonb_build_object('ok', true, 'id', nid, 'raro', cardinality(raros) > 0);
end $function$;
revoke all on function public.jornada_fichar(text, text, text, text, timestamptz, double precision, double precision, double precision, text, boolean, text) from public;
grant execute on function public.jornada_fichar(text, text, text, text, timestamptz, double precision, double precision, double precision, text, boolean, text) to anon, authenticated;

create or replace function privado.fichajes_mini(p_fecha date default public._hoy())
 returns table(id bigint, persona text, momento text, hora text, foto_hecha text, foto_mini text)
 language sql stable security definer set search_path to 'public', 'privado'
as $f$
  select f.id, f.persona, f.momento, privado._hm(f.ts), privado._hm(f.foto_hecha), f.foto_mini
  from privado.jornada_fichajes f where f.fecha = p_fecha and f.evento = 'foto' order by f.ts;
$f$;

-- 7) -----------------------------------------------------------------------------------------------
insert into ajustes(clave, valor) values ('vuelta_cuartito_min', '45'::jsonb) on conflict (clave) do nothing;
do $d$
declare v text := pg_get_functiondef('privado.jornada_abierta_vigilar'::regproc);
        a text := 'max(t.fin) < p_ahora - interval ''20 minutes''';
begin
  if position(a in v) = 0 then raise exception 'jornada_abierta_vigilar: no encuentro el ancla'; end if;
  execute replace(v, a, 'max(t.fin) < p_ahora - make_interval(mins => privado._aj(''vuelta_cuartito_min'', ''45'')::int)');
end $d$;
do $d$
declare v text := pg_get_functiondef('privado.jornada_fichajes_vigia()'::regprocedure);
        a1 text := 'r.fin >= desde and r.fin < now() - interval ''10 minutes''';
        a2 text := 'fo > r.fin + interval ''10 minutes''';
begin
  if position(a1 in v) = 0 or position(a2 in v) = 0 then raise exception 'jornada_fichajes_vigia: no encuentro el ancla'; end if;
  v := replace(v, a1, 'r.fin >= desde and r.fin < now() - make_interval(mins => privado._aj(''vuelta_cuartito_min'', ''45'')::int)');
  v := replace(v, a2, 'fo > r.fin + make_interval(mins => privado._aj(''vuelta_cuartito_min'', ''45'')::int)');
  execute v;
end $d$;

-- 10) ----------------------------------------------------------------------------------------------
do $d$
declare v text := pg_get_functiondef('privado.avisar(text,text,boolean)'::regprocedure);
        a text := '        if found then v_movil := v_movil || r.id; else v_fallo := v_fallo || r.id; end if;';
begin
  if position(a in v) = 0 then raise exception 'avisar: no encuentro el ancla'; end if;
  execute replace(v, a,
'        if not found then  -- 183: un reintento si ntfy no contesta bien
          perform pg_sleep(1);
          perform 1 from http((''POST'', ''https://ntfy.sh/'' || v_canal,
            array[http_header(''Title'', ''Loto''), http_header(''Priority'', case when p_urgente then ''5'' else ''3'' end)],
            ''text/plain; charset=utf-8'', v_txt)::http_request) h2 where h2.status between 200 and 299;
        end if;
' || a);
end $d$;

-- 11) ----------------------------------------------------------------------------------------------
do $d$
declare v text := pg_get_viewdef('privado.fac_por_enviar'::regclass);
begin
  if v !~ 'AS enlace\s+FROM' then raise exception 'fac_por_enviar: no encuentro el ancla'; end if;
  execute 'create or replace view privado.fac_por_enviar as ' || regexp_replace(v, 'AS enlace\s+FROM', 'AS enlace, r.cliente AS cliente FROM');
end $d$;
