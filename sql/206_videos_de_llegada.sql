-- 206 (24/12/2026) · Chio: vídeos de llegada en nuestra nube, un enlace por piso que se abre sin cuenta.
-- Carpeta privada + enlace secreto + tope de aperturas (el plan gratuito da 5 GB/mes de tráfico y, si se pasa, se paran TODAS las apps).
insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
values ('videos-llegada', 'videos-llegada', false, 16777216, array['video/mp4']) on conflict (id) do nothing;

create table if not exists privado.videos_llegada (
  token text primary key default replace(gen_random_uuid()::text, '-', ''),
  apartamento text not null references public.apartamentos(id), idioma text not null default 'es' check (idioma in ('es', 'en')),
  ruta text not null, activo boolean not null default false, creado timestamptz not null default now(), unique (apartamento, idioma));
create table if not exists privado.videos_aperturas (
  id bigint generated always as identity primary key, ts timestamptz not null default now(), token text not null, servido boolean not null);
create index if not exists videos_aperturas_ts on privado.videos_aperturas(ts);
alter table privado.videos_llegada enable row level security;
alter table privado.videos_aperturas enable row level security;
revoke all on privado.videos_llegada, privado.videos_aperturas from public, anon, authenticated;

create or replace view privado.videos_enlaces as
  select apartamento, idioma, 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/video-llegada?v=' || token as enlace from privado.videos_llegada where activo;
revoke all on privado.videos_enlaces from public, anon, authenticated;

create or replace function public.video_abrir(p_token text) returns jsonb
 language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v privado.videos_llegada; n int; c_tope constant int := 140;  -- 140 × 14 MB ≈ 2 GB cada 30 días
begin
  select * into v from privado.videos_llegada where token = p_token and activo;
  if not found then return jsonb_build_object('estado', 'no'); end if;
  perform pg_advisory_xact_lock(hashtext('videos_llegada'));
  select count(*) into n from privado.videos_aperturas where servido and ts > now() - interval '30 days';
  insert into privado.videos_aperturas(token, servido) values (p_token, n < c_tope);
  if n = 100 or (n >= c_tope and not exists (select 1 from privado.videos_aperturas where not servido and token <> p_token and ts > now() - interval '1 day')
                 and (select count(*) from privado.videos_aperturas where not servido and ts > now() - interval '1 day') = 1) then
    insert into rec_notas(de, para, texto, importante, tipo) select 'sistema', x, '🎥 Vídeos de llegada: ' || n || ' aperturas en 30 días (tope ' || c_tope || '). '
      || case when n >= c_tope then 'Los enlaces están PARADOS para no parar las apps: manda el vídeo como archivo por WhatsApp.' else 'Se acerca al tope: manda el archivo por WhatsApp siempre que puedas.' end, true, 'aviso'
      from unnest(array['Claude', 'Code']) x;
  end if;
  if n >= c_tope then return jsonb_build_object('estado', 'tope'); end if;
  return jsonb_build_object('estado', 'ok', 'ruta', v.ruta);
end $f$;
revoke all on function public.video_abrir(text) from public, anon, authenticated;
grant execute on function public.video_abrir(text) to service_role;
-- Subida (24/12): permiso temporal de subida solo para «es/» hasta las 13:30, ya BORRADO. Función video-llegada (Edge, sin JWT: el token es la llave).
-- Enlaces activos para los 47 pisos con vídeo: insert into privado.videos_llegada(apartamento, ruta, activo) select … (ver privado.videos_enlaces).
