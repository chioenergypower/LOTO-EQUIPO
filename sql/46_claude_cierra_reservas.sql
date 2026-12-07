-- 46 · Claude recepción cierra reservas por la puerta de ICNEA (Chio 07/12/2026)
-- «Claude debería de cerrar la reserva desde la API de ICNEA, porque para eso la tenemos».
-- Claude NO escribe directamente en ICNEA: deja la reserva en privado.rec_reservas, igual que el botón
-- «✅ Cerrar reserva» de la app de Recepción, y el programa que ya está en real (rec-reserva-icnea, cada minuto)
-- la crea en ICNEA (Agencia «Página web», Referencia «Claudia»), apunta el pago y la cancela si no paga (72 h + 8 h).
-- Acciones nuevas de privado.icnea_claude:
--   cerrar_reserva {apartamento, llegada, salida, adultos, ninos?, bebes?, nombre, apellidos?, email, telefono, precio_total, idioma?, canal?, notas?}
--   pago_recibido  {id, nota?}   → para la alarma de 72 h y el programa apunta PAGO SANTANDER en ICNEA
--   estado_reserva {id}          → estado, nº de ICNEA, error
-- Deshacer: drop function privado.claude_cerrar_reserva(jsonb), privado.claude_pago_recibido(bigint,text),
--           privado.claude_estado_reserva(bigint); y volver a crear privado.icnea_claude desde la copia
--           guardada en privado.reglas_proyecto clave 'COPIA-ICNEA-CLAUDE-ANTES-46'.

create or replace function privado.claude_cerrar_reserva(p jsonb)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
declare nid bigint; d1 date := (p->>'llegada')::date; d2 date := (p->>'salida')::date;
  idi text := lower(trim(coalesce(p->>'idioma', ''))); a apartamentos; plazas int;
begin
  select * into a from apartamentos where lower(id) = lower(trim(coalesce(p->>'apartamento', '')));
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no conozco ese piso: ' || left(coalesce(p->>'apartamento', ''), 40)); end if;
  if a.icnea is null then
    return jsonb_build_object('ok', false, 'motivo', a.id || ' no está en ICNEA (o es un piso que no se reserva): no se puede cerrar por aquí.');
  end if;
  if idi !~ '^[a-z]{2}$' then idi := 'es'; end if;
  if coalesce(p->>'email', '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then return jsonb_build_object('ok', false, 'motivo', 'falta un email válido'); end if;
  if coalesce(p->>'nombre', '') = '' or coalesce(p->>'telefono', '') = '' then return jsonb_build_object('ok', false, 'motivo', 'faltan nombre o teléfono'); end if;
  if d1 is null or d2 is null or d2 <= d1 then return jsonb_build_object('ok', false, 'motivo', 'fechas no válidas'); end if;
  if d1 < (now() at time zone 'Europe/Madrid')::date then return jsonb_build_object('ok', false, 'motivo', 'la llegada ya ha pasado'); end if;
  if coalesce((p->>'precio_total')::numeric, 0) <= 0 then return jsonb_build_object('ok', false, 'motivo', 'falta el precio total'); end if;
  select coalesce(f.plazas_junta, 0) + case when a.propio then 1 else 0 end into plazas from apartamentos_ficha f where f.id = a.id;
  if plazas is not null and plazas < coalesce((p->>'adultos')::int, 1) + coalesce((p->>'ninos')::int, 0) then
    return jsonb_build_object('ok', false, 'motivo', 'supera las plazas del piso (' || plazas || ')');
  end if;
  if exists (select 1 from estancias s where s.apartamento = a.id and s.llegada < d2 and s.salida > d1)
     or exists (select 1 from bloqueos b where b.apartamento = a.id and b.desde < d2 and b.hasta >= d1)
     or exists (select 1 from privado.rec_reservas r where r.apartamento = a.id and r.estado in ('pendiente', 'creando', 'creada') and r.llegada < d2 and r.salida > d1) then
    return jsonb_build_object('ok', false, 'motivo', 'no disponible: ' || a.id || ' tiene reserva o cierre en esas fechas');
  end if;
  insert into privado.rec_reservas(creado_por, apartamento, llegada, salida, adultos, ninos, bebes, nombre, apellidos, email, telefono, precio_total, canal, notas, idioma)
  values ('Claude', a.id, d1, d2, coalesce((p->>'adultos')::int, 1), coalesce((p->>'ninos')::int, 0), coalesce((p->>'bebes')::int, 0),
          p->>'nombre', p->>'apellidos', p->>'email', p->>'telefono', (p->>'precio_total')::numeric, coalesce(p->>'canal', 'WhatsApp'), p->>'notas', idi)
  returning id into nid;
  insert into bloqueos(apartamento, desde, hasta, motivo, tipo) values (a.id, d1, d2 - 1, 'Reserva recepción #' || nid || ' (pendiente ICNEA)', 'recepcion');
  if coalesce(p->>'nombre', '') not ilike 'PRUEBA%' then
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', a.id,
      '🆕 Claude ha cerrado una reserva directa (#' || nid || ') · ' || a.id || ' ' || to_char(d1, 'DD/MM') || ' → ' || to_char(d2, 'DD/MM/YYYY')
      || ' · total ' || (p->>'precio_total') || ' €. El programa la crea en ICNEA en 1-2 minutos. No la creéis a mano.', false);
  end if;
  return jsonb_build_object('ok', true, 'id', nid,
    'que_pasa_ahora', 'En 1-2 minutos el programa la crea en ICNEA (Agencia «Página web», Referencia «Claudia»). Consulta estado_reserva {id} para ver el nº de ICNEA.',
    'tu_parte', 'Envía tú al cliente la confirmación y los datos de pago (transferencia Santander, R-29.11-PAGO-SOLO-CON-CAPTURA). La alarma de 72 h corre sola. Cuando llegue la captura del ingreso: pago_recibido {id}. NO crees ni pagues nada a mano en ICNEA.');
