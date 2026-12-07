-- 51 · Buzón lotoreservas → Claude recepción, cada 5 minutos (Chio 07/12/2026)
-- Chio: «que recoja toda la información… y que se la vaya enviando… que todo lo vaya gestionando Claude automáticamente
--  siempre con mis reglas… le doy el permiso para que responda y para que vaya haciendo todas las gestiones necesarias».
-- Qué hace: la función de Supabase `correo-reservas` lee el buzón en SOLO LECTURA (Mail.Read: no borra, no mueve, no
-- contesta) y por cada correo nuevo llama a public.correo_reservas_guardar: se guarda ENTERO en privado.correo_mensajes
-- (tabla privada: aquí sí entran nombres y nº de reserva, como en privado.rec_reservas; los números de tarjeta se tachan)
-- y se deja una nota a Claude en rec_notas SIN datos del cliente (categoría, piso probable y el id para leerlo).
-- Deshacer: cron.unschedule('correo-reservas'); las columnas nuevas y la función no molestan.

alter table privado.correo_mensajes
  add column if not exists remitente text,
  add column if not exists categoria text,      -- booking_cliente, booking_aviso, icnea, airbnb, interhome, otros
  add column if not exists piso text,           -- piso probable (por el asunto o el texto)
  add column if not exists enlace text,         -- primer enlace a la extranet de Booking / conversación
  add column if not exists nota bigint,         -- rec_notas.id del aviso a Claude
  add column if not exists atendido timestamptz,
  add column if not exists atendido_por text;
comment on table privado.correo_mensajes is 'Correos del buzón lotoreservas (sql/51, 07/12/2026): todo lo que entra, para que Claude recepción lo gestione. Privada.';

create or replace function public.correo_reservas_guardar(p jsonb)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
declare v_id bigint; v_piso text; v_nota bigint; v_cat text := coalesce(nullif(p->>'categoria', ''), 'otros');
  v_asunto text := left(coalesce(p->>'asunto', ''), 300); v_texto text := left(coalesce(p->>'texto', ''), 6000);
  v_primera boolean := coalesce((p->>'primera')::boolean, false); v_imp boolean;
begin
  if coalesce(p->>'ref', '') = '' then return jsonb_build_object('ok', false, 'motivo', 'falta ref'); end if;
  if exists (select 1 from privado.correo_mensajes where ref = p->>'ref') then return jsonb_build_object('ok', true, 'nuevo', false); end if;

  -- piso probable: primero en el asunto (sin mayúsculas), luego en el texto (tal cual, para no confundir «luz» o «sol»)
  select a.id into v_piso from apartamentos a
   where v_asunto ~* ('\m' || a.id || '\M') order by length(a.id) desc limit 1;
  if v_piso is null then
    select a.id into v_piso from apartamentos a
     where length(a.id) >= 4 and v_texto ~ ('\m' || a.id || '\M') order by length(a.id) desc limit 1;
  end if;

  insert into privado.correo_mensajes(ref, asunto, texto, ts, remitente, categoria, piso, enlace)
  values (p->>'ref', v_asunto, v_texto, coalesce((p->>'recibido')::timestamptz, now()), left(p->>'remitente', 200), v_cat, v_piso, left(p->>'enlace', 1000))
  returning id into v_id;

  if not v_primera then
    v_imp := v_cat in ('booking_cliente', 'icnea', 'airbnb', 'interhome');
    insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'Claude', v_piso,
      case v_cat when 'booking_cliente' then '📩 MENSAJE DE CLIENTE (Booking)'
                 when 'booking_aviso' then '📬 Aviso de Booking'
                 when 'icnea' then '📬 Aviso de ICNEA'
                 when 'airbnb' then '📬 Airbnb'
                 when 'interhome' then '📬 Interhome'
                 else '📬 Correo' end
      || ' en lotoreservas · ' || coalesce(v_piso, 'piso sin identificar') || ' · '
      || to_char(coalesce((p->>'recibido')::timestamptz, now()) at time zone 'Europe/Madrid', 'DD/MM HH24:MI')
      || '. Léelo entero: select * from privado.correo_mensajes where id = ' || v_id
      || '. Gestiónalo con las reglas de Chio (puedes contestar y hacer las gestiones) y márcalo: update privado.correo_mensajes set atendido = now(), atendido_por = ''Claude'' where id = ' || v_id || '.',
      v_imp, 'correo')
    returning id into v_nota;
    update privado.correo_mensajes set nota = v_nota where id = v_id;
  end if;
  return jsonb_build_object('ok', true, 'nuevo', true, 'id', v_id);
end $$;
revoke all on function public.correo_reservas_guardar(jsonb) from public, anon, authenticated;
grant execute on function public.correo_reservas_guardar(jsonb) to service_role;

-- ¿Ya hubo una primera pasada? (la primera solo guarda lo de los últimos días, sin una nota por correo)
create or replace function public.correo_reservas_estado()
returns jsonb language sql security definer set search_path = public, privado as $$
  select jsonb_build_object('guardados', count(*), 'ultimo', max(ts)) from privado.correo_mensajes where categoria is not null;
$$;
revoke all on function public.correo_reservas_estado() from public, anon, authenticated;
grant execute on function public.correo_reservas_estado() to service_role;

-- Reloj cada 5 minutos (se programa en un paso aparte, cuando la función ya funciona):
-- select cron.schedule('correo-reservas', '*/5 * * * *', $c$
--   select net.http_post(url := 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/correo-reservas',
--     headers := jsonb_build_object('content-type', 'application/json',
--       'x-reloj-clave', (select decrypted_secret from vault.decrypted_secrets where name = 'reloj_clave')),
--     body := '{"accion":"reloj"}'::jsonb, timeout_milliseconds := 100000); $c$);
