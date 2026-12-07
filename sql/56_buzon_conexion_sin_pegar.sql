-- 56 · Buzón lotoreservas: la conexión se guarda SOLA en la caja fuerte de la base (Vault), sin pegar nada (Chio 07/12/2026:
-- «ábrela y lo haces tú»). Antes había que copiar la conexión y pegarla a mano en Supabase › Secrets, y fallaba.
-- Cómo: Code crea una llave de un solo uso (10 minutos; en la base solo queda su huella sha256), la ventana de Microsoft
-- de herramientas/conectar-lotoreservas-supabase.ps1 manda la conexión con esa llave a public.correo_token_guardar y se
-- guarda en Vault («ms_refresh_lotoreservas»). Nadie la ve: ni el chat, ni Code, ni los registros.
-- La función correo-reservas la lee de Vault (service_role) y guarda la nueva cada vez que Microsoft la renueva,
-- para que no caduque.
-- Deshacer: borrar el secreto de Vault desde el panel; correo-reservas vuelve a usar el secreto de funciones si existe.

create or replace function public.correo_token_guardar(p_llave text, p_token text)
returns text language plpgsql security definer set search_path = public, privado as $$
declare v jsonb; v_id uuid;
begin
  select valor into v from ajustes where clave = 'correo_token_llave' for update;
  if v is null or not (v ? 'hash') or (v ->> 'hasta')::timestamptz < now()
     or length(coalesce(p_llave, '')) < 32
     or encode(sha256(convert_to(p_llave, 'UTF8')), 'hex') <> (v ->> 'hash') then
    raise exception 'no_autorizado';
  end if;
  if length(coalesce(p_token, '')) < 100 or length(p_token) > 8000 or p_token ~ '\s' then raise exception 'conexion_no_valida'; end if;
  select id into v_id from vault.secrets where name = 'ms_refresh_lotoreservas';
  if v_id is null then
    perform vault.create_secret(p_token, 'ms_refresh_lotoreservas', 'Conexión del buzón lotoreservas (solo lectura), sql/56');
  else
    perform vault.update_secret(v_id, p_token);
  end if;
  update ajustes set valor = jsonb_build_object('usada', now()) where clave = 'correo_token_llave';
  return 'guardada';
end $$;
revoke all on function public.correo_token_guardar(text, text) from public;
grant execute on function public.correo_token_guardar(text, text) to anon, authenticated;

-- Solo para la función correo-reservas (service_role): leer y renovar la conexión
create or replace function public.correo_token_leer()
returns text language sql security definer set search_path = public as $$
  select decrypted_secret from vault.decrypted_secrets where name = 'ms_refresh_lotoreservas' limit 1;
$$;
revoke all on function public.correo_token_leer() from public, anon, authenticated;
grant execute on function public.correo_token_leer() to service_role;

create or replace function public.correo_token_renovar(p_token text)
returns void language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if length(coalesce(p_token, '')) < 100 or p_token ~ '\s' then return; end if;
  select id into v_id from vault.secrets where name = 'ms_refresh_lotoreservas';
  if v_id is not null then perform vault.update_secret(v_id, p_token); end if;
end $$;
revoke all on function public.correo_token_renovar(text) from public, anon, authenticated;
grant execute on function public.correo_token_renovar(text) to service_role;
