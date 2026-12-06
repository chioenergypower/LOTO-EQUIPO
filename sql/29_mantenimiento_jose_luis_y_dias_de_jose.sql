-- 29 · Mantenimiento: José Luis ve lo mismo que José, días de José y «esto es para José»
-- APLICADO el 06/12/2026 (migración mantenimiento_jose_luis_y_dias_de_jose_20261206).
-- Pedido de Chio (06/12/2026, noche). Solo FUNCIONES y una fila nueva en «ajustes»: ninguna tabla ni columna.
--
--   · José Luis, al pulsar «Voy», ve cómo entrar en ese piso (cajetín, código, portal), igual que José en su app.
--   · Su pestaña «🔧 Mant.» recibe también las estancias y los cierres de los pisos con partes, para pintar
--     LIBRE / CON HORARIO (11:00 a 17:00) / OCUPADO, como la app de mantenimiento. Sin datos de huéspedes.
--   · A José (mantenimiento) ya no se le avisa de cada urgente. Sus días disponibles se guardan en
--     ajustes.mant_jose_dias (los pone Claude recepción cada lunes). Ese día el parte urgente es suyo;
--     si en 15 min no lo empieza, se avisa a José Luis. El resto de días, José Luis, como hasta ahora.
--   · Botón nuevo de José Luis «No lo puedo hacer yo»: el parte pasa a José y recepción recibe el aviso.

insert into ajustes(clave, valor) select 'mant_jose_dias', '[]'::jsonb
 where not exists (select 1 from ajustes where clave = 'mant_jose_dias');

create or replace function privado.mant_jose_trabaja(p_fecha date)
 returns boolean language sql stable security definer set search_path to 'public'
as $function$
  select exists (select 1 from ajustes a
     cross join lateral jsonb_array_elements_text(case when jsonb_typeof(a.valor) = 'array' then a.valor else '[]'::jsonb end) d(x)
     where a.clave = 'mant_jose_dias' and d.x = to_char(p_fecha, 'YYYY-MM-DD'))
$function$;

create or replace function privado.mant_tecnico_dia(p_fecha date)
 returns text language sql stable security definer set search_path to 'public'
as $function$
  select case when privado.mant_jose_trabaja(p_fecha)
              then coalesce((select case when count(*) = 1 then min(id) end from equipo where rol = 'mantenimiento' and activo),
                            privado._aj('partes_urgentes_tecnico', 'jose_luis'))
              else privado._aj('partes_urgentes_tecnico', 'jose_luis') end
$function$;

-- Claude recepción: select privado.mant_jose_dias_poner(array['2026-12-12','2026-12-13']::date[]);  (sustituye la lista entera)
create or replace function privado.mant_jose_dias_poner(p_dias date[])
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare v jsonb;
begin
  select coalesce(jsonb_agg(to_char(q.d, 'YYYY-MM-DD') order by q.d), '[]'::jsonb) into v
    from (select distinct d from unnest(coalesce(p_dias, '{}'::date[])) d where d >= _hoy()) q;
  update ajustes set valor = v where clave = 'mant_jose_dias';
  if not found then insert into ajustes(clave, valor) values ('mant_jose_dias', v); end if;
  return v;
end $function$;

revoke all on function privado.mant_jose_trabaja(date), privado.mant_tecnico_dia(date), privado.mant_jose_dias_poner(date[]) from public, anon, authenticated;

