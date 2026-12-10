-- 95 · Facturas a huéspedes: los datos salen del REGISTRO del huésped en ICNEA (Chio, 10/12/2026)
-- «Los huéspedes cuando se registran en la aplicación dan todos sus datos: que la factura salga de ahí, para no
--  duplicar la documentación; solo a quien no se registre se le piden.»
--
-- Qué cambia:
--  1) privado.fac_registro_icnea(): cada hora lee en ICNEA (función icnea-factura, solo lectura) los datos de
--     facturación del cliente de las estancias abiertas sin datos y los pone en la estancia (datos_por = 'registro').
--     ICNEA tiene nombre, documento y dirección en 22 de 24 estancias (comprobado el 10/12 contando, sin ver los datos).
--  2) Cuándo se emite: con datos que el huésped ha puesto en SU ENLACE → el día de llegada. Con datos del registro o
--     sin datos → desde el día SIGUIENTE a la llegada (le da tiempo a registrarse o a cambiar los datos, p. ej. para
--     ponerla a nombre de su empresa). Ajuste: ajustes.propietarios_app.fac_espera_dias (1).
--  3) privado.fac_pedir_datos: TODAS las estancias que llegan hoy o mañana a las que aún no se ha mandado el enlace,
--     con «tiene_datos» y «datos_de»: a quien tiene datos se le manda el enlace para que la reciba (y pueda cambiar el
--     titular); a quien no, se le pide que se registre en la app de ICNEA o los deje en el enlace.
--  4) La página del huésped sabe de dónde vienen los datos (datos_de).
-- Nada se borra. Los datos del huésped solo viven en fac_estancias.huesped y en la factura (excepción de facturación).

update ajustes set valor = valor || jsonb_build_object('fac_espera_dias', 1) where clave = 'propietarios_app' and not (valor ? 'fac_espera_dias');

-- ── 1) traer los datos del registro de ICNEA ──
create or replace function privado.fac_registro_icnea() returns jsonb
language plpgsql security definer set search_path to 'public', 'privado', 'extensions' as $f$
declare pares jsonb; r record; j jsonb; f jsonb; e privado.fac_estancias; p jsonb; x jsonb;
        v_nif text; v_pais text; v_tipo text; nl int := 0; np int := 0; nm int := 0; ne int := 0; hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  select jsonb_agg(distinct jsonb_build_object('l', s.icnea_alojamiento::text, 'e', e2.entrada)) into pares
    from privado.fac_estancias e2 join privado.icnea_reservas s on s.clave = e2.reserva
   where e2.estado = 'abierta' and e2.huesped is null and e2.entrada <= hoy + 3 and s.icnea_alojamiento is not null;
  if pares is null then return jsonb_build_object('ok', true, 'leidas', 0, 'puestas', 0); end if;
  perform http_set_curlopt('CURLOPT_TIMEOUT_MS', '120000');
  select * into r from http(('POST', 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/icnea-factura',
      array[http_header('x-reloj-clave', (select decrypted_secret from vault.decrypted_secrets where name = 'reloj_clave'))],
      'application/json', jsonb_build_object('pares', pares)::text)::http_request);
  j := r.content::jsonb;
  if not coalesce((j->>'ok')::boolean, false) then return jsonb_build_object('ok', false, 'estado', r.status); end if;
  for f in select * from jsonb_array_elements(coalesce(j->'filas', '[]'::jsonb)) loop
    select * into e from privado.fac_estancias where reserva = f->>'huella' and estado = 'abierta' and huesped is null;
    if not found then continue; end if;
    nl := nl + 1;
    v_nif := upper(regexp_replace(coalesce(f->>'nif', ''), '[^A-Za-z0-9]', '', 'g'));
    v_pais := upper(coalesce(nullif(trim(f->>'pais'), ''), nullif(trim(f->>'pais_nif'), ''), ''));
    if v_pais !~ '^[A-Z]{2}$' then nm := nm + 1; continue; end if;
    v_tipo := case when privado.fac_nif_ok(v_nif) then 'nif' else 'id' end;
    if v_pais = 'ES' and v_tipo <> 'nif' then nm := nm + 1; continue; end if;   -- en España, un documento que no cuadra se le pide
    p := jsonb_build_object('nombre', f->>'nombre', 'doc_tipo', v_tipo, 'nif', v_nif, 'pais', v_pais,
                            'direccion', f->>'direccion', 'cp', f->>'cp', 'municipio', f->>'municipio');
    x := privado.fac_datos_huesped(e.reserva, p, 'registro');
    if coalesce((x->>'ok')::boolean, false) then np := np + 1; ne := ne + coalesce((x->>'emitidas')::int, 0); else nm := nm + 1; end if;
  end loop;
  return jsonb_build_object('ok', true, 'leidas', nl, 'puestas', np, 'incompletas', nm, 'emitidas', ne);