end $$;

create or replace function privado.claude_pago_recibido(p_id bigint, p_nota text default null)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
declare r privado.rec_reservas; marca text; cab text; prueba boolean;
begin
  select * into r from privado.rec_reservas where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no existe la reserva de recepción #' || p_id); end if;
  if r.estado in ('pago avisado', 'pagando', 'pagada') then return jsonb_build_object('ok', true, 'ya', true, 'estado', r.estado); end if;
  if r.estado = 'cancelar' then update privado.rec_reservas set estado = 'creada' where id = r.id; r.estado := 'creada'; end if;
  if r.estado not in ('pendiente', 'creando', 'creada') or coalesce(r.error, '') like 'CODE PAGO%' then
    return jsonb_build_object('ok', false, 'motivo', 'no se puede: la reserva está «' || r.estado || '»' || coalesce(' (' || left(r.error, 120) || ')', ''));
  end if;
  marca := '💶 COMPROBANTE RECIBIDO · reserva de recepción #' || r.id || ' · ';
  prueba := r.nombre ilike 'PRUEBA%';
  cab := r.apartamento || ' ' || to_char(r.llegada, 'DD/MM') || ' → ' || to_char(r.salida, 'DD/MM/YYYY') || ' · total ' || r.precio_total || ' €';
  if not exists (select 1 from rec_notas where tipo = 'pago72' and texto like marca || '%') then
    insert into rec_notas(de, para, apartamento, texto, importante, tipo, hecho, hecho_por) values ('Claude', 'Claude', r.apartamento,
      marca || cab || ': Claude ha recibido la captura del ingreso' || coalesce(' (' || left(p_nota, 200) || ')', '') || '. Alarma de 72 h PARADA. El pago lo apunta el programa en ICNEA.',
      false, 'pago72', now(), 'Claude');
  end if;
  if r.estado = 'creada' and r.icnea_id is not null then
    update privado.rec_reservas set estado = case when coalesce(r.error, '') like 'CODE CANCELAR: en ICNEA figura un pago%' then 'pagada' else 'pago avisado' end, error = null where id = r.id;
  end if;
  insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
    case when prueba then '🧪 PRUEBA (no es un cliente real; no hagáis nada). ' else '' end ||
    '💶 Reserva de recepción #' || r.id || ' · ' || cab || ': PAGADA (Claude tiene la captura del ingreso). El programa apunta el pago en ICNEA.', false);
  return jsonb_build_object('ok', true, 'estado', case when r.estado = 'creada' and r.icnea_id is not null then 'pago avisado' else r.estado end,
    'que_pasa_ahora', 'La alarma de pago queda parada. Si ya estaba creada en ICNEA, el programa apunta PAGO SANTANDER en 1-2 minutos; si no, lo hará en cuanto la cree.');
end $$;

