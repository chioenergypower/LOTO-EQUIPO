-- 92 · App de propietarios: desde el panel de Chio se suben documentos (el contrato para firmar, facturas, resúmenes)
--      y se retiran (no se borran: quedan ocultos). chio_propietarios devuelve también los documentos de cada uno.
-- Aplicado como propietarios_92_panel_docs_20261210 el 10/12/2026.

create or replace function public.chio_prop_hacer(p_k text, p_que text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_id text := p->>'id'; v_pr privado.prop_propietarios; v_tipo text; v_piso text;
begin
  perform _chio(p_k);
  select * into v_pr from privado.prop_propietarios where id = v_id;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  if p_que = 'enlace' then
    -- un enlace nuevo anula los anteriores sin usar del todo
    update privado.prop_invitaciones set anulada = now() where propietario = v_id and anulada is null;
    return privado.prop_invitar(v_id);
  elsif p_que = 'quitar_moviles' then
    update privado.prop_dispositivos set quitado = now() where propietario = v_id and quitado is null;
    update privado.prop_invitaciones set anulada = now() where propietario = v_id and anulada is null;
    return jsonb_build_object('ok', true);
  elsif p_que = 'subir' then
    v_tipo := coalesce(nullif(p->>'tipo', ''), 'otro');
    if v_tipo not in ('contrato', 'factura_loto', 'resumen', 'otro') then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
    v_piso := nullif(p->>'piso', '');
    if v_piso is not null and not (v_piso = any (v_pr.pisos)) then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
    if length(coalesce(trim(p->>'titulo'), '')) < 3 then return jsonb_build_object('ok', false, 'motivo', 'falta_titulo'); end if;
    if length(coalesce(p->>'b64', '')) < 100 then return jsonb_build_object('ok', false, 'motivo', 'archivo'); end if;
    if length(p->>'b64') > 14000000 then return jsonb_build_object('ok', false, 'motivo', 'grande'); end if;
    if coalesce(p->>'mime', 'application/pdf') not in ('application/pdf', 'image/jpeg', 'image/png') then return jsonb_build_object('ok', false, 'motivo', 'formato'); end if;
    return privado.prop_doc_subir(v_id, v_tipo, trim(p->>'titulo'), coalesce(nullif(p->>'nombre', ''), 'documento.pdf'), p->>'b64',
      v_piso, nullif(p->>'mes', ''), coalesce((p->>'para_firmar')::boolean, false) and v_tipo = 'contrato', coalesce(p->>'mime', 'application/pdf'));
  elsif p_que = 'retirar_doc' then
    -- no se borra: se oculta. Un documento ya firmado no se retira.
    update privado.prop_documentos set visible = false
     where id = (p->>'doc')::bigint and propietario = v_id and visible and firmado is null;
    if not found then return jsonb_build_object('ok', false, 'motivo', 'no_se_puede'); end if;
    return jsonb_build_object('ok', true);
  end if;
  raise exception 'no_se_que';
end $f$;

create or replace function public.chio_propietarios(p_k text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  perform _chio(p_k);
  return jsonb_build_object('lista', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'nombre', p.nombre, 'pisos', to_jsonb(p.pisos),
      'moviles', (select count(*) from privado.prop_dispositivos d where d.propietario = p.id and d.quitado is null),
      'max', p.max_moviles,
      'visto', (select max(d.visto) from privado.prop_dispositivos d where d.propietario = p.id and d.quitado is null),
      'pedidos', (select count(*) from privado.prop_pedidos x where x.propietario = p.id and x.estado = 'pendiente'),
      'por_firmar', (select count(*) from privado.prop_documentos x where x.propietario = p.id and x.visible and x.para_firmar and x.firmado is null),
      'firmados', (select count(*) from privado.prop_documentos x where x.propietario = p.id and x.visible and x.firmado is not null),
      'enlace_vivo', exists (select 1 from privado.prop_invitaciones i where i.propietario = p.id and i.anulada is null and i.caduca > now() and i.usos < p.max_moviles),
      'docs', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'tipo', x.tipo, 'titulo', x.titulo, 'piso', x.piso, 'mes', x.mes,
                 'para_firmar', x.para_firmar, 'firmado', x.firmado, 'visto', x.visto, 'creado', x.creado) order by x.creado desc), '[]'::jsonb)
               from privado.prop_documentos x where x.propietario = p.id and x.visible))
    order by p.nombre), '[]'::jsonb) from privado.prop_propietarios p where p.activo));
end $f$;
