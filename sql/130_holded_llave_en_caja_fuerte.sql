-- 130 · Llave de la API de Holded en la caja fuerte de Supabase (Vault) · 11/12/2026 (Chio: «Sí, prepárala»)
-- Paso 1 de «Holded en la nube». Aquí SOLO se guarda la llave y se prueba con UNA lectura (series de numeración).
-- No se crea, aprueba ni envía ninguna factura: eso irá en otro cambio, probado con borradores y con OK de Chio.
-- La llave la crea Chio en Holded (Configuración › Desarrolladores › Nueva API Key) y la pega ella en la ventana
-- herramientas/conectar-holded-supabase.ps1. Nunca pasa por el chat, el código ni los registros.
-- Mismo sistema que la llave de GitHub (sql/60): llave de un solo uso (10 min) que deja Code en ajustes.

create or replace function public.holded_llave_guardar(p_llave text, p_token text)
returns text language plpgsql security definer set search_path = public, privado as $f$
declare v jsonb; v_id uuid; tk text := trim(coalesce(p_token, ''));
begin
  select valor into v from ajustes where clave = 'holded_token_llave' for update;
  if v is null or not (v ? 'hash') or (v ->> 'hasta')::timestamptz < now()
     or length(coalesce(p_llave, '')) < 32
     or encode(sha256(convert_to(p_llave, 'UTF8')), 'hex') <> (v ->> 'hash') then
    raise exception 'no_autorizado';
  end if;
  if tk !~ '^[A-Za-z0-9_\-\.]{20,200}$' then raise exception 'llave_no_valida'; end if;
  select id into v_id from vault.secrets where name = 'holded_api_key';
  if v_id is null then
    perform vault.create_secret(tk, 'holded_api_key', 'Llave de la API de Holded (Loto Nevada), sql/130');
  else
    perform vault.update_secret(v_id, tk);
  end if;
  update ajustes set valor = jsonb_build_object('usada', now()) where clave = 'holded_token_llave';
  insert into ajustes(clave, valor) values ('holded_api_info', jsonb_build_object('guardada', now(), 'largo', length(tk)))
  on conflict (clave) do update set valor = excluded.valor;
  return 'guardada';
end $f$;
revoke all on function public.holded_llave_guardar(text, text) from public;
grant execute on function public.holded_llave_guardar(text, text) to anon, authenticated;

-- Prueba: UNA lectura a Holded (gasta 1 de las 2.000 llamadas del mes). Devuelve el id de la petición;
-- la respuesta se mira en net._http_response (solo el código, nunca la llave).
create or replace function public._probar_holded()
returns bigint language plpgsql security definer set search_path = public, extensions as $f$
declare tk text;
begin
  select decrypted_secret into tk from vault.decrypted_secrets where name = 'holded_api_key';
  if tk is null then return null; end if;
  return net.http_get(
    url := 'https://api.holded.com/api/invoicing/v1/numberingseries/invoice',
    headers := jsonb_build_object('key', tk, 'Accept', 'application/json', 'User-Agent', 'loto-nube'));
end $f$;
revoke all on function public._probar_holded() from public, anon, authenticated;
