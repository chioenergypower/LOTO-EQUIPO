-- 13 · Reservas cerradas en la app de Recepción → se crean solas en ICNEA y se apunta su pago (06/12/2026)
-- OK de Chio del 06/12/2026 («te doy tu OK para que tú cierres la reserva en ICNEA»).
-- Solo AÑADE funciones. No cambia ni borra tablas, columnas ni datos.
-- Quien escribe en ICNEA es la función Edge «rec-reserva-icnea» (lista de pisos permitidos dentro de ella).
-- Estados de privado.rec_reservas: pendiente → creando → creada → pago avisado → pagando → pagada.

-- 1) Coger la siguiente reserva pendiente (o una concreta) para crearla en ICNEA. Solo el programa.
create or replace function public.rec_reserva_icnea_tomar(p_id bigint default null, p_pisos text[] default null, p_marcar boolean default false)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
declare r privado.rec_reservas;
begin
  if p_id is null then
    -- Una que se quedó a medias hace rato vuelve a «pendiente» con aviso, para que alguien la mire (no se reintenta sola).
    update privado.rec_reservas set estado = 'pendiente',
           error = 'CODE: se quedó a medias; mirar en ICNEA si llegó a crearse antes de hacerla a mano'
     where estado = 'creando' and creado < now() - interval '15 minutes';
  end if;
  select * into r from privado.rec_reservas x
   where case when p_id is not null then x.id = p_id
              else x.estado = 'pendiente' and coalesce(x.error, '') not like 'CODE:%'
                   and (p_pisos is null or x.apartamento = any (p_pisos))
                   and x.creado < now() - interval '15 seconds' end
   order by x.creado limit 1 for update skip locked;
  if not found then return null; end if;
  if p_marcar then
    if r.estado <> 'pendiente' then return jsonb_build_object('id', r.id, 'estado', r.estado, 'no', 'no está pendiente'); end if;
    update privado.rec_reservas set estado = 'creando' where id = r.id;
  end if;
  return jsonb_build_object('id', r.id, 'estado', r.estado, 'apartamento', r.apartamento,
    'icnea', (select a.icnea from apartamentos a where a.id = r.apartamento),
    'llegada', r.llegada, 'salida', r.salida, 'adultos', r.adultos, 'ninos', r.ninos, 'bebes', r.bebes,
    'nombre', trim(r.nombre || ' ' || coalesce(r.apellidos, '')), 'email', r.email, 'telefono', r.telefono,
    'precio_total', r.precio_total, 'notas', r.notas, 'creado_por', r.creado_por, 'icnea_id', r.icnea_id);
end $$;

-- 2) Apuntar cómo ha ido la creación y dejar los avisos (sin datos personales del cliente).
create or replace function public.rec_reserva_icnea_fin(p_id bigint, p_ok boolean, p_icnea text, p_nota text)
returns void language plpgsql security definer set search_path = public, privado as $$
declare r privado.rec_reservas; f text; prueba boolean; pr text := '';
begin
  select * into r from privado.rec_reservas where id = p_id for update;
  if not found or r.estado <> 'creando' then return; end if;
  -- Las reservas de PRUEBA (nombre que empieza por «PRUEBA») no molestan a nadie: mensaje marcado y sin tarea para Claude.
  prueba := r.nombre ilike 'PRUEBA%';
  if prueba then pr := '🧪 PRUEBA (no es un cliente real; no hagáis nada). '; end if;
  f := to_char(r.llegada, 'DD/MM') || ' → ' || to_char(r.salida, 'DD/MM/YYYY');
  if p_ok then
    update privado.rec_reservas set estado = 'creada', icnea_id = p_icnea, error = null where id = p_id;
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
      pr || '🆕 Reserva de recepción #' || p_id || ' · ' || r.apartamento || ' ' || f || ' · ' || r.precio_total || ' €: ya está creada en ICNEA (nº ' || p_icnea || '). La ha creado el programa. Falta enviarle al cliente las formas de pago.', false);
    if not prueba then insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
      '🆕 RESERVA DIRECTA creada en ICNEA nº ' || p_icnea || ' · ' || r.apartamento || ' ' || f || ' · total ' || r.precio_total || ' € · reserva de recepción #' || p_id || ' (la cerró ' || r.creado_por || '; datos del cliente en privado.rec_reservas). NO la crees a mano. Te toca: 1) enviar al cliente la confirmación y TODAS las formas de pago (transferencia Santander y tarjeta por la Guest App); 2) cuando llegue el justificante, avisar para que se apunte el pago (regla R-06.12-RESERVAS-APP-ICNEA).', true, 'reserva'); end if;
  else
    update privado.rec_reservas set estado = 'pendiente', icnea_id = coalesce(p_icnea, icnea_id), error = 'CODE: ' || left(coalesce(p_nota, 'fallo'), 220) where id = p_id;
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
      pr || '⚠️ Reserva de recepción #' || p_id || ' · ' || r.apartamento || ' ' || f || ': el programa NO ha podido crearla bien en ICNEA (' || left(coalesce(p_nota, 'fallo'), 160) || '). El piso sigue bloqueado en la app. Hay que revisarla y crearla a mano en ICNEA.', not prueba);
    if not prueba then insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', r.apartamento,
      '⚠️ RESERVA DIRECTA SIN CREAR · reserva de recepción #' || p_id || ' · ' || r.apartamento || ' ' || f || ': el programa no ha podido crearla en ICNEA (' || left(coalesce(p_nota, 'fallo'), 160) || '). Mira primero en ICNEA que no exista ya y, si no está, créala a mano como hasta ahora.', true, 'reserva'); end if;
  end if;