create or replace function public.mant_partes(p_k text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare yo equipo; h date := _hoy(); base text := privado._aj('partes_urgentes_tecnico', 'jose_luis');
begin
  yo := _quien(p_k);
  if privado._aj('partes_urgentes_activo', 'false') <> 'true' or yo.id <> base then
    return jsonb_build_object('activo', false);
  end if;
  return jsonb_build_object('activo', true, 'hoy', h, 'ahora', now(),
    'apartamentos', (select coalesce(jsonb_agg(a.id order by a.id), '[]') from apartamentos a),
    'jose', (select min(e.nombre) from equipo e where e.rol = 'mantenimiento' and e.activo),
    'jose_hoy', privado.mant_tecnico_dia(h) <> base,
    'jose_dias', (select coalesce(jsonb_agg(d.x order by d.x), '[]') from ajustes a
        cross join lateral jsonb_array_elements_text(case when jsonb_typeof(a.valor) = 'array' then a.valor else '[]'::jsonb end) d(x)
        where a.clave = 'mant_jose_dias' and d.x >= to_char(h, 'YYYY-MM-DD')),
    'limpieza_hoy', (select count(*) from tareas_limpieza t where t.fecha = h and yo.id = any(t.personas) and t.origen is distinct from 'prueba'),
    -- Cómo entrar: SOLO en los pisos donde él ha pulsado «Voy» (parte suyo en curso).
    'pisos', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'edificio', a.edificio, 'planta', a.planta, 'puerta', a.puerta, 'parking', a.parking,
          'cajetin', case when v.mio then a.cajetin end, 'codigo', case when v.mio then a.codigo end,
          'acceso', case when v.mio then a.acceso end, 'acceso_edificio', case when v.mio then e.acceso end) order by a.id)
        from apartamentos a left join edificios e on e.id = a.edificio
        join lateral (select coalesce(bool_or(p.asignado = yo.id and p.estado = 'en_curso'), false) as mio, count(*) as n
                        from partes p where p.apartamento = a.id and p.estado <> 'terminado') v on v.n > 0), '[]'),
    'estancias', (select coalesce(jsonb_agg(jsonb_build_object('apartamento', s.apartamento, 'llegada', s.llegada, 'salida', s.salida,
          'hora_entrada', coalesce(s.hora_entrada, (select t.hora_entrada from tareas_limpieza t
             where t.apartamento = s.apartamento and t.fecha = s.llegada and t.hora_entrada is not null limit 1))) order by s.apartamento, s.llegada), '[]')
        from estancias s where s.salida >= h - 1 and s.llegada <= h + 8
         and exists (select 1 from partes p where p.apartamento = s.apartamento and p.estado <> 'terminado')),
    'bloqueos', (select coalesce(jsonb_agg(jsonb_build_object('apartamento', b.apartamento, 'desde', b.desde, 'hasta', b.hasta, 'motivo', b.motivo)), '[]')
        from bloqueos b where b.hasta >= h and b.desde <= h + 8
         and exists (select 1 from partes p where p.apartamento = b.apartamento and p.estado <> 'terminado')),
    'partes', coalesce((select jsonb_agg(x.j order by x.urg desc, x.creado) from (
      select p.urgente as urg, p.creado, jsonb_build_object(
        'id', p.id, 'apartamento', p.apartamento, 'descripcion', p.descripcion, 'urgente', p.urgente, 'creado', p.creado,
        'estado', p.estado, 'mio', p.asignado = yo.id, 'en_curso', coalesce(p.asignado = yo.id and p.estado = 'en_curso', false),
        'otro', (select q.nombre from equipo q where q.id = p.asignado and p.asignado <> yo.id and p.estado = 'en_curso'),
        'reporta', p.reporta, 'inicio', p.inicio,
        'nfotos', (select count(*) from partes_fotos f where f.parte_id = p.id),
        'ocupado', exists (select 1 from estancias s where s.apartamento = p.apartamento and s.llegada < h and s.salida > h),
        'entra', case when exists (select 1 from estancias s where s.apartamento = p.apartamento and s.llegada = h) then 'hoy'
                      when exists (select 1 from estancias s where s.apartamento = p.apartamento and s.llegada = h + 1) then 'mañana' end,
        'edificio', a.edificio, 'planta', a.planta, 'puerta', a.puerta,
        'compra', (select string_agg(m.concepto, ' · ' order by m.id) from partes_materiales m where m.parte_id = p.id and m.concepto like '🛒%'),
        'aviso', (select max(v.ts) from privado.partes_avisos v where v.parte_id = p.id and v.tipo = 'aviso' and v.persona = yo.id),
        'respuesta', (select v.tipo from privado.partes_avisos v where v.parte_id = p.id and v.tipo in ('voy','no_puedo') and v.persona = yo.id order by v.ts desc, v.id desc limit 1),
        'para_jose', coalesce((select (v.detalle ->> 'para_jose') = 'true' from privado.partes_avisos v
                                where v.parte_id = p.id and v.tipo in ('voy','no_puedo') and v.persona = yo.id order by v.ts desc, v.id desc limit 1), false)
      ) as j
      from partes p left join apartamentos a on a.id = p.apartamento
      where p.estado <> 'terminado') x), '[]'));
