-- 127 · Piso SUCIO al ir a activar + Claude se entera de cada activación · 11/12/2026 (Chio)
-- Chio 11/12 (Nordkapp estaba sucio al ir a activar):
--   · En Recepción (y en Limpieza, cuando Yudi activa) un botón «🧽 No está limpio · avisar a limpieza».
--   · Al pulsarlo: la base elige la pareja de limpieza con menos trabajo hoy, se lo pone en su lista,
--     les manda aviso a la app y al móvil, avisa a Claude recepción (que confirma o cambia el equipo y
--     habla con el cliente) y contesta en la app quién va a limpiar, para que Santi las llame.
--   · Cuando terminan, el piso queda ACTIVADO solo (salida y entrada: limpieza lo deja activo).
--   · Cada vez que se activa un piso (Santi o Yudi), Claude recepción recibe una nota: ya puede entrar el cliente.
--   · _estado_piso (lo que lee el asistente 💬 de Recepción) ya no dice «listo para entrar» si el piso
--     está sin activar: dice «por_activar», «sucio» o «listo_para_entrar» (activado).
-- No se borra nada. Tabla nueva: privado.pisos_sucios.

create table if not exists privado.pisos_sucios (
  id bigserial primary key,
  tarea bigint not null references public.tareas_limpieza(id),
  fecha date not null,
  apartamento text not null,
  avisado_por text not null,
  nota text,
  personas text[] not null default '{}',
  creado timestamptz not null default now(),
  limpio timestamptz
);
alter table privado.pisos_sucios enable row level security;
revoke all on privado.pisos_sucios from anon, authenticated;
create index if not exists pisos_sucios_tarea on privado.pisos_sucios(tarea);

-- 1) El botón: avisa de piso sucio (Recepción o Limpieza)
create or replace function public.rec_piso_sucio(p_k text, p_id bigint, p_nota text default null)
returns jsonb language plpgsql security definer set search_path = public, privado as $f$
declare yo equipo; t tareas_limpieza; h date := (now() at time zone 'Europe/Madrid')::date;
  v_par text[]; v_nom text; v_apt text; v_hm text := to_char(now() at time zone 'Europe/Madrid', 'HH24:MI');
  v_nota text := nullif(left(regexp_replace(trim(coalesce(p_nota, '')), '\s+', ' ', 'g'), 300), '');
  v_ya privado.pisos_sucios; d text; v_otros text; v_entra text;