exception when others then
  return jsonb_build_object('ok', false, 'motivo', 'icnea-factura no contesta');
end $f$;
revoke all on function privado.fac_registro_icnea() from public, anon, authenticated;

-- ── 2) cuándo se emite ──
create or replace function privado.fac_facturar_estancia(p_reserva text) returns int
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare e privado.fac_estancias; pr privado.prop_propietarios; cfg jsonb; mx numeric; v_pct numeric; v_tipo text; t record; nt int; i int := 0;
        acum numeric := 0; parte numeric; ne int := 0; x jsonb; v_id bigint; hoy date := (now() at time zone 'Europe/Madrid')::date; d jsonb; esp int;
begin
  perform pg_advisory_xact_lock(hashtext('fac:' || p_reserva));
  select * into e from privado.fac_estancias where reserva = p_reserva for update;
  if not found or e.estado <> 'abierta' or e.entrada > hoy then return 0; end if;
  select * into pr from privado.prop_propietarios where id = e.propietario;
  if not pr.facturas_activas or not privado.fac_fiscal_ok(e.propietario) then return 0; end if;
  select valor into cfg from ajustes where clave = 'propietarios_app';
  mx := coalesce((cfg->>'fac_simplificada_max')::numeric, 400); v_pct := coalesce((cfg->>'fac_iva')::numeric, 10);
  esp := coalesce((cfg->>'fac_espera_dias')::int, 1);
  -- datos puestos por el huésped (o por Claude con lo que él dijo): el día de llegada; del registro o sin datos: después
  if (e.huesped is null or coalesce(e.datos_por, '') = 'registro') and e.entrada > hoy - esp then return 0; end if;
  if e.huesped is not null then v_tipo := 'completa';
    d := jsonb_build_object('nombre', e.huesped->>'nombre', 'doc_tipo', e.huesped->>'doc_tipo', 'nif', e.huesped->>'nif', 'pais', e.huesped->>'pais',
           'direccion', concat_ws(', ', e.huesped->>'direccion', trim(concat_ws(' ', e.huesped->>'cp', e.huesped->>'municipio')), nullif(e.huesped->>'pais', 'ES')));
  elsif e.total <= mx then v_tipo := 'simplificada'; d := null;
  else return 0; end if;
  select count(*) into nt from privado.fac_titulares where propietario = e.propietario and activo;
  for t in select * from privado.fac_titulares where propietario = e.propietario and activo order by orden loop
    i := i + 1;
    parte := case when i = nt then e.total - acum else round(e.total * t.pct / 100, 2) end;
    acum := acum + parte;
    v_id := null;
    select id into v_id from privado.fac_facturas where reserva = e.reserva and titular_id = t.id and estado <> 'anulada' and rectifica_id is null;
    if v_id is null then
      insert into privado.fac_facturas (propietario, piso, reserva, entrada, salida, noches, total, iva_pct, base, iva, tipo, titular_id, pct, destinatario)
      values (e.propietario, e.piso, e.reserva, e.entrada, e.salida, e.noches, parte, v_pct,
              parte - round(parte * v_pct / (100 + v_pct), 2), round(parte * v_pct / (100 + v_pct), 2), v_tipo, t.id, t.pct, d)
      returning id into v_id;
    else
      update privado.fac_facturas set entrada = e.entrada, salida = e.salida, noches = e.noches, total = parte, iva_pct = v_pct,
        base = parte - round(parte * v_pct / (100 + v_pct), 2), iva = round(parte * v_pct / (100 + v_pct), 2), tipo = v_tipo, pct = t.pct, destinatario = d
       where id = v_id and estado = 'borrador';
    end if;
    x := privado.fac_emitir(v_id);
    if (x->>'ok')::boolean then ne := ne + 1; end if;
  end loop;
  if not exists (select 1 from privado.fac_facturas where reserva = e.reserva and estado = 'borrador')
     and exists (select 1 from privado.fac_facturas where reserva = e.reserva and estado = 'emitida') then
    update privado.fac_estancias set estado = 'facturada', actualizado = now() where reserva = e.reserva;
  end if;
  return ne;