end $function$;

create or replace function public.mant_responder(p_k text, p_id bigint, p_accion text, p_texto text default null::text)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare yo equipo; p partes; piso text; d text; tar numeric; arr jsonb; obrero text; onom text; hecho numeric;
        t text := nullif(left(trim(coalesce(p_texto, '')), 600), '');
begin
  yo := _quien(p_k);
  if privado._aj('partes_urgentes_activo', 'false') <> 'true' or yo.id <> privado._aj('partes_urgentes_tecnico', 'jose_luis') then raise exception 'no_permitido'; end if;
  select * into p from partes where id = p_id and estado <> 'terminado' for update;
  if not found then raise exception 'parte_no_existe'; end if;
  piso := upper(coalesce(nullif(p.apartamento, ''), 'SIN PISO'));
  d := left(trim(p.descripcion), 120);
  arr := case when jsonb_typeof(p.notas) = 'array' then p.notas else '[]'::jsonb end;
  -- Tarifa del técnico: ajuste partes_urgentes_tarifa; si no existe, la de limpieza (Chio: 9 €/h, como su limpieza).
  tar := coalesce(nullif(privado._aj('partes_urgentes_tarifa', ''), '')::numeric, (select (valor #>> '{}')::numeric from ajustes where clave = 'tarifa_limpieza'), 9);
  if p_accion = 'voy' then
    perform _parte_parar(q.id) from partes q where q.inicio is not null
      and ((q.id = p_id and q.asignado is distinct from yo.id) or (q.id <> p_id and q.asignado = yo.id));
    update partes q set asignado = yo.id, estado = 'en_curso', inicio = coalesce(case when q.asignado = yo.id then q.inicio end, now()),
           tarifa = case when coalesce(q.minutos, 0) = 0 then tar else coalesce(q.tarifa, tar) end
     where q.id = p_id;
    insert into privado.partes_avisos(parte_id, tipo, persona) values (p_id, 'voy', yo.id);
    insert into mensajes(de, para, apartamento, texto) values ('sistema', 'recepcion', p.apartamento, piso || ': 👍 ' || yo.nombre || ' va al parte ' || p_id || ' (' || d || ').');
  elsif p_accion = 'no_puedo' then
    if p.asignado = yo.id and p.estado = 'en_curso' then
      perform _parte_parar(p_id);
      update partes set estado = 'asignado' where id = p_id;
    end if;
    insert into privado.partes_avisos(parte_id, tipo, persona) values (p_id, 'no_puedo', yo.id);
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', p.apartamento,
      piso || ': ❌ ' || yo.nombre || ' NO puede ir ahora al parte ' || p_id || ' (' || d || ').' || case when p.urgente then ' Es urgente: hay que avisar a Chio.' else '' end, p.urgente);
  elsif p_accion = 'para_jose' then
    -- José Luis no puede hacerlo: pasa a mantenimiento (José) y recepción le pregunta qué día puede venir.
    select case when count(*) = 1 then min(id) end into obrero from equipo where rol = 'mantenimiento' and activo;
    select nombre into onom from equipo where id = obrero;
    if p.asignado = yo.id and p.inicio is not null then perform _parte_parar(p_id); end if;
    select coalesce(minutos, 0) into hecho from partes where id = p_id;
    update partes q set asignado = obrero, estado = case when obrero is null then 'pendiente' else 'asignado' end,
           tarifa = case when hecho = 0 then null else q.tarifa end,
           notas = arr || jsonb_build_object('ts', now(), 'por', yo.nombre, 'texto',
                     '🙅 No lo puedo hacer yo' || coalesce(': ' || t, '') || '. Para ' || coalesce(onom, 'mantenimiento') || '.'
                     || case when hecho > 0 then ' (' || yo.nombre || ' ha estado ' || round(hecho) || ' min).' else '' end)
     where q.id = p_id;
    insert into privado.partes_avisos(parte_id, tipo, persona, detalle) values (p_id, 'no_puedo', yo.id, jsonb_build_object('para_jose', true, 'motivo', t));
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', p.apartamento,
      piso || ': 🙅 ' || yo.nombre || ' no puede hacer el parte ' || p_id || ' (' || d || ').' || coalesce(' Motivo: ' || t || '.', '')
      || ' Hay que pedírselo a ' || coalesce(onom, 'mantenimiento') || ' y preguntarle qué día puede venir.'
      || case when p.urgente then ' Es URGENTE: avisar a Chio.' else '' end, true);
  elsif p_accion = 'arreglado' then
    perform _parte_parar(p_id);
    update partes q set estado = 'terminado', cerrado = now(), asignado = yo.id, tarifa = coalesce(q.tarifa, tar),
           cargo_propietario = coalesce((select a.cobrar_mantenimiento from apartamentos a where a.id = q.apartamento), true),
           notas = arr || jsonb_build_object('ts', now(), 'por', yo.nombre, 'texto', 'Hecho: ' || coalesce(t, 'arreglado'))
     where q.id = p_id;
    perform _parte_recalc(p_id);
    insert into privado.partes_avisos(parte_id, tipo, persona) values (p_id, 'arreglado', yo.id);
    insert into mensajes(de, para, apartamento, texto) values ('sistema', 'recepcion', p.apartamento,
      piso || ': ✅ ' || yo.nombre || ' ha arreglado el parte ' || p_id || ' (' || d || ').' || coalesce(' Nota: ' || t, ''));
  elsif p_accion = 'comprar' then
    if t is null then raise exception 'falta_texto'; end if;
    insert into partes_materiales(parte_id, concepto, precio, por) values (p_id, '🛒 COMPRAR: ' || left(t, 300), 0, yo.nombre);
    perform _parte_recalc(p_id);
    update partes set notas = arr || jsonb_build_object('ts', now(), 'por', yo.nombre, 'texto', '🛒 Hay que comprar: ' || t) where id = p_id;
    insert into privado.partes_avisos(parte_id, tipo, persona, detalle) values (p_id, 'compra', yo.id, jsonb_build_object('texto', t));
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', p.apartamento,
      piso || ': 🛒 Hay que COMPRAR para el parte ' || p_id || ' (' || d || '): ' || t || ' · Lo pide ' || yo.nombre || '. La compra la hace Chio.', true);
  else
    raise exception 'accion_no_valida';
  end if;
  return jsonb_build_object('ok', true);