end $$;

-- 3) Quitar el bloqueo provisional de la app cuando la reserva ya ha bajado de ICNEA (el piso sigue ocupado por la reserva).
create or replace function public.rec_reserva_icnea_limpiar() returns integer
language sql security definer set search_path = public, privado as $$
  with q as (
    delete from bloqueos b using privado.rec_reservas r
     where b.tipo = 'recepcion' and b.apartamento = r.apartamento and b.motivo like 'Reserva recepción #' || r.id || ' (%'
       and r.icnea_id is not null and r.estado in ('creada', 'pago avisado', 'pagando', 'pagada')
       and exists (select 1 from estancias s where s.apartamento = r.apartamento and s.llegada = r.llegada and s.salida = r.salida)
    returning 1)
  select count(*)::int from q
$$;

-- 4) Recepción avisa de que el cliente ha pagado por transferencia (con justificante). El programa apunta el pago una sola vez.
create or replace function public.rec_reserva_pago(p_k text, p_id bigint) returns text
language plpgsql security definer set search_path = public, privado as $$
declare yo equipo;
begin
  yo := _rec(p_k);
  update privado.rec_reservas set estado = 'pago avisado'
   where id = p_id and estado = 'creada' and icnea_id is not null and coalesce(error, '') not like 'CODE PAGO%';
  if not found then raise exception 'no_se_puede' using errcode = 'P0001'; end if;
  return 'ok';
end $$;

create or replace function public.rec_reserva_pago_tomar(p_pisos text[] default null)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
declare r privado.rec_reservas;
begin
  select * into r from privado.rec_reservas x
   where x.estado = 'pago avisado' and x.icnea_id is not null and (p_pisos is null or x.apartamento = any (p_pisos))
   order by x.creado limit 1 for update skip locked;
  if not found then return null; end if;
  update privado.rec_reservas set estado = 'pagando' where id = r.id;   -- a partir de aquí no se reintenta sola: nunca dos pagos
  return jsonb_build_object('id', r.id, 'icnea_id', r.icnea_id, 'precio_total', r.precio_total, 'apartamento', r.apartamento);
end $$;

create or replace function public.rec_reserva_pago_fin(p_id bigint, p_ok boolean, p_nota text)
returns void language plpgsql security definer set search_path = public, privado as $$
declare r privado.rec_reservas; f text; prueba boolean; pr text := '';
begin
  select * into r from privado.rec_reservas where id = p_id for update;
  if not found or r.estado <> 'pagando' then return; end if;
  prueba := r.nombre ilike 'PRUEBA%';
  if prueba then pr := '🧪 PRUEBA (no es un cliente real; no hagáis nada). '; end if;
  f := to_char(r.llegada, 'DD/MM') || ' → ' || to_char(r.salida, 'DD/MM/YYYY');
  if p_ok then
    update privado.rec_reservas set estado = 'pagada', error = null where id = p_id;
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
      pr || '💶 Reserva de recepción #' || p_id || ' · ' || r.apartamento || ' ' || f || ' (ICNEA nº ' || r.icnea_id || '): PAGADA Y CERRADA. Pago de ' || r.precio_total || ' € apuntado en ICNEA como transferencia. Lo ha apuntado el programa: no lo apuntéis otra vez.', false);
  else
    update privado.rec_reservas set estado = 'creada', error = 'CODE PAGO: ' || left(coalesce(p_nota, 'fallo'), 200) where id = p_id;
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', r.apartamento,
      pr || '⚠️ Reserva de recepción #' || p_id || ' · ' || r.apartamento || ' ' || f || ' (ICNEA nº ' || r.icnea_id || '): el programa NO ha podido apuntar el pago. Mirad en ICNEA › Transacciones si está y, si no, apuntadlo a mano (PAGO SANTANDER).', not prueba);
  end if;
end $$;

revoke all on function public.rec_reserva_icnea_tomar(bigint, text[], boolean), public.rec_reserva_icnea_fin(bigint, boolean, text, text),
  public.rec_reserva_icnea_limpiar(), public.rec_reserva_pago_tomar(text[]), public.rec_reserva_pago_fin(bigint, boolean, text)
  from public, anon, authenticated;
grant execute on function public.rec_reserva_icnea_tomar(bigint, text[], boolean), public.rec_reserva_icnea_fin(bigint, boolean, text, text),
  public.rec_reserva_icnea_limpiar(), public.rec_reserva_pago_tomar(text[]), public.rec_reserva_pago_fin(bigint, boolean, text)
  to service_role;
revoke all on function public.rec_reserva_pago(text, bigint) from public;
grant execute on function public.rec_reserva_pago(text, bigint) to anon, authenticated, service_role;

-- 5) Reloj: cada minuto mira si hay reservas de recepción por crear o pagos por apuntar (06/12/2026).
--    La clave va en el Vault (nunca en el código). Para pararlo: select cron.unschedule('rec-reserva-icnea');
select cron.schedule('rec-reserva-icnea', '* * * * *', $cron$
  select net.http_post(
    url := 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/rec-reserva-icnea',
    headers := jsonb_build_object('content-type', 'application/json',
      'x-reloj-clave', (select decrypted_secret from vault.decrypted_secrets where name = 'reloj_clave')),
    body := '{"accion":"reloj"}'::jsonb, timeout_milliseconds := 100000);
$cron$);