begin
  select * into yo from equipo where clave = p_k and activo and rol in ('recepcion', 'limpieza');
  if yo is null then raise exception 'enlace_no_valido' using errcode = 'P0001'; end if;
  select * into t from tareas_limpieza where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'No encuentro ese piso en la lista de hoy.'); end if;
  if t.fecha <> h then return jsonb_build_object('ok', false, 'motivo', 'Solo se puede avisar de los pisos de hoy.'); end if;
  if t.tipo <> 'activar' then return jsonb_build_object('ok', false, 'motivo', 'Este aviso es para los pisos que hay que activar. En «salida y entrada» la limpieza ya está en marcha.'); end if;
  select * into v_ya from privado.pisos_sucios where tarea = t.id and limpio is null order by id desc limit 1;
  if found then
    return jsonb_build_object('ok', true, 'ya', true, 'apartamento', t.apartamento, 'personas', to_jsonb(privado._nombres(v_ya.personas)),
      'texto', 'Ya estaba avisado a las ' || to_char(v_ya.creado at time zone 'Europe/Madrid', 'HH24:MI') || ' por ' || v_ya.avisado_por ||
               ': lo limpian ' || privado._nombres(v_ya.personas) || '. Llámalas si quieres confirmar.');
  end if;
  v_apt := upper(t.apartamento);
  -- quién limpia: la pareja de hoy con menos trabajo (la misma regla que una limpieza nueva, Chio 04/12)
  v_par := privado.pareja_con_menos(h, t.apartamento);
  if v_par is null or cardinality(v_par) = 0 then v_par := array['yudi', 'julieta']; end if;
  v_nom := privado._nombres(v_par);
  v_entra := case when t.hora_entrada is not null then ' a las ' || t.hora_entrada else ' hoy' end;
  perform set_config('loto.auto', 'no', true);
  update tareas_limpieza set personas = v_par, personas_manual = true, activado = null, activado_por = null,
    inicio = case when fin is not null then null else inicio end, fin = null,
    nota = concat_ws(' · ', nullif(nota, ''), '🧽 ' || v_hm || ' SUCIO al ir a activar (' || yo.nombre || ')' || coalesce(': ' || v_nota, '') ||
      '. Limpieza completa: ' || v_nom || '. Al terminar queda activado.')
  where id = t.id;
  insert into privado.pisos_sucios(tarea, fecha, apartamento, avisado_por, nota, personas) values (t.id, h, t.apartamento, yo.nombre, v_nota, v_par);
  -- aviso a cada limpiadora (app + móvil)
  foreach d in array v_par loop
    v_otros := privado._nombres(array(select x from unnest(v_par) x where x <> d));
    perform privado.avisar(d, '🚨 ' || v_apt || ' está SUCIO y entra cliente' || v_entra || '. Lo limpias tú' || coalesce(' con ' || nullif(v_otros, ''), '') ||
      ' en cuanto puedas. Ya lo tienes en tu lista. Al terminar queda listo para el cliente.' || coalesce(' Nota: ' || v_nota, ''), true);
  end loop;
  -- aviso a Claude recepción: confirma o cambia el equipo y habla con el cliente
  insert into rec_notas(de, para, apartamento, texto, importante, tipo) values (yo.nombre, 'claude', t.apartamento,
    '🧽 PISO SUCIO · ' || v_apt || ': lo avisa ' || yo.nombre || ' a las ' || v_hm || ' al ir a activarlo' || coalesce(' («' || v_nota || '»)', '') ||
    '. Entra cliente' || v_entra || '. La base ha mandado a limpiarlo a ' || v_nom || ' (ya lo tienen en su lista y aviso en el móvil). ' ||
    'Claude: confirma o cambia el equipo (privado.tarea_personas) y, si la entrada se retrasa, avisa al cliente. Cuando terminen, el piso queda activado solo y te llega otra nota.',
    true, 'sucio');
  perform privado.avisar('chio', '🧽 ' || v_apt || ' estaba SUCIO al ir a activar (' || yo.nombre || '). Van a limpiarlo ' || v_nom || '. Entra cliente' || v_entra || '.', false);
  return jsonb_build_object('ok', true, 'apartamento', t.apartamento, 'personas', to_jsonb(v_nom),
    'texto', 'Vale. He avisado a ' || v_nom || ': van a limpiar ' || t.apartamento || ' en cuanto puedan. Ya lo tienen en su lista y les ha llegado el aviso al móvil. ' ||
             'Llámalas para confirmar que lo han visto. Cuando terminen, el piso queda activado solo y te aparecerá aquí.');
end $f$;
revoke all on function public.rec_piso_sucio(text, bigint, text) from public;
grant execute on function public.rec_piso_sucio(text, bigint, text) to anon, authenticated;

-- 2) Al terminar un «activar» (limpieza o la limpieza de un piso sucio): queda ACTIVADO y Claude se entera
create or replace function privado.trg_activar_fin() returns trigger language plpgsql security definer set search_path = public, privado as $f$
declare v_s privado.pisos_sucios; v_nom text; v_hm text; v_sucio boolean;
begin
  if new.fin is not null and old.fin is null and new.tipo = 'activar' and new.origen is distinct from 'prueba' then
    v_nom := coalesce(nullif(privado._nombres(new.personas), ''), 'Limpieza');
    v_hm := to_char(new.fin at time zone 'Europe/Madrid', 'HH24:MI');
    select * into v_s from privado.pisos_sucios where tarea = new.id and limpio is null order by id desc limit 1;
    v_sucio := found;
    if v_sucio then update privado.pisos_sucios set limpio = new.fin where id = v_s.id; end if;
    if new.activado is null then new.activado := new.fin; new.activado_por := v_nom; end if;
    insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'claude', new.apartamento,
      '✅ ' || upper(new.apartamento) || ' ACTIVADO a las ' || v_hm || ' (' || v_nom || case when v_sucio then ', después de limpiarlo porque estaba sucio' else '' end ||
      '): ya puede entrar el cliente' || coalesce(' (llega a las ' || new.hora_entrada || ')', '') || '. Si está esperando o ha preguntado, díselo.', true, 'activado');
    if v_sucio then
      insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', new.apartamento,
        '✅ ' || upper(new.apartamento) || ' ya está limpio y activado (' || v_nom || ', ' || v_hm || '). Puede entrar el cliente.', false);
    end if;
  end if;
  return new;