end $function$;

-- Aviso de parte urgente: al técnico del día (José en sus días; José Luis el resto).
create or replace function privado.partes_aviso_urgente()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare tec text; base text; nom text; bnom text; txt text;
begin
  if privado._aj('partes_urgentes_activo', 'false') <> 'true' then return new; end if;
  if not coalesce(new.urgente, false) or new.estado = 'terminado' then return new; end if;
  if tg_op = 'UPDATE' and coalesce(old.urgente, false) then return new; end if;
  if exists (select 1 from privado.partes_avisos a where a.parte_id = new.id and a.tipo = 'aviso') then return new; end if;
  base := privado._aj('partes_urgentes_tecnico', 'jose_luis');
  select nombre into bnom from equipo where id = base and activo;
  tec := privado.mant_tecnico_dia(_hoy());
  select nombre into nom from equipo where id = tec and activo;
  if nom is null then tec := base; nom := bnom; end if;
  if nom is null then return new; end if;
  insert into privado.partes_avisos(parte_id, tipo, persona) values (new.id, 'aviso', tec);
  txt := upper(coalesce(nullif(new.apartamento, ''), 'SIN PISO')) || ': 🔴 PARTE URGENTE (parte ' || new.id || '). ' || left(trim(new.descripcion), 300);
  if tec = base then
    if new.reporta is distinct from nom then
      insert into mensajes(de, para, apartamento, texto, urgente)
      values ('sistema', tec, new.apartamento, txt || ' · Abre «🔧 Mantenimiento» y pulsa «Voy» o «No puedo ahora».', true);
    end if;
    insert into mensajes(de, para, apartamento, texto, urgente)
    values ('sistema', 'recepcion', new.apartamento, txt || ' · Avisado ' || nom || ' en su app. Si en '
            || privado._aj('partes_urgentes_min', '15') || ' min no contesta, llega otro aviso.', true);
  else
    insert into mensajes(de, para, apartamento, texto, urgente)
    values ('sistema', 'recepcion', new.apartamento, txt || ' · Hoy trabaja ' || nom || ' (mantenimiento): el parte es suyo. Hay que avisarle por WhatsApp. Si en '
            || privado._aj('partes_urgentes_min', '15') || ' min no lo empieza, se avisa a ' || coalesce(bnom, 'José Luis') || ' y llega otro aviso.', true);
  end if;
  return new;
