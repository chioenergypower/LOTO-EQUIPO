-- 33 · Puerta de ICNEA para Claude recepción · 06/12/2026 (OK de Chio: paso 1 leer, paso 2 escribir observaciones y horas)
-- Aplicada en producción con las migraciones icnea_claude_puerta_* e icnea_claude_escritura_real_y_avisos_20261206.
--
-- Qué añade: la extensión gratuita «http» (para llamar a la función desde SQL y esperar la respuesta),
--            la tabla de registro privado.icnea_claude_log, tres filas de ajustes y la función privado.icnea_claude.
-- La función de Supabase «icnea-claude» (código en loto-ia/infra/icnea-claude) es quien habla con ICNEA.
-- En este archivo el número de cuenta de ICNEA va sustituido por <CUENTA>; el de verdad solo está en la base.
-- Uso:  select privado.icnea_claude('reserva', '{"numero":"<número de ICNEA>"}');
--
-- Lo que NO hace, ni con permiso: cancelar, pagos, precios, crear reservas, cambiar de piso, desbloquear, no-show.
-- Probado en el piso Loto: la observación de LIMPIEZA no se puede escribir por la API; la observación de la RESERVA
-- la ve el cliente en su Guest App; la API nunca devuelve el correo ni el teléfono (y al escribir no se borran).

create extension if not exists http with schema extensions;

create table if not exists privado.icnea_claude_log (
  id bigint generated always as identity primary key,
  creado timestamptz not null default now(),
  accion text not null,
  reserva text,          -- huella de la reserva (nunca el número)
  apartamento text,
  ok boolean,
  llamadas integer,      -- llamadas hechas a ICNEA
  ms integer,
  resultado text
);
alter table privado.icnea_claude_log enable row level security;
create index if not exists icnea_claude_log_creado on privado.icnea_claude_log(creado);

-- «prueba» = solo deja escribir en la reserva de prueba del piso Loto · «real» = en cualquier reserva viva
insert into ajustes(clave, valor) values ('icnea_claude_escritura', '"real"'::jsonb) on conflict (clave) do nothing;
-- Datos de cabecera que se reenvían tal cual al escribir (si falta el idioma, ICNEA lo pone en inglés)
insert into ajustes(clave, valor) values ('icnea_claude_reenviar', '["customer_language"]'::jsonb) on conflict (clave) do nothing;