end $f$;
revoke all on function privado.fac_facturar_estancia(text) from public, anon, authenticated;

-- ── cada hora: estancias, datos del registro y facturar ──
create or replace function privado.fac_preparar() returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare cfg jsonb; desde date; dias int; hoy date := (now() at time zone 'Europe/Madrid')::date; nb int := 0; na int := 0; ne int := 0; rr record; reg jsonb;
begin
  select valor into cfg from ajustes where clave = 'propietarios_app';
  desde := coalesce((cfg->>'fac_desde')::date, date '2026-12-01'); dias := coalesce((cfg->>'fac_crear_dias')::int, 3);
  insert into privado.fac_estancias (reserva, propietario, piso, canal, entrada, salida, noches, total, token)
  select rv.clave, p.id, rv.apartamento, rv.canal, rv.entrada, rv.salida, coalesce(rv.noches, rv.salida - rv.entrada), round(rv.total, 2),
         replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')
    from privado.prop_propietarios p
    join privado.icnea_reservas_cuentan rv on rv.apartamento = any (p.pisos)
   where p.activo and not (coalesce(cfg->'fac_fuera', '[]'::jsonb) ? p.id)
     and rv.desaparecida is null and rv.estado in ('confirmed', 'pre_paid') and not coalesce(rv.propietario, false)
     and rv.salida >= desde and rv.entrada <= hoy + dias and coalesce(rv.total, 0) > 0
  on conflict (reserva) do nothing;
  get diagnostics nb = row_count;
  update privado.fac_estancias e set entrada = rv.entrada, salida = rv.salida, noches = coalesce(rv.noches, rv.salida - rv.entrada),
         total = round(rv.total, 2), actualizado = now()
    from privado.icnea_reservas_cuentan rv
   where rv.clave = e.reserva and e.estado = 'abierta' and rv.desaparecida is null and coalesce(rv.total, 0) > 0
     and (e.entrada, e.salida, e.total) is distinct from (rv.entrada, rv.salida, round(rv.total, 2));
  update privado.fac_estancias e set estado = 'anulada', actualizado = now()
   where e.estado = 'abierta'
     and exists (select 1 from privado.icnea_reservas r where r.clave = e.reserva
                  and (r.desaparecida is not null or r.estado not in ('confirmed', 'pre_paid') or coalesce(r.total, 0) <= 0));
  get diagnostics na = row_count;
  update privado.fac_facturas f set estado = 'anulada', anulada = now(), motivo = 'reserva cancelada antes de facturar'
   where f.estado = 'borrador' and exists (select 1 from privado.fac_estancias e where e.reserva = f.reserva and e.estado = 'anulada');
  reg := privado.fac_registro_icnea();          -- datos del registro del huésped en ICNEA (si falla, se sigue)
  for rr in select reserva from privado.fac_estancias where estado = 'abierta' and entrada <= hoy order by entrada, id loop
    ne := ne + privado.fac_facturar_estancia(rr.reserva);
  end loop;
  ne := ne + coalesce((reg->>'emitidas')::int, 0);   -- las que salen al poner los datos del registro
  if ne > 0 then
    insert into rec_notas (de, para, texto, importante, tipo)
    values ('Code', 'Claude', '🧾 FACTURAS A HUÉSPEDES: hay ' || ne || ' factura(s) nueva(s) emitidas a nombre del propietario. Avisa a cada huésped de que ya tiene su factura en su enlace (select * from privado.fac_por_enviar) y márcalo con select privado.fac_aviso_lista(reserva). Regla R-10.12-FACTURAS-HUESPEDES.', false, 'nota');
  end if;
  return jsonb_build_object('nuevas', nb, 'anuladas', na, 'emitidas', ne, 'registro', reg);
