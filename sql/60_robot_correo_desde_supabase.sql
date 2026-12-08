-- 60 · ROBOT DEL CORREO (LOTO-GROUP-EMAILS) ARRANCADO DESDE SUPABASE, puntual a las 11:00 y 18:00 de Madrid.
-- Por qué: GitHub lanza las pasadas programadas con horas de retraso (05–08/12/2026: de 1 a 12 h; el 07/12 de día ninguna).
-- Chio 08/12/2026: «MIRA LO DEL ARREGLO DE GITHUB». Plan: docs/RELOJ_SUPABASE.md del repo del correo (pedido 15).
-- Cómo: el reloj «correo-loto» (pg_cron, cada hora en punto) mira la hora de Madrid; a las 11 y a las 18 pide a GitHub
-- que arranque el flujo correo.yml (workflow_dispatch, modo real). El horario de GitHub queda de RESERVA: si ya hubo una
-- pasada buena después de su hora, no repite (cambio en correo.yml del mismo día).
-- La llave de GitHub (token fine-grained, SOLO ese repositorio, SOLO «Actions: lectura y escritura») la crea Chio y la
-- manda la ventana herramientas/conectar-github-supabase.ps1 con una llave de un solo uso (como sql/56): queda en Vault
-- («github_correo_token»). Nadie la ve: ni el chat, ni Code, ni los registros.
-- Deshacer: select cron.unschedule('correo-loto');  (GitHub sigue con su horario de siempre)

create or replace function public.github_token_guardar(p_llave text, p_token text)
returns text language plpgsql security definer set search_path = public, privado as $$
declare v jsonb; v_id uuid;
begin
  select valor into v from ajustes where clave = 'github_token_llave' for update;
  if v is null or not (v ? 'hash') or (v ->> 'hasta')::timestamptz < now()
     or length(coalesce(p_llave, '')) < 32
     or encode(sha256(convert_to(p_llave, 'UTF8')), 'hex') <> (v ->> 'hash') then
    raise exception 'no_autorizado';
  end if;
  if coalesce(p_token, '') !~ '^github_pat_[A-Za-z0-9_]{40,300}$' then raise exception 'llave_no_valida'; end if;
  select id into v_id from vault.secrets where name = 'github_correo_token';
  if v_id is null then
    perform vault.create_secret(p_token, 'github_correo_token', 'Llave de GitHub: solo arrancar el robot del correo (Actions), sql/60');
  else
    perform vault.update_secret(v_id, p_token);
  end if;
  update ajustes set valor = jsonb_build_object('usada', now()) where clave = 'github_token_llave';
  insert into ajustes(clave, valor) values ('github_correo_token_info',
    jsonb_build_object('guardada', now(), 'caduca_aprox', (now() + interval '366 days')::date))
  on conflict (clave) do update set valor = excluded.valor;
  return 'guardada';
end $$;
revoke all on function public.github_token_guardar(text, text) from public;
grant execute on function public.github_token_guardar(text, text) to anon, authenticated;

-- Pide a GitHub que arranque el robot (solo a las 11 y 18 de Madrid, una vez por hora; p_forzar = prueba manual de Code)
create or replace function public._lanzar_correo(p_forzar boolean default false)
returns bigint language plpgsql security definer set search_path = public, extensions as $$
declare
  madrid timestamp := now() at time zone 'Europe/Madrid';
  marca text := to_char(madrid, 'YYYY-MM-DD HH24');
  tk text; v jsonb; rid bigint;
begin
  if not p_forzar and extract(hour from madrid)::int not in (11, 18) then return null; end if;
  select valor into v from ajustes where clave = 'correo_github_ultimo';
  if not p_forzar and v ->> 'marca' = marca then return null; end if;   -- ya se lanzó en esta hora
  select decrypted_secret into tk from vault.decrypted_secrets where name = 'github_correo_token';
  if tk is null then raise warning 'falta el secreto github_correo_token'; return null; end if;
  rid := net.http_post(
    url := 'https://api.github.com/repos/chioenergypower/LOTO-GROUP-EMAILS/actions/workflows/correo.yml/dispatches',
    headers := jsonb_build_object('Authorization', 'Bearer ' || tk, 'Accept', 'application/vnd.github+json',
                                  'X-GitHub-Api-Version', '2022-11-28', 'User-Agent', 'loto-reloj'),
    body := jsonb_build_object('ref', 'main', 'inputs', jsonb_build_object('modo_prueba', 'false')));
  insert into ajustes(clave, valor) values ('correo_github_ultimo', jsonb_build_object('marca', marca, 'peticion', rid, 'ts', now()))
  on conflict (clave) do update set valor = excluded.valor;
  return rid;   -- respuesta en net._http_response: 204 = GitHub lo ha arrancado
end $$;
revoke all on function public._lanzar_correo(boolean) from public, anon, authenticated;

-- Prueba de la llave SIN arrancar nada: solo lee la ficha del flujo (200 = la llave vale)
create or replace function public._probar_token_github()
returns bigint language plpgsql security definer set search_path = public, extensions as $$
declare tk text;
begin
  select decrypted_secret into tk from vault.decrypted_secrets where name = 'github_correo_token';
  if tk is null then return null; end if;
  return net.http_get(
    url := 'https://api.github.com/repos/chioenergypower/LOTO-GROUP-EMAILS/actions/workflows/correo.yml',
    headers := jsonb_build_object('Authorization', 'Bearer ' || tk, 'Accept', 'application/vnd.github+json',
                                  'X-GitHub-Api-Version', '2022-11-28', 'User-Agent', 'loto-reloj'));
end $$;
revoke all on function public._probar_token_github() from public, anon, authenticated;

select cron.schedule('correo-loto', '0 * * * *', 'select public._lanzar_correo()');