end $f$;
drop trigger if exists trg_activar_fin on public.tareas_limpieza;
create trigger trg_activar_fin before update of fin on public.tareas_limpieza for each row execute function privado.trg_activar_fin();

-- 3) «✅ Activado» de Recepción: además, nota a Claude
create or replace function public.rec_activado(p_k text, p_id bigint, p_si boolean default true)
returns void language plpgsql security definer set search_path = public as $f$
declare yo equipo; t tareas_limpieza;
begin
  select * into yo from equipo where clave = p_k and activo and rol = 'recepcion';
  if yo is null then raise exception 'enlace_no_valido' using errcode = 'P0001'; end if;
  update tareas_limpieza set activado = case when p_si then now() end, activado_por = case when p_si then yo.nombre end where id = p_id returning * into t;
  if found and t.origen is distinct from 'prueba' then  -- 127: Claude se entera al momento
    insert into rec_notas(de, para, apartamento, texto, importante, tipo) values (yo.nombre, 'claude', t.apartamento,
      case when p_si then '✅ ' || upper(t.apartamento) || ' ACTIVADO por ' || yo.nombre || ' a las ' || to_char(now() at time zone 'Europe/Madrid', 'HH24:MI') ||
        ': ya puede entrar el cliente' || coalesce(' (llega a las ' || t.hora_entrada || ')', '') || '. Si está esperando o ha preguntado, díselo.'
      else '↩️ ' || upper(t.apartamento) || ': ' || yo.nombre || ' ha DESHECHO la activación. Todavía NO está listo para entrar.' end,
      true, 'activado');
  end if;
end $f$;

-- 4) Lista de activar: trae el aviso de sucio abierto
create or replace function public.rec_activar_lista(p_k text, p_fecha date default null)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare yo equipo; f date := coalesce(p_fecha, (now() at time zone 'Europe/Madrid')::date);
begin
  select * into yo from equipo where clave = p_k and activo and rol = 'recepcion';
  if yo is null then raise exception 'enlace_no_valido' using errcode = 'P0001'; end if;
  return jsonb_build_object('fecha', f, 'pisos', coalesce((
    select jsonb_agg(jsonb_build_object('id', t.id, 'apartamento', t.apartamento, 'tipo', t.tipo, 'hora_entrada', t.hora_entrada,
      'energia', t.energia, 'peticiones', t.peticiones, 'limpio', t.fin, 'activado', t.activado, 'activado_por', t.activado_por,
      'sucio', (select jsonb_build_object('hora', to_char(s.creado at time zone 'Europe/Madrid', 'HH24:MI'), 'por', s.avisado_por, 'nota', s.nota,
                  'personas', privado._nombres(s.personas), 'limpio', s.limpio,
                  'empezado', to_char(t.inicio at time zone 'Europe/Madrid', 'HH24:MI'))
                from privado.pisos_sucios s where s.tarea = t.id order by s.id desc limit 1),
      'reposiciones', (select coalesce(jsonb_agg(jsonb_build_object('objeto', r.objeto, 'precio', r.precio)), '[]') from reposiciones r
                       where r.apartamento = t.apartamento and (r.creado at time zone 'Europe/Madrid')::date = f),
      'partes', (select coalesce(jsonb_agg(jsonb_build_object('descripcion', p.descripcion, 'urgente', p.urgente, 'estado', p.estado)), '[]') from partes p
                       where p.apartamento = t.apartamento and p.cerrado is null))
      order by t.activado nulls first, t.hora_entrada nulls last, t.apartamento)
    from tareas_limpieza t where t.fecha = f and t.tipo in ('activar','entrada','salida-entrada')), '[]'));