end $function$;

-- Reloj de cada minuto: sin respuesta. Si el parte era de José, se avisa entonces a José Luis.
create or replace function privado.partes_urgentes_reloj()
 returns integer language plpgsql security definer set search_path to 'public'
as $function$
declare r record; c int := 0; base text; bnom text; per text; pnom text; piso text;
begin
  if privado._aj('partes_urgentes_activo', 'false') <> 'true' then return 0; end if;
  base := privado._aj('partes_urgentes_tecnico', 'jose_luis');
  select nombre into bnom from equipo where id = base and activo;
  for r in select * from privado.partes_urgentes_sin_respuesta s where not s.escalado loop
    per := null;
    select v.persona into per from privado.partes_avisos v where v.parte_id = r.id and v.tipo = 'aviso' order by v.ts desc, v.id desc limit 1;
    per := coalesce(per, base);
    select nombre into pnom from equipo where id = per;
    piso := upper(coalesce(nullif(r.piso, ''), 'SIN PISO'));
    insert into privado.partes_avisos(parte_id, tipo, persona) values (r.id, 'sin_respuesta', per);
    if per <> base and bnom is not null then
      insert into privado.partes_avisos(ts, parte_id, tipo, persona) values (clock_timestamp(), r.id, 'aviso', base);
      insert into mensajes(de, para, apartamento, texto, urgente)
      values ('sistema', base, r.piso, piso || ': 🔴 PARTE URGENTE (parte ' || r.id || '). ' || left(r.descripcion, 300) || ' · Abre «🔧 Mantenimiento» y pulsa «Voy» o «No puedo ahora».', true);
      insert into mensajes(de, para, apartamento, texto, urgente)
      values ('sistema', 'recepcion', r.piso, piso || ': ⏰ ' || r.minutos_sin_respuesta || ' min SIN RESPUESTA de ' || coalesce(pnom, per)
              || ' al parte urgente ' || r.id || ' (' || left(r.descripcion, 150) || '). Se avisa ahora a ' || bnom || ' en su app. Hay que avisar a Chio.', true);
    else
      insert into mensajes(de, para, apartamento, texto, urgente)
      values ('sistema', 'recepcion', r.piso, piso || ': ⏰ ' || r.minutos_sin_respuesta || ' min SIN RESPUESTA de '
              || coalesce(pnom, per) || ' al parte urgente ' || r.id || ' (' || left(r.descripcion, 150) || '). Hay que avisar a Chio.', true);
    end if;
    c := c + 1;
  end loop;
  return c;
end $function$;

-- App de mantenimiento (José): al pulsar EMPEZAR en un parte urgente avisado, cuenta como «Voy».
create or replace function public.parte_empezar(p_k text, p_id bigint)
 returns jsonb language plpgsql security definer set search_path to 'public'
