-- 208 · Vídeos de llegada (24/12): con el plan Pro (250 GB de salida al mes) el tope pasa de 140 a 3000 aperturas cada 30 días (≈ 42 GB),
-- aviso a Claude y Code al llegar a 2000 y al tope. Se suben los 47 vídeos en inglés a en/<piso>.mp4 con un permiso TEMPORAL de subida
-- (solo en/ y con hora de caducidad), que se quitó al terminar. Enlaces: una fila por piso con idioma 'en' en privado.videos_llegada.
create or replace function public.video_abrir(p_token text)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare v privado.videos_llegada; n int; c_tope constant int := 3000;  -- 3000 × 14 MB ≈ 42 GB cada 30 días (Pro: 250 GB/mes)
begin
  select * into v from privado.videos_llegada where token = p_token and activo;
  if not found then return jsonb_build_object('estado', 'no'); end if;
  perform pg_advisory_xact_lock(hashtext('videos_llegada'));
  select count(*) into n from privado.videos_aperturas where servido and ts > now() - interval '30 days';
  insert into privado.videos_aperturas(token, servido) values (p_token, n < c_tope);
  if n = 2000 or (n >= c_tope and (select count(*) from privado.videos_aperturas where not servido and ts > now() - interval '1 day') = 1) then
    insert into rec_notas(de, para, texto, importante, tipo) select 'sistema', x, '🎥 Vídeos de llegada: ' || n || ' aperturas en 30 días (tope ' || c_tope || '). '
      || case when n >= c_tope then 'Los enlaces están PARADOS para no gastar de más: manda el vídeo como archivo por WhatsApp.' else 'Se acerca al tope: avisa a Code para revisarlo.' end, true, 'aviso'
      from unnest(array['Claude', 'Code']) x;
  end if;
  if n >= c_tope then return jsonb_build_object('estado', 'tope'); end if;
  return jsonb_build_object('estado', 'ok', 'ruta', v.ruta);
end $function$;
revoke all on function public.video_abrir(text) from public, anon, authenticated;
grant execute on function public.video_abrir(text) to service_role;

-- Permiso temporal (ya quitado):
-- create policy videos_subida_temporal_en on storage.objects for insert to anon
--   with check (bucket_id = 'videos-llegada' and name like 'en/%' and now() < timestamptz '2026-12-24 17:15:00+00');
-- drop policy if exists videos_subida_temporal_en on storage.objects;

-- Enlaces en inglés (uno por piso que ya tenía vídeo en español y cuyo archivo en/ existe):
-- insert into privado.videos_llegada(apartamento, idioma, ruta, activo)
-- select e.apartamento, 'en', 'en/' || substr(e.ruta, 4), true from privado.videos_llegada e
-- where e.idioma = 'es' and exists (select 1 from storage.objects o where o.bucket_id='videos-llegada' and o.name = 'en/' || substr(e.ruta, 4))
-- on conflict (apartamento, idioma) do nothing;
