-- sql/144 · Chio 15/12/2026: el objeto olvidado se guarda en una bolsa de basura con un papel con el piso y la fecha.
-- Solo cambia el texto de los avisos de public.olvidado_nuevo (Recepción y Claude). Deshacer: volver a la versión de sql/142.

create or replace function public.olvidado_nuevo(p_k text, p_apartamento text, p_descripcion text, p_foto text default null)
returns jsonb language plpgsql security definer set search_path to 'public','privado' as $f$
declare yo equipo; v_id bigint; de text := nullif(left(trim(coalesce(p_descripcion,'')),300),'');
begin
  yo := _quien(p_k);
  if de is null then raise exception 'falta_texto'; end if;
  if not exists (select 1 from apartamentos where id = p_apartamento) then raise exception 'piso_no_valido'; end if;
  if p_foto is not null and (length(p_foto) > 1500000 or p_foto not like 'data:image/%') then raise exception 'foto_no_valida'; end if;
  insert into privado.olvidados(apartamento, fecha, descripcion, foto, por) values (p_apartamento, _hoy(), de, p_foto, yo.nombre) returning id into v_id;
  insert into mensajes(de, para, apartamento, texto) values ('sistema', 'recepcion', p_apartamento,
    upper(p_apartamento) || ': 🧳 ' || yo.nombre || ' ha encontrado un objeto olvidado: ' || de || case when p_foto is null then ' (sin foto)' else ' (con foto)' end || '. Está guardado en una bolsa de basura con un papel: ' || upper(p_apartamento) || ' · ' || to_char(_hoy(), 'DD/MM') || '.');
  insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', p_apartamento,
    '🧳 OBJETO OLVIDADO nº ' || v_id || ' · ' || upper(p_apartamento) || ': ' || de || ' (encontrado por ' || yo.nombre || ' el ' || to_char(_hoy(), 'DD/MM') || '; está en una bolsa de basura con un papel «' || upper(p_apartamento) || ' · ' || to_char(_hoy(), 'DD/MM') || '»). Avisa al último cliente que salió de este piso, por su canal, y mándale la foto (select privado.olvidado_foto(' || v_id || ');). Pregúntale si lo recoge o se lo enviamos (envío a su cargo). Luego: select privado.olvidado_estado(' || v_id || ', ''avisado'' | ''lo_recoge'' | ''enviado'' | ''no_lo_quiere'' | ''cerrado'', ''nota'');', true, 'nota');
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;
