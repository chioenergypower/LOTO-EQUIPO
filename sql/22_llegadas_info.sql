-- 22 · «Ha llegado» conectado con Claude recepción (06/12/2026)
-- ESTADO: SIN APLICAR. Añade dos columnas: espera el OK de Chio (regla: cambios de estructura, avisando antes).
-- Para qué: cuando recepción pulsa «Ha llegado», Claude recepción tiene que enviar al cliente la información de entrada,
-- y recepción tiene que ver que ya se ha enviado. Y al revés: si Claude se entera antes de la llegada, la marca él.
-- Qué cambia: dos columnas NUEVAS y vacías en rec_llegadas (no se borra ni se cambia nada de lo que hay) y la función
-- rec_llegados devuelve además cuándo se envió la información. El botón «Ha llegado» (rec_llegada) NO cambia.
--
-- Cómo lo usa Claude recepción (por SQL):
--   · Llegadas confirmadas a las que aún no ha enviado la información:
--       select apartamento, hora, por from rec_llegadas
--        where fecha = (now() at time zone 'Europe/Madrid')::date and info_enviada is null;
--   · Al enviarla:
--       update rec_llegadas set info_enviada = now(), info_por = 'Claude'
--        where apartamento = '<piso>' and fecha = (now() at time zone 'Europe/Madrid')::date;
--   · Si el cliente le dice a él que ya ha llegado (recepción lo verá en «Ya han llegado»):
--       insert into rec_llegadas(apartamento, fecha, por) values ('<piso>', (now() at time zone 'Europe/Madrid')::date, 'Claude')
--       on conflict (apartamento, fecha) do nothing;

alter table public.rec_llegadas
  add column if not exists info_enviada timestamptz,
  add column if not exists info_por text;

create or replace function public.rec_llegados(p_k text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare yo equipo; begin yo := _rec(p_k);
return coalesce((select jsonb_object_agg(apartamento, jsonb_build_object('hora', hora, 'por', por, 'info', info_enviada, 'info_por', info_por))
                   from rec_llegadas where fecha = _hoy()), '{}'); end $function$;

-- (El cambio de texto de la nota de las reservas de prueba, sin nombres propios, se aplicó aparte el 06/12:
-- migración rec_reserva_nota_prueba_texto_20261206. Solo cambia un texto de rec_reserva_icnea_fin.)
