-- 41 · Aviso al móvil (ntfy): guardar el canal de una persona en Vault sin que pase por el chat · 06/12/2026
-- Aplicadas: ntfy_canal_guardar_20261206 y compra_avisar_hasta_confirmar_ntfy_20261206.
-- Sin tablas ni columnas nuevas. El canal lo genera herramientas/ntfy_canal.py en el ordenador de Chio,
-- lo deja en un archivo para esa persona y lo guarda aquí con una llave de un solo uso (en ajustes solo está su huella).
create or replace function public.ntfy_canal_guardar(p_llave text, p_persona text, p_canal text) returns text
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v jsonb; v_p text := lower(trim(coalesce(p_persona, ''))); v_id uuid;
begin
  select valor into v from ajustes where clave = 'ntfy_llave' for update;
  if v is null or not (v ? 'hash') or (v ->> 'hasta')::timestamptz < now()
     or length(coalesce(p_llave, '')) < 32
     or (v ->> 'persona') is distinct from v_p
     or encode(sha256(convert_to(p_llave, 'UTF8')), 'hex') <> (v ->> 'hash') then
    raise exception 'no_autorizado';
  end if;
  if not exists (select 1 from equipo where id = v_p and activo) then raise exception 'persona_no_existe'; end if;
  if coalesce(p_canal, '') !~ '^[A-Za-z0-9_-]{16,64}$' then raise exception 'canal_no_valido'; end if;
  select id into v_id from vault.secrets where name = 'ntfy_' || v_p;
  if v_id is null then perform vault.create_secret(p_canal, 'ntfy_' || v_p, 'Canal del aviso al móvil (ntfy)');
  else perform vault.update_secret(v_id, p_canal); end if;
  update ajustes set valor = jsonb_build_object('usada', now(), 'persona', v_p) where clave = 'ntfy_llave';
  return 'guardado: aviso al móvil de ' || v_p;
end $f$;
revoke all on function public.ntfy_canal_guardar(text, text, text) from public;
grant execute on function public.ntfy_canal_guardar(text, text, text) to anon, authenticated;

-- Lista de la compra: mientras Chio no confirme que el aviso le llega al móvil (ajustes.ntfy_confirmado contiene "chio"),
-- el aviso sigue yendo también a Claude recepción, para que no se pierda ninguno.
-- Cuando confirme:  insert into ajustes(clave, valor) values ('ntfy_confirmado', '["chio"]')
--                   on conflict (clave) do update set valor = ajustes.valor || excluded.valor;
do $p$
declare d text; f text; v1 text := $a$if coalesce(jsonb_array_length(r -> 'al_movil'), 0) = 0 then$a$; v2 text := $a$(todavía no tiene aviso al móvil)$a$;
begin
  foreach f in array array['privado.compra_avisar(text)', 'privado.compra_recordar()'] loop
    select pg_get_functiondef(f::regprocedure) into d;
    assert position(v1 in d) > 0, 'v1 ' || f; assert position(v2 in d) > 0, 'v2 ' || f;
    d := replace(d, v1, $a$if coalesce(jsonb_array_length(r -> 'al_movil'), 0) = 0
     or not coalesce((select valor ? 'chio' from ajustes where clave = 'ntfy_confirmado'), false) then$a$);
    d := replace(d, v2, $a$(aún no ha confirmado que le llega el aviso al móvil)$a$);
    execute d;
  end loop;
end $p$;