as $function$
declare yo equipo; otro text;
begin
  yo := _quien(p_k); perform _puede_mant(yo);
  if not exists (select 1 from partes where id = p_id and estado <> 'terminado') then raise exception 'parte_no_existe'; end if;
  select apartamento into otro from partes where inicio is not null and id <> p_id and asignado = yo.id limit 1;
  perform _parte_parar(id) from partes where inicio is not null and id <> p_id and asignado = yo.id;
  update partes set estado = 'en_curso', asignado = coalesce(asignado, yo.id),
         inicio = coalesce(inicio, now()),
         tarifa = coalesce(tarifa, (select (valor#>>'{}')::numeric from ajustes where clave = 'tarifa_mantenimiento'), 30)
   where id = p_id;
  if privado._aj('partes_urgentes_activo', 'false') = 'true'
     and exists (select 1 from partes q where q.id = p_id and q.urgente)
     and exists (select 1 from privado.partes_avisos v where v.parte_id = p_id and v.tipo = 'aviso')
     and not exists (select 1 from privado.partes_avisos v where v.parte_id = p_id and v.tipo = 'voy' and v.persona = yo.id) then
    insert into privado.partes_avisos(parte_id, tipo, persona) values (p_id, 'voy', yo.id);
    insert into mensajes(de, para, apartamento, texto)
    select 'sistema', 'recepcion', q.apartamento, upper(coalesce(nullif(q.apartamento, ''), 'SIN PISO')) || ': 👍 ' || yo.nombre
           || ' ha empezado el parte ' || p_id || ' (' || left(trim(q.descripcion), 120) || ').' from partes q where q.id = p_id;
  end if;
  return jsonb_build_object('pausado', otro);
end $function$;

-- Parte nuevo: a mantenimiento (José) solo se le deja el aviso los días que trabaja.
create or replace function public.incidencia_v2(p_k text, p_apartamento text, p_descripcion text, p_urgente boolean)
 returns bigint language plpgsql security definer set search_path to 'public'
as $function$
declare yo equipo; obrero text; nid bigint; txt text; es_urg boolean; act boolean; tec text; tecn text;
begin
  yo := _quien(p_k);
  if length(trim(coalesce(p_descripcion, ''))) = 0 then raise exception 'falta_descripcion'; end if;
  select case when count(*) = 1 then min(id) end into obrero from equipo where rol = 'mantenimiento' and activo;
  insert into partes(apartamento, descripcion, urgente, reporta, asignado, estado)
  values (p_apartamento, left(trim(p_descripcion), 600), coalesce(p_urgente, false), yo.nombre, obrero,
          case when obrero is null then 'pendiente' else 'asignado' end)
  returning id into nid;
  act := privado._aj('partes_urgentes_activo', 'false') = 'true';
  select urgente into es_urg from partes where id = nid;
  if act and es_urg then
    -- Al técnico del día y a la bandeja de recepción los avisa el disparador de «partes». Aquí: Sete y Santi, y José solo si hoy trabaja.
    tec := privado.mant_tecnico_dia(_hoy());
    select nombre into tecn from equipo where id = tec and activo;
    txt := upper(coalesce(nullif(p_apartamento,''),'SIN PISO')) || ': 🔴 AVERÍA URGENTE (parte ' || nid || '). ' || left(trim(p_descripcion), 400) || ' · Avisa: ' || yo.nombre;
    insert into mensajes(de, para, apartamento, texto, urgente)
    select 'sistema', e.id, p_apartamento, txt, true from equipo e
     where e.activo and ((e.rol = 'mantenimiento' and privado.mant_jose_trabaja(_hoy())) or e.id in ('sete','santi'));
    if yo.id is distinct from tec then
      insert into mensajes(de, para, apartamento, texto) values ('recepcion', yo.id, p_apartamento,
        'Aviso urgente recibido ✅. Ya hemos avisado a ' || coalesce(tecn, 'mantenimiento') || '. Enseguida te digo si va y a qué hora.');
    end if;
  elsif not act and coalesce(p_urgente, false) then
    txt := upper(coalesce(nullif(p_apartamento,''),'SIN PISO')) || ': 🔴 AVERÍA URGENTE (parte ' || nid || '). ' || left(trim(p_descripcion), 400) || ' · Avisa: ' || yo.nombre;
    -- a mantenimiento (José) y a recepción (Sete y Santi) y a la bandeja de Recepción/Claude
    insert into mensajes(de, para, apartamento, texto, urgente)
    select 'sistema', e.id, p_apartamento, txt, true from equipo e where e.activo and (e.rol = 'mantenimiento' or e.id in ('sete','santi'));
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', p_apartamento, txt || ' → CONFIRMAR con José si va y contestar a ' || yo.nombre, true);
    -- respuesta inmediata a quien avisa (no urgente: no tapa la pantalla)
    insert into mensajes(de, para, apartamento, texto) values ('recepcion', yo.id, p_apartamento,
      'Aviso urgente recibido ✅. Ya hemos avisado a José (mantenimiento). Enseguida te digo si va y a qué hora.');
  end if;
  return nid;
end $function$;

notify pgrst, 'reload schema';
