-- 105 · Chio 10/12/2026: «que no me envíe la copia ni por email ni por WhatsApp, que la suban directamente a la aplicación y lo recoges tú
--   y tú eres el encargado ya de dar de alta y revisar».
-- · prop_documentos admite los tipos 'iva_036' (copia del alta o modificación en el IVA) y 'registro_turismo' (inscripción en el Registro de Turismo de Andalucía).
-- · public.prop_subir_doc: el propietario sube el archivo desde su app (PDF o foto; máx. ~6 MB).
-- · public.prop_iva_alta ahora EXIGE haber subido el 036 (motivo 'falta_036').
-- · Revisión: la hace Claude Code (tarea «revision-code-loto»): privado.prop_iva_pendientes() → mira el documento → privado.prop_iva_confirmar(id) o privado.prop_iva_rechazar(id, motivo).
--   El motivo del rechazo lo ve el propietario en su app (iva_alta_rechazo).
-- Nada se borra.

alter table privado.prop_documentos drop constraint prop_documentos_tipo_check;
alter table privado.prop_documentos add constraint prop_documentos_tipo_check
  check (tipo = any (array['contrato', 'factura_loto', 'resumen', 'otro', 'iva_036', 'registro_turismo']));
alter table privado.prop_documentos add column if not exists subido_por_propietario boolean not null default false;
alter table privado.prop_propietarios add column if not exists iva_alta_rechazo text;

