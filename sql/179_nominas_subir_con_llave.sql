-- 179 · Subir nóminas y contratos a «Nóminas» desde el ordenador (herramientas/nominas_a_base.py) sin pasar los PDF por ningún chat.
-- Igual que prop_doc_subir_llave: llave de un solo uso con caducidad (ajuste 'nom_doc_llave', solo su huella).
create or replace function public.nom_doc_subir_llave(p_llave text, p_persona text, p_tipo text, p_titulo text, p_nombre text, p_b64 text, p_mes text, p_importe numeric)
returns jsonb language plpgsql security definer set search_path = public, privado as $f$
declare v jsonb;
begin
  select valor into v from ajustes where clave = 'nom_doc_llave';
  if v is null or (v->>'hasta')::timestamptz < now() or length(coalesce(p_llave, '')) < 32
     or encode(sha256(convert_to(p_llave, 'UTF8')), 'hex') <> (v->>'hash') then raise exception 'no_autorizado'; end if;
  if exists (select 1 from privado.nom_docs where persona = p_persona and nombre_archivo = p_nombre and coalesce(mes, '') = coalesce(p_mes, '') and oculto is null) then
    return jsonb_build_object('ok', true, 'ya_estaba', true);
  end if;
  return privado.nom_doc_subir(p_persona, p_tipo, p_titulo, p_nombre, p_b64, p_mes, p_importe, 'application/pdf', 'code');
end $f$;
revoke all on function public.nom_doc_subir_llave(text, text, text, text, text, text, text, numeric) from public;
grant execute on function public.nom_doc_subir_llave(text, text, text, text, text, text, text, numeric) to anon;