end $f$;

-- 5) Estado del piso (panel y asistente 💬): por activar / sucio / listo (activado)
create or replace function public._estado_piso(p_apto text, p_f date) returns jsonb language sql stable as $f$
  with tt as (select t.* from tareas_limpieza t where t.apartamento = p_apto and t.fecha = p_f order by t.id limit 1),
  e as (
    select
      exists(select 1 from estancias s where s.apartamento = p_apto and s.llegada <= p_f and s.salida > p_f) ocupado_noche,
      exists(select 1 from estancias s where s.apartamento = p_apto and s.llegada = p_f) llega,
      exists(select 1 from estancias s where s.apartamento = p_apto and s.salida = p_f) sale,
      (select s.hora_entrada from estancias s where s.apartamento = p_apto and s.llegada = p_f limit 1) hora_llegada,
      (select b.motivo from bloqueos b where b.apartamento = p_apto and b.desde <= p_f and b.hasta >= p_f limit 1) bloqueo,
      (select tipo from tt) t_tipo, (select inicio from tt) t_inicio, (select fin from tt) t_fin, (select hora_salida from tt) t_hs,
      (select nota from tt) t_nota, (select hora_entrada from tt) t_he,
      (select activado from tt) t_act, (select activado_por from tt) t_actpor,
      (select (select string_agg(coalesce(q.nombre, u.id), ' y ' order by u.n) from unnest(tt.personas) with ordinality u(id, n) left join equipo q on q.id = u.id) from tt) t_quien,
      (select jsonb_build_object('avisado_a_las', to_char(s.creado at time zone 'Europe/Madrid', 'HH24:MI'), 'por', s.avisado_por, 'nota', s.nota,
               'lo_limpian', privado._nombres(s.personas)) from privado.pisos_sucios s join tt on tt.id = s.tarea where s.limpio is null order by s.id desc limit 1) sucio,
      (select count(*) from partes p where p.apartamento = p_apto and p.estado not in ('hecho','cerrado','terminado','anulado')) partes
  )
  select jsonb_build_object(
    'apartamento', p_apto,
    'ocupado', ocupado_noche, 'llega', llega, 'sale', sale, 'hora_llegada', hora_llegada,
    'bloqueo', bloqueo, 'partes_abiertos', partes,
    'limpieza', case when t_tipo is null then null else jsonb_build_object(
        'tipo', t_tipo, 'inicio', t_inicio, 'fin', t_fin, 'hora_salida', t_hs, 'nota', t_nota,
        'hora_entrada', t_he, 'quien_limpia', t_quien,
        'empezo_a_las', to_char(t_inicio at time zone 'Europe/Madrid', 'HH24:MI'),
        'termino_a_las', to_char(t_fin at time zone 'Europe/Madrid', 'HH24:MI'),
        'activado', (t_act is not null), 'activado_a_las', to_char(t_act at time zone 'Europe/Madrid', 'HH24:MI'), 'activado_por', t_actpor,
        'sucio_avisado', sucio) end,
    'estado', case
      when bloqueo is not null and not ocupado_noche then 'bloqueado'
      when sucio is not null then 'sucio'
      when t_tipo = 'activar' and (t_act is not null or t_fin is not null) then 'listo_para_entrar'
      when t_tipo = 'activar' then 'por_activar'
      when t_tipo = 'salida-entrada' and t_fin is not null then 'listo_para_entrar'
      when t_tipo is not null and t_fin is not null then 'limpio'
      when t_tipo is not null and t_inicio is not null then 'limpiando'
      when sale and t_tipo is not null then 'por_limpiar'
      when ocupado_noche and not llega then 'ocupado'
      when llega then 'listo_para_entrar'
      else 'libre' end
  ) from e
$f$;