end $f$;
revoke all on function privado.fac_preparar() from public, anon, authenticated;

-- ── 3) a quién mandar el enlace (se añaden columnas al final) ──
create or replace view privado.fac_pedir_datos as
  select e.reserva, e.piso, e.canal, r.idioma, e.entrada, e.salida, e.total,
         e.total > coalesce((a.valor->>'fac_simplificada_max')::numeric, 400) as obligatorio, e.aviso_datos,
         (a.valor->>'fac_url') || '#t=' || e.token as enlace,
         e.huesped is not null as tiene_datos, e.datos_por as datos_de
    from privado.fac_estancias e cross join (select valor from ajustes where clave = 'propietarios_app') a
    left join privado.icnea_reservas r on r.clave = e.reserva
   where e.estado = 'abierta' and e.entrada <= (now() at time zone 'Europe/Madrid')::date + 1
     and (e.aviso_datos is null or e.huesped is null)
   order by e.entrada;

-- ── 4) la página del huésped sabe de dónde vienen los datos ──
create or replace function public.factura_estancia(p_t text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare e privado.fac_estancias; f privado.fac_facturas; cfg jsonb;
begin
  if coalesce(p_t, '') !~ '^[a-f0-9]{64}$' then return jsonb_build_object('error', 'no_vale'); end if;
  select valor into cfg from ajustes where clave = 'propietarios_app';
  select * into e from privado.fac_estancias where token = p_t;
  if not found then
    select * into f from privado.fac_facturas where token = p_t and estado in ('emitida', 'anulada') and emitida is not null;
    if not found then return jsonb_build_object('error', 'no_vale'); end if;
    return jsonb_build_object('modo', 'factura', 'facturas', jsonb_build_array(privado.fac_json(f.id)),
      'vf', jsonb_build_object('modo', cfg->>'vf_modo', 'qr', cfg->>'vf_qr'));
  end if;
  return jsonb_build_object('modo', 'estancia', 'estado', e.estado, 'piso', e.piso, 'entrada', e.entrada, 'salida', e.salida, 'noches', e.noches,
    'total', e.total, 'obligatorio', e.total > coalesce((cfg->>'fac_simplificada_max')::numeric, 400),
    'datos', case when e.estado = 'abierta' then e.huesped end,
    'datos_de', case when e.estado = 'abierta' and e.huesped is not null then case when e.datos_por = 'registro' then 'registro' else 'huesped' end end,
    'facturas', (select coalesce(jsonb_agg(privado.fac_json(f2.id) order by f2.rectifica_id nulls first, f2.id), '[]'::jsonb)
                   from privado.fac_facturas f2 where f2.reserva = e.reserva and f2.estado in ('emitida', 'anulada') and f2.emitida is not null),
    'vf', jsonb_build_object('modo', cfg->>'vf_modo', 'qr', cfg->>'vf_qr'));
end $f$;
revoke all on function public.factura_estancia(text) from public;
grant execute on function public.factura_estancia(text) to anon, authenticated;