create or replace function public.prop_subir_doc(p_k text, p_tipo text, p_nombre text, p_mime text, p_b64 text, p_piso text default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare pr privado.prop_propietarios; v_id bigint; v_piso text;
begin
  pr := privado._prop(p_k);
  if p_tipo not in ('iva_036', 'registro_turismo') then return jsonb_build_object('ok', false, 'motivo', 'tipo'); end if;
  if coalesce(p_mime, '') not in ('application/pdf', 'image/jpeg', 'image/png', 'image/webp') then return jsonb_build_object('ok', false, 'motivo', 'formato'); end if;
  if p_b64 is null or length(p_b64) < 200 then return jsonb_build_object('ok', false, 'motivo', 'vacio'); end if;
  if length(p_b64) > 8500000 then return jsonb_build_object('ok', false, 'motivo', 'grande'); end if;
  if p_tipo = 'registro_turismo' then
    v_piso := coalesce(p_piso, pr.pisos[1]);
    if not (v_piso = any(pr.pisos)) then return jsonb_build_object('ok', false, 'motivo', 'piso'); end if;
  end if;
  insert into privado.prop_documentos (propietario, piso, tipo, titulo, nombre_archivo, mime, b64, huella, visible, visto, subido_por_propietario)
  values (pr.id, v_piso, p_tipo,
          case p_tipo when 'iva_036' then 'Alta en el IVA (modelo 036)' else 'Registro de Turismo de Andalucía' || coalesce(' · ' || v_piso, '') end,
          left(regexp_replace(coalesce(p_nombre, 'documento'), '[^A-Za-z0-9._ -]', '_', 'g'), 120), p_mime, p_b64,
          encode(extensions.digest(p_b64, 'sha256'), 'hex'), true, now(), true)
  returning id into v_id;
  if p_tipo = 'registro_turismo' then
    insert into rec_notas (de, para, texto, importante, tipo)
    values ('Code', 'Claude', '📄 REGISTRO DE TURISMO: el propietario de ' || v_piso || ' ha subido su documento de inscripción (prop_documentos id ' || v_id
            || '). Lo revisa Claude Code: que el código coincida con el de la ficha del piso.', false, 'nota');
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;
revoke all on function public.prop_subir_doc(text, text, text, text, text, text) from public;
grant execute on function public.prop_subir_doc(text, text, text, text, text, text) to anon, authenticated;

create or replace function public.prop_iva_alta(p_k text, p_fecha date, p_nota text default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare pr privado.prop_propietarios;
begin
  pr := privado._prop(p_k);
  if pr.iva_alta_ok is not null then return jsonb_build_object('ok', false, 'motivo', 'ya_comprobada'); end if;
  if p_fecha is null then  -- «Me he equivocado»
    update privado.prop_propietarios set iva_alta_fecha = null, iva_alta_marcada = null, iva_alta_nota = null where id = pr.id;
    return jsonb_build_object('ok', true);
  end if;
  if p_fecha > (now() at time zone 'Europe/Madrid')::date + 60 or p_fecha < date '2000-01-01' then return jsonb_build_object('ok', false, 'motivo', 'fecha'); end if;
  if not exists (select 1 from privado.prop_documentos d where d.propietario = pr.id and d.tipo = 'iva_036' and d.visible) then
    return jsonb_build_object('ok', false, 'motivo', 'falta_036');
  end if;
  update privado.prop_propietarios set iva_alta_fecha = p_fecha, iva_alta_marcada = now(), iva_alta_rechazo = null,
         iva_alta_nota = left(nullif(trim(p_nota), ''), 300) where id = pr.id;
  insert into rec_notas (de, para, texto, importante, tipo)
  values ('Code', 'Claude', '🧾 ALTA EN EL IVA: el propietario de ' || array_to_string(pr.pisos, ' y ') || ' ha subido su 036 (alta desde el '
          || to_char(p_fecha, 'DD/MM/YYYY') || '). Lo revisa Claude Code en su próxima revisión. Regla R-10.12-FACTURAS-PARADAS-ALTA-IVA.', false, 'nota');
  return jsonb_build_object('ok', true);
end $f$;

create or replace function privado.prop_iva_pendientes() returns jsonb
language sql stable security definer set search_path to 'public', 'privado' as $f$
  select coalesce(jsonb_agg(jsonb_build_object('propietario', p.id, 'pisos', p.pisos, 'fecha', p.iva_alta_fecha, 'marcada', p.iva_alta_marcada,
           'titulares', (select jsonb_agg(jsonb_build_object('nombre', t.nombre, 'nif', t.nif, 'pct', t.pct)) from privado.fac_titulares t where t.propietario = p.id and t.activo),
           'docs', (select jsonb_agg(jsonb_build_object('id', d.id, 'nombre', d.nombre_archivo, 'mime', d.mime, 'kb', round(length(d.b64) * 3 / 4 / 1024.0), 'creado', d.creado) order by d.id desc)
                      from privado.prop_documentos d where d.propietario = p.id and d.tipo = 'iva_036' and d.visible)) order by p.iva_alta_marcada), '[]'::jsonb)
    from privado.prop_propietarios p where p.iva_alta_marcada is not null and p.iva_alta_ok is null
$f$;
revoke all on function privado.prop_iva_pendientes() from public, anon, authenticated;

create or replace function privado.prop_iva_rechazar(p_id text, p_motivo text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  update privado.prop_propietarios set iva_alta_marcada = null, iva_alta_rechazo = left(p_motivo, 300) where id = p_id and iva_alta_ok is null;
  if not found then return jsonb_build_object('ok', false); end if;
  update privado.prop_documentos set visible = false where propietario = p_id and tipo = 'iva_036';  -- tendrá que subir otro (no se borra)
  return jsonb_build_object('ok', true);
end $f$;
revoke all on function privado.prop_iva_rechazar(text, text) from public, anon, authenticated;

create or replace function privado.prop_iva_confirmar(p_id text, p_fecha date default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  update privado.prop_propietarios set iva_alta_ok = now(), iva_alta_rechazo = null, iva_alta_fecha = coalesce(p_fecha, iva_alta_fecha) where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  return jsonb_build_object('ok', true, 'parado_general', coalesce((select (valor->>'fac_parado')::boolean from ajustes where clave = 'propietarios_app'), true));
end $f$;
revoke all on function privado.prop_iva_confirmar(text, date) from public, anon, authenticated;

-- prop_facturas: también el motivo del rechazo y si ya subió el 036
do $$ declare d text; begin
  d := pg_get_functiondef('public.prop_facturas(text)'::regprocedure);
  d := replace(d, $x$'parado', coalesce((cfg->>'fac_parado')::boolean, true)),$x$,
                  $x$'parado', coalesce((cfg->>'fac_parado')::boolean, true), 'rechazo', pr.iva_alta_rechazo,
                                   'doc', exists (select 1 from privado.prop_documentos d where d.propietario = pr.id and d.tipo = 'iva_036' and d.visible)),$x$);
  if d !~ 'rechazo' then raise exception 'prop_facturas sin cambiar'; end if;
  execute d;
end $$;