create or replace function privado.icnea_claude(p_accion text, p_params jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado', 'extensions' as $function$
declare
  prohibidas constant text[] := array['cancelar', 'cancelar_reserva', 'pago', 'pagos', 'pago_anadir', 'pago_borrar', 'anadir_pago', 'borrar_pago',
                                      'precio', 'precios', 'cambiar_precio', 'crear', 'crear_reserva', 'cambiar_piso', 'desbloquear', 'no_show', 'noshow'];
  v_accion text := lower(trim(coalesce(p_accion, '')));
  v_t timestamptz := clock_timestamp();
  v_pisos jsonb; v_cuerpo jsonb; v_res jsonb; v_extra jsonb := '{}'; r record;
  v_desde date; v_hasta date; v_apto text; v_l text; v_n int; v_ll int; v_ts timestamptz;
  v_hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  -- 1) Límite de llamadas (para no saturar ICNEA)
  select count(*), coalesce(sum(llamadas), 0) into v_n, v_ll from privado.icnea_claude_log where creado > now() - interval '5 minutes';
  if v_n >= 60 or v_ll >= 900 then
    return jsonb_build_object('ok', false, 'motivo', 'demasiadas consultas a ICNEA en 5 minutos: espera un poco y repite');
  end if;

  -- 2) Lo prohibido se rechaza y queda apuntado. No está programado: no hay «ok» que lo abra.
  if v_accion = any(prohibidas) then
    insert into privado.icnea_claude_log(accion, ok, llamadas, ms, resultado) values (left(v_accion, 40), false, 0, 0, 'prohibida');
    return jsonb_build_object('ok', false, 'prohibida', true,
      'motivo', 'Esta puerta no cancela, no toca pagos ni precios, no crea reservas, no cambia de piso, no desbloquea y no marca no-show. Eso lo hace Chio en ICNEA (o lo pide a Code).');
  end if;

  select jsonb_object_agg('<CUENTA>' || a.icnea, a.id) into v_pisos from apartamentos a where a.icnea is not null;

  -- 3) Lo que se contesta desde la base, sin llamar a ICNEA
  if v_accion = 'limpiezas' then
    v_desde := coalesce((p_params->>'desde')::date, v_hoy);
    v_hasta := least(coalesce((p_params->>'hasta')::date, v_desde + 1), v_desde + 31);
    select jsonb_agg(to_jsonb(q) order by q.fecha, q.apartamento) into v_res from (
      select t.fecha, t.apartamento, t.tipo, t.hora_salida, t.hora_entrada, t.peticiones, t.personas, t.solo_camas, t.camas_hechas,
             t.nota, t.inicio is not null empezada, t.fin is not null terminada, t.activado is not null activado,
             (select s.obs_limpieza from privado.icnea_reservas s where s.apartamento = t.apartamento and s.salida = t.fecha
               and s.desaparecida is null and s.estado !~* 'cancel|anul' order by s.visto_ultimo desc limit 1) obs_limpieza_sale,
             (select e.obs_limpieza from privado.icnea_reservas e where e.apartamento = t.apartamento and e.entrada = t.fecha
               and e.desaparecida is null and e.estado !~* 'cancel|anul' order by e.visto_ultimo desc limit 1) obs_limpieza_entra
      from tareas_limpieza t
      where t.fecha between v_desde and v_hasta and t.origen is distinct from 'prueba'
        and (p_params->>'apartamento' is null or lower(t.apartamento) = lower(p_params->>'apartamento'))) q;
    insert into privado.icnea_claude_log(accion, ok, llamadas, ms, resultado)
    values (v_accion, true, 0, (extract(epoch from clock_timestamp() - v_t) * 1000)::int, 'ok (base)');
    return jsonb_build_object('ok', true, 'origen', 'base (sincronizada con ICNEA cada 3-5 min)', 'desde', v_desde, 'hasta', v_hasta, 'limpiezas', coalesce(v_res, '[]'));
  elsif v_accion in ('mensajes', 'mensaje_huesped') then
    insert into privado.icnea_claude_log(accion, ok, llamadas, ms, resultado) values (v_accion, false, 0, 0, 'no existe en la API');
    return jsonb_build_object('ok', false, 'motivo', 'La API de ICNEA no da ni envía los mensajes de Booking/Airbnb. Pendiente de preguntarlo a ICNEA.');
  end if;

  -- 4) Lo que va a ICNEA: la base elige los pisos y los días; de fuera solo llegan el número, el texto y las fechas
  v_cuerpo := jsonb_build_object('accion', v_accion, 'pisos', v_pisos);
  if v_accion = 'reserva' then
    v_cuerpo := v_cuerpo || jsonb_build_object('numero', regexp_replace(coalesce(p_params->>'numero', ''), '\D', '', 'g'),
                                               'etiquetas', coalesce((p_params->>'etiquetas')::boolean, false));
  elsif v_accion = 'ultimas_reservas' then
    -- «desde» = fecha y hora en que la base las vio por primera vez (por defecto, últimas 24 h); «entran» = día de entrada
    v_ts := coalesce((p_params->>'desde')::timestamptz, now() - interval '24 hours');
    select coalesce(jsonb_agg(jsonb_build_object('l', q.l, 'e', q.e)), '[]'), count(*) into v_res, v_n from (
      select distinct s.icnea_alojamiento::text l, s.entrada e from privado.icnea_reservas s
      where s.desaparecida is null
        and case when p_params ? 'entran' then s.entrada = (p_params->>'entran')::date else s.visto_primero >= v_ts end
      order by 2 limit 60) q;
    v_cuerpo := v_cuerpo || jsonb_build_object('pares', v_res);
    v_extra := jsonb_build_object('segun_la_base', v_n, 'nota', 'La base ve las reservas nuevas con hasta 3 minutos de retraso.');
  elsif v_accion = 'buscar' then
    v_desde := coalesce((p_params->>'desde')::date, v_hoy - 3);
    v_hasta := least(coalesce((p_params->>'hasta')::date, v_hoy + 45), v_desde + 120);
    select coalesce(jsonb_agg(jsonb_build_object('l', q.l, 'e', q.e)), '[]') into v_res from (
      select distinct s.icnea_alojamiento::text l, s.entrada e from privado.icnea_reservas s
      where s.desaparecida is null and s.entrada <= v_hasta and s.salida >= v_desde
      order by 2 limit 160) q;
    v_cuerpo := v_cuerpo || jsonb_build_object('texto', left(coalesce(p_params->>'texto', ''), 80), 'pares', v_res);
    v_extra := jsonb_build_object('buscado_en', 'reservas que están entre el ' || to_char(v_desde, 'DD/MM') || ' y el ' || to_char(v_hasta, 'DD/MM') || ' (se puede cambiar con desde y hasta)');
  elsif v_accion in ('disponibilidad', 'calendario') then
    if p_params ? 'mes' then
      v_desde := ((p_params->>'mes') || '-01')::date; v_hasta := (v_desde + interval '1 month')::date;
    else
      v_desde := (p_params->>'desde')::date; v_hasta := (p_params->>'hasta')::date;
    end if;
    if p_params->>'apartamento' is not null then
      select a.id, '<CUENTA>' || a.icnea into v_apto, v_l from apartamentos a
      where a.icnea is not null and lower(a.id) = lower(trim(p_params->>'apartamento'));
      if v_l is null then return jsonb_build_object('ok', false, 'motivo', 'no conozco ese piso en ICNEA: ' || left(p_params->>'apartamento', 40)); end if;
      v_cuerpo := v_cuerpo || jsonb_build_object('lodgings', jsonb_build_array(v_l));
    elsif v_accion = 'calendario' then
      return jsonb_build_object('ok', false, 'motivo', 'calendario necesita apartamento y mes (o desde y hasta)');
    else
      v_cuerpo := v_cuerpo || jsonb_build_object('lodgings', (select jsonb_agg('<CUENTA>' || a.icnea order by a.id) from apartamentos a where a.icnea is not null and a.id <> 'KOMODIN'));
    end if;
    v_cuerpo := v_cuerpo || jsonb_build_object('desde', v_desde, 'hasta', v_hasta);
    if v_accion = 'calendario' then
      v_extra := jsonb_build_object('reservas', coalesce((select jsonb_agg(jsonb_build_object('entrada', s.entrada, 'salida', s.salida, 'estado', s.estado, 'canal', s.canal,
                                        'personas', coalesce(s.adultos, 0) + coalesce(s.ninos, 0), 'hora_llegada', s.hora_llegada, 'hora_salida', s.hora_salida) order by s.entrada)
                                      from privado.icnea_reservas s where s.apartamento = v_apto and s.desaparecida is null
                                        and s.entrada < v_hasta and s.salida > v_desde), '[]'),
                                    'nota', 'Un día no libre y sin reserva es un cierre (bloqueo).');
    end if;
  elsif v_accion = 'obs_limpieza' then
    insert into privado.icnea_claude_log(accion, ok, llamadas, ms, resultado) values (v_accion, false, 0, 0, 'obs_limpieza no se puede por la API');
    return jsonb_build_object('ok', false, 'motivo', 'ICNEA no deja escribir la observación de LIMPIEZA por la API (probado el 06/12/2026 en el piso Loto: contesta bien y no la guarda). Escríbela a mano en ICNEA o en la tarea de limpieza de la base (tareas_limpieza.nota / peticiones).');
  elsif v_accion = 'prueba_contacto' then
    -- Solo para la reserva de PRUEBA del piso Loto (la función lo vuelve a comprobar)
    v_cuerpo := v_cuerpo || jsonb_build_object('numero', regexp_replace(coalesce(p_params->>'numero', ''), '\D', '', 'g'),
                                               'solo_piso', (select '<CUENTA>' || a.icnea from apartamentos a where a.id = 'Loto'));
  elsif v_accion in ('obs_reserva', 'hora_llegada', 'hora_salida') then
    -- ESCRIBIR (paso 2): un solo campo. En modo «prueba» la función solo deja tocar la reserva de prueba del piso Loto.
    v_cuerpo := v_cuerpo || jsonb_build_object('numero', regexp_replace(coalesce(p_params->>'numero', ''), '\D', '', 'g'),
                                               'texto', left(coalesce(p_params->>'texto', ''), 400), 'hora', p_params->>'hora',
                                               'ensayo', coalesce((p_params->>'ensayo')::boolean, false),
                                               'reenviar', coalesce((select valor from ajustes where clave = 'icnea_claude_reenviar'), '["customer_language"]'::jsonb));
    if coalesce((select valor #>> '{}' from ajustes where clave = 'icnea_claude_escritura'), 'prueba') <> 'real' then
      v_cuerpo := v_cuerpo || jsonb_build_object('solo_piso', (select '<CUENTA>' || a.icnea from apartamentos a where a.id = 'Loto'));
    end if;
  else
    insert into privado.icnea_claude_log(accion, ok, llamadas, ms, resultado) values (left(v_accion, 40), false, 0, 0, 'acción desconocida');
    return jsonb_build_object('ok', false, 'motivo', 'acción desconocida',
      'acciones', jsonb_build_array('reserva {numero}', 'ultimas_reservas {desde | entran}', 'buscar {texto, desde?, hasta?}', 'disponibilidad {desde, hasta, apartamento?}',
                                    'calendario {apartamento, mes | desde+hasta}', 'limpiezas {desde?, hasta?, apartamento?}',
                                    'obs_reserva {numero, texto}', 'hora_llegada {numero, hora}', 'hora_salida {numero, hora}'));
  end if;

  if v_accion = 'obs_reserva' then
    v_extra := v_extra || jsonb_build_object('ojo', 'El cliente VE este texto en su Guest App (apartado «Observaciones») y puede cambiarlo. No escribas ahí notas internas.');
  elsif v_accion = 'reserva' then
    v_extra := v_extra || jsonb_build_object('nota_contacto', 'La API de ICNEA nunca devuelve el correo ni el teléfono del cliente: salen vacíos aunque en ICNEA estén.');
  end if;

  perform http_set_curlopt('CURLOPT_TIMEOUT_MS', '140000');
  begin
    select * into r from http(('POST', 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/icnea-claude',
      array[http_header('x-reloj-clave', (select decrypted_secret from vault.decrypted_secrets where name = 'reloj_clave'))],
      'application/json', v_cuerpo::text)::http_request);
    v_res := r.content::jsonb;
  exception when others then
    insert into privado.icnea_claude_log(accion, apartamento, ok, llamadas, ms, resultado)
    values (v_accion, v_apto, false, 0, (extract(epoch from clock_timestamp() - v_t) * 1000)::int, 'error: la función no contesta');
    return jsonb_build_object('ok', false, 'error', 'la función de ICNEA no contesta; repite en un minuto');
  end;

  insert into privado.icnea_claude_log(accion, reserva, apartamento, ok, llamadas, ms, resultado)
  values (v_accion, v_res->>'huella', coalesce(v_apto, v_res #>> '{reserva,apartamento}', v_res->>'apartamento'), coalesce((v_res->>'ok')::boolean, false),
          coalesce((v_res->>'llamadas')::int, 0), (extract(epoch from clock_timestamp() - v_t) * 1000)::int,
          case when coalesce((v_res->>'ok')::boolean, false) then 'ok' else left(coalesce(v_res->>'motivo', v_res->>'aviso', v_res->>'error', 'estado ' || r.status), 120) end);
  return (v_res - 'huella') || v_extra;
end $function$;
revoke all on function privado.icnea_claude(text, jsonb) from public, anon, authenticated;