create or replace function privado.claude_estado_reserva(p_id bigint)
returns jsonb language sql security definer set search_path = public, privado as $$
  select coalesce((select jsonb_build_object('ok', true, 'id', r.id, 'apartamento', r.apartamento, 'llegada', r.llegada, 'salida', r.salida,
            'precio_total', r.precio_total, 'estado', r.estado, 'icnea', r.icnea_id, 'creado_por', r.creado_por, 'aviso', r.error)
          from privado.rec_reservas r where r.id = p_id),
         jsonb_build_object('ok', false, 'motivo', 'no existe la reserva de recepción #' || p_id));
$$;

revoke all on function privado.claude_cerrar_reserva(jsonb), privado.claude_pago_recibido(bigint, text), privado.claude_estado_reserva(bigint) from public, anon, authenticated;

-- La puerta privado.icnea_claude: se guarda una copia y se añaden las tres acciones (parche sobre su definición actual)
insert into privado.reglas_proyecto(clave, titulo, contenido, origen, fecha, actualizado)
values ('COPIA-ICNEA-CLAUDE-ANTES-46', 'Copia de privado.icnea_claude antes del SQL 46 (para deshacer)',
        pg_get_functiondef('privado.icnea_claude(text,jsonb)'::regprocedure), 'code', current_date, now())
on conflict (clave) do nothing;

do $do$
declare d text := pg_get_functiondef('privado.icnea_claude(text,jsonb)'::regprocedure); n text;
begin
  n := replace(d,
$a$  select jsonb_object_agg('3105' || a.icnea, a.id) into v_pisos from apartamentos a where a.icnea is not null;$a$,
$b$  -- 2 bis) Reservas directas (SQL 46, Chio 07/12): Claude las cierra y el programa rec-reserva-icnea las crea en ICNEA
  if v_accion in ('cerrar_reserva', 'pago_recibido', 'estado_reserva') then
    v_res := case v_accion
      when 'cerrar_reserva' then privado.claude_cerrar_reserva(p_params)
      when 'pago_recibido' then privado.claude_pago_recibido(nullif(regexp_replace(coalesce(p_params->>'id', ''), '\D', '', 'g'), '')::bigint, p_params->>'nota')
      else privado.claude_estado_reserva(nullif(regexp_replace(coalesce(p_params->>'id', ''), '\D', '', 'g'), '')::bigint) end;
    insert into privado.icnea_claude_log(accion, reserva, apartamento, ok, llamadas, ms, resultado)
    values (v_accion, v_res->>'id', coalesce(v_res->>'apartamento', p_params->>'apartamento'), coalesce((v_res->>'ok')::boolean, false), 0,
            (extract(epoch from clock_timestamp() - v_t) * 1000)::int, case when coalesce((v_res->>'ok')::boolean, false) then 'ok' else left(coalesce(v_res->>'motivo', 'error'), 120) end);
    return v_res;
  end if;

  select jsonb_object_agg('3105' || a.icnea, a.id) into v_pisos from apartamentos a where a.icnea is not null;$b$);
  n := replace(n, $a$Esta puerta no cancela, no toca pagos ni precios, no crea reservas, no cambia de piso, no desbloquea y no marca no-show. Eso lo hace Chio en ICNEA (o lo pide a Code).$a$,
                  $b$Esta puerta no cancela, no toca precios, no cambia de piso, no desbloquea y no marca no-show. Para cerrar una reserva directa usa cerrar_reserva; para un pago recibido, pago_recibido {id}: el programa las crea y apunta el pago en ICNEA.$b$);
  n := replace(n, $a$'obs_reserva {numero, texto}', 'hora_llegada {numero, hora}', 'hora_salida {numero, hora}'));$a$,
                  $b$'obs_reserva {numero, texto}', 'hora_llegada {numero, hora}', 'hora_salida {numero, hora}',
                                    'cerrar_reserva {apartamento, llegada, salida, adultos, ninos?, bebes?, nombre, apellidos?, email, telefono, precio_total, idioma?, canal?, notas?}',
                                    'pago_recibido {id, nota?}', 'estado_reserva {id}'));$b$);
  if n = d or position('2 bis)' in n) = 0 or position('pago_recibido {id, nota?}' in n) = 0 or position('usa cerrar_reserva' in n) = 0 then
    raise exception 'el parche no encaja con la función actual';
  end if;
  execute n;
end $do$;
