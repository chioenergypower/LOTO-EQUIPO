-- 94 · Facturas a huéspedes, versión 2 (pedido de Chio 10/12/2026)
-- · Blossom y Suite Avalanch también entran (fac_fuera vacío).
-- · Titulares por propietario (privado.fac_titulares): uno o varios con su %; Blossom = 4 cotitulares al 25 %
--   (una factura por cotitular, cada una con su serie BLOSSOM1..4). Suite Avalanch = la sociedad.
-- · La factura se hace el día de LLEGADA (Chio): estancia preparada 3 días antes con su enlace para que el
--   huésped deje sus datos; ese mismo enlace luego enseña la factura.
-- · Más de 400 € = completa y necesita los datos del huésped; con datos, siempre completa.
-- · Rectificativas por diferencias (R1 / R5) con serie propia «…R».
-- · VeriFactu: registro de alta por factura con la huella oficial SHA-256 encadenada por NIF del emisor
--   (formato AEAT comprobado con su ejemplo). El envío a la AEAT queda «pendiente» (falta certificado).
-- Nada se borra: los 13 borradores de la versión 1 pasan a «anulada» (nunca se emitieron).

update ajustes set valor = valor || jsonb_build_object('fac_fuera', '[]'::jsonb, 'fac_crear_dias', 3, 'vf_modo', 'preparado',
  'vf_qr', 'https://www2.agenciatributaria.gob.es/wlpl/TIKE-CONT/ValidarQR') where clave = 'propietarios_app';

create table if not exists privado.fac_titulares (
  id bigserial primary key,
  propietario text not null references privado.prop_propietarios(id),
  orden int not null default 1,
  nombre text not null, nif text not null,
  direccion text not null default '', cp text not null default '', municipio text not null default '', provincia text not null default '', pais text not null default 'ES',
  pct numeric(6,3) not null default 100 check (pct > 0 and pct <= 100),
  serie text not null unique, activo boolean not null default true, holded_id text,
  por text not null default 'chio', actualizado timestamptz not null default now(),
  unique (propietario, orden));
alter table privado.fac_titulares enable row level security;

create table if not exists privado.fac_estancias (
  id bigserial unique,
  reserva text primary key,
  propietario text not null references privado.prop_propietarios(id),
  piso text not null, canal text,
  entrada date not null, salida date not null, noches int not null, total numeric(10,2) not null,
  token text not null unique,
  huesped jsonb, datos_en timestamptz, datos_por text,
  aviso_datos timestamptz, aviso_lista timestamptz,
  estado text not null default 'abierta' check (estado in ('abierta', 'facturada', 'anulada')),
  creado timestamptz not null default now(), actualizado timestamptz not null default now());
create index if not exists fac_estancias_prop on privado.fac_estancias (propietario, entrada);
alter table privado.fac_estancias enable row level security;

alter table privado.fac_facturas add column if not exists titular_id bigint references privado.fac_titulares(id);
alter table privado.fac_facturas add column if not exists pct numeric(6,3);
alter table privado.fac_facturas add column if not exists tipo_vf text;
alter table privado.fac_facturas add column if not exists rectifica_id bigint references privado.fac_facturas(id);
drop index if exists privado.fac_facturas_reserva;
update privado.fac_facturas set estado = 'anulada', anulada = now(), motivo = 'borrador de la versión 1, rehecho con sql/94 (factura al llegar, por titular)'
 where estado = 'borrador' and titular_id is null;
create unique index if not exists fac_facturas_reserva_tit on privado.fac_facturas (reserva, titular_id) where estado <> 'anulada' and rectifica_id is null;

create table if not exists privado.vf_cadena (nif text primary key, ultimo bigint, huella text);
alter table privado.vf_cadena enable row level security;
create table if not exists privado.vf_registros (
  id bigserial primary key,
  factura_id bigint not null references privado.fac_facturas(id),
  tipo text not null check (tipo in ('alta', 'anulacion')),
  nif text not null, num_serie text not null, fecha_exp date not null, tipo_factura text,
  cuota numeric(10,2), importe numeric(10,2),
  huella text not null, huella_ant text, gen text not null, cadena text not null,
  estado text not null default 'pendiente' check (estado in ('pendiente', 'enviado', 'correcto', 'aceptado_errores', 'incorrecto', 'no_enviar')),
  respuesta jsonb, creado timestamptz not null default now(), enviado timestamptz);
create index if not exists vf_registros_fac on privado.vf_registros (factura_id);
alter table privado.vf_registros enable row level security;

-- ── comprobaciones ──
create or replace function privado.fac_tit_ok(p_nombre text, p_nif text, p_dir text, p_cp text, p_mun text, p_prov text) returns boolean
language sql immutable as $f$
  select length(trim(coalesce(p_nombre, ''))) >= 3 and privado.fac_nif_ok(p_nif) and length(trim(coalesce(p_dir, ''))) >= 5
     and trim(coalesce(p_cp, '')) ~ '^[0-9]{5}$' and length(trim(coalesce(p_mun, ''))) >= 2 and length(trim(coalesce(p_prov, ''))) >= 2
$f$;

create or replace function privado.fac_fiscal_ok(p_prop text) returns boolean
language sql stable as $f$
  select exists (select 1 from privado.fac_titulares t where t.propietario = p_prop and t.activo)
     and not exists (select 1 from privado.fac_titulares t where t.propietario = p_prop and t.activo
                      and not privado.fac_tit_ok(t.nombre, t.nif, t.direccion, t.cp, t.municipio, t.provincia))
     and (select sum(t.pct) from privado.fac_titulares t where t.propietario = p_prop and t.activo) = 100
$f$;

-- ── VeriFactu: registro de alta con la huella oficial ──
create or replace function privado.vf_alta(p_id bigint) returns text
language plpgsql security definer set search_path to 'public', 'privado', 'extensions' as $f$
declare f privado.fac_facturas; c privado.vf_cadena; v_nif text; g text; cad text; h text; t timestamptz := clock_timestamp(); s int; v_reg bigint;
begin
  select * into f from privado.fac_facturas where id = p_id;
  v_nif := f.emisor->>'nif';
  insert into privado.vf_cadena (nif) values (v_nif) on conflict do nothing;
  select * into c from privado.vf_cadena where nif = v_nif for update;
  s := extract(epoch from ((t at time zone 'Europe/Madrid') - (t at time zone 'UTC')))::int;
  g := to_char(t at time zone 'Europe/Madrid', 'YYYY-MM-DD"T"HH24:MI:SS') || case when s < 0 then '-' else '+' end
       || to_char(abs(s) / 3600, 'FM00') || ':' || to_char((abs(s) % 3600) / 60, 'FM00');
  cad := 'IDEmisorFactura=' || v_nif || '&NumSerieFactura=' || f.codigo || '&FechaExpedicionFactura=' || to_char(f.fecha_exp, 'DD-MM-YYYY')
      || '&TipoFactura=' || f.tipo_vf || '&CuotaTotal=' || to_char(f.iva, 'FM999999990.00') || '&ImporteTotal=' || to_char(f.total, 'FM999999990.00')
      || '&Huella=' || coalesce(c.huella, '') || '&FechaHoraHusoGenRegistro=' || g;
  h := upper(encode(digest(cad, 'sha256'), 'hex'));
  insert into privado.vf_registros (factura_id, tipo, nif, num_serie, fecha_exp, tipo_factura, cuota, importe, huella, huella_ant, gen, cadena)
  values (p_id, 'alta', v_nif, f.codigo, f.fecha_exp, f.tipo_vf, f.iva, f.total, h, c.huella, g, cad) returning id into v_reg;
  update privado.vf_cadena set huella = h, ultimo = v_reg where nif = v_nif;
  update privado.fac_facturas set huella = h, huella_ant = c.huella where id = p_id;
  return h;
end $f$;

-- ── emitir una factura (o rectificativa) en borrador ──
create or replace function privado.fac_emitir(p_id bigint) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado', 'extensions' as $f$
declare f privado.fac_facturas; o privado.fac_facturas; pr privado.prop_propietarios; t privado.fac_titulares; c privado.fac_contador;
        y int; n int; cod text; cfg jsonb; v_serie text; d jsonb;
begin
  select * into f from privado.fac_facturas where id = p_id for update;
  if not found or f.estado <> 'borrador' then return jsonb_build_object('ok', false, 'motivo', 'no_borrador'); end if;
  select * into pr from privado.prop_propietarios where id = f.propietario;
  if not pr.facturas_activas then return jsonb_build_object('ok', false, 'motivo', 'no_activas'); end if;
  select * into t from privado.fac_titulares where id = f.titular_id;
  if not found or not privado.fac_tit_ok(t.nombre, t.nif, t.direccion, t.cp, t.municipio, t.provincia) then
    return jsonb_build_object('ok', false, 'motivo', 'faltan_datos_propietario');
  end if;
  if f.rectifica_id is not null then
    select * into o from privado.fac_facturas where id = f.rectifica_id;
    if o.estado <> 'emitida' then return jsonb_build_object('ok', false, 'motivo', 'original_no_emitida'); end if;
    d := o.destinatario;
  else
    d := f.destinatario;
    if f.tipo = 'completa' and (d is null or length(coalesce(d->>'nombre', '')) < 3 or length(coalesce(d->>'nif', '')) < 5
        or length(coalesce(d->>'direccion', '')) < 5) then
      return jsonb_build_object('ok', false, 'motivo', 'faltan_datos_huesped');
    end if;
  end if;
  select valor into cfg from ajustes where clave = 'propietarios_app';
  y := extract(year from (now() at time zone 'Europe/Madrid'))::int;
  v_serie := t.serie || case when f.rectifica_id is not null then 'R' else '' end;
  insert into privado.fac_contador (serie, anio) values (v_serie, y) on conflict do nothing;
  select * into c from privado.fac_contador where serie = v_serie and anio = y for update;
  n := c.ultimo + 1;
  cod := v_serie || '-' || y || '-' || lpad(n::text, 4, '0');
  update privado.fac_contador set ultimo = n where serie = v_serie and anio = y;
  update privado.fac_facturas set estado = 'emitida', serie = v_serie, anio = y, numero = n, codigo = cod,
    fecha_exp = (now() at time zone 'Europe/Madrid')::date, emitida = now(), destinatario = d,
    tipo_vf = case when f.rectifica_id is not null then (case when f.tipo = 'simplificada' then 'R5' else 'R1' end)
                   when f.tipo = 'simplificada' then 'F2' else 'F1' end,
    emisor = jsonb_build_object('nombre', t.nombre, 'nif', upper(regexp_replace(t.nif, '[^A-Za-z0-9]', '', 'g')), 'direccion', t.direccion,
                                'cp', t.cp, 'municipio', t.municipio, 'provincia', t.provincia, 'pais', t.pais, 'pct', coalesce(f.pct, 100),
                                'tercero', coalesce(cfg->>'fac_emisor_tercero', 'Loto Nevada S.L.')),
    token = replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')
  where id = p_id;
  perform privado.vf_alta(p_id);
  return jsonb_build_object('ok', true, 'codigo', cod);
end $f$;

-- ── datos del huésped (los pone él en su enlace, o Claude recepción) ──
create or replace function privado.fac_datos_huesped(p_reserva text, p jsonb, p_por text default 'Claude') returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare e privado.fac_estancias; v_doc text := upper(regexp_replace(coalesce(p->>'nif', ''), '[^A-Za-z0-9]', '', 'g'));
        v_tipo text := coalesce(nullif(p->>'doc_tipo', ''), 'nif'); v_pais text := upper(trim(coalesce(p->>'pais', 'ES'))); n int;
begin
  select * into e from privado.fac_estancias where reserva = p_reserva for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_vale'); end if;
  if e.estado <> 'abierta' then return jsonb_build_object('ok', false, 'motivo', 'ya_facturada'); end if;
  if length(trim(coalesce(p->>'nombre', ''))) < 3 or length(p->>'nombre') > 120 then return jsonb_build_object('ok', false, 'motivo', 'falta_nombre'); end if;
  if v_tipo not in ('nif', 'pasaporte', 'nif_iva', 'id', 'otro') then return jsonb_build_object('ok', false, 'motivo', 'doc'); end if;
  if v_pais !~ '^[A-Z]{2}$' then return jsonb_build_object('ok', false, 'motivo', 'pais'); end if;
  if length(v_doc) < 5 or length(v_doc) > 20 then return jsonb_build_object('ok', false, 'motivo', 'doc'); end if;
  if v_pais = 'ES' and v_tipo = 'nif' and not privado.fac_nif_ok(v_doc) then return jsonb_build_object('ok', false, 'motivo', 'nif'); end if;
  if length(trim(coalesce(p->>'direccion', ''))) < 5 or length(p->>'direccion') > 200 then return jsonb_build_object('ok', false, 'motivo', 'falta_direccion'); end if;
  if length(trim(coalesce(p->>'cp', ''))) < 3 or length(p->>'cp') > 12 then return jsonb_build_object('ok', false, 'motivo', 'cp'); end if;
  if length(trim(coalesce(p->>'municipio', ''))) < 2 or length(p->>'municipio') > 80 then return jsonb_build_object('ok', false, 'motivo', 'falta_municipio'); end if;
  update privado.fac_estancias set huesped = jsonb_build_object('nombre', trim(p->>'nombre'), 'doc_tipo', v_tipo, 'nif', v_doc, 'pais', v_pais,
      'direccion', trim(p->>'direccion'), 'cp', trim(p->>'cp'), 'municipio', trim(p->>'municipio')),
    datos_en = now(), datos_por = p_por, actualizado = now()
   where reserva = p_reserva;
  n := privado.fac_facturar_estancia(p_reserva);
  return jsonb_build_object('ok', true, 'emitidas', n);
end $f$;

-- ── facturar una estancia (el día de llegada o después) ──
create or replace function privado.fac_facturar_estancia(p_reserva text) returns int
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare e privado.fac_estancias; pr privado.prop_propietarios; cfg jsonb; mx numeric; v_pct numeric; v_tipo text; t record; nt int; i int := 0;
        acum numeric := 0; parte numeric; ne int := 0; x jsonb; v_id bigint; hoy date := (now() at time zone 'Europe/Madrid')::date; d jsonb;
begin
  perform pg_advisory_xact_lock(hashtext('fac:' || p_reserva));
  select * into e from privado.fac_estancias where reserva = p_reserva for update;
  if not found or e.estado <> 'abierta' or e.entrada > hoy then return 0; end if;
  select * into pr from privado.prop_propietarios where id = e.propietario;
  if not pr.facturas_activas or not privado.fac_fiscal_ok(e.propietario) then return 0; end if;
  select valor into cfg from ajustes where clave = 'propietarios_app';
  mx := coalesce((cfg->>'fac_simplificada_max')::numeric, 400); v_pct := coalesce((cfg->>'fac_iva')::numeric, 10);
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

-- ── cada hora: estancias nuevas, al día, anuladas y facturar las que ya han llegado ──
create or replace function privado.fac_preparar() returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare cfg jsonb; desde date; dias int; hoy date := (now() at time zone 'Europe/Madrid')::date; nb int := 0; na int := 0; ne int := 0; rr record;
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
  -- solo se anula si ICNEA dice que la reserva se ha cancelado o ha desaparecido (nunca por un fallo de la sincronización)
  update privado.fac_estancias e set estado = 'anulada', actualizado = now()
   where e.estado = 'abierta'
     and exists (select 1 from privado.icnea_reservas r where r.clave = e.reserva
                  and (r.desaparecida is not null or r.estado not in ('confirmed', 'pre_paid') or coalesce(r.total, 0) <= 0));
  get diagnostics na = row_count;
  update privado.fac_facturas f set estado = 'anulada', anulada = now(), motivo = 'reserva cancelada antes de facturar'
   where f.estado = 'borrador' and exists (select 1 from privado.fac_estancias e where e.reserva = f.reserva and e.estado = 'anulada');
  for rr in select reserva from privado.fac_estancias where estado = 'abierta' and entrada <= hoy order by entrada, id loop
    ne := ne + privado.fac_facturar_estancia(rr.reserva);
  end loop;
  if ne > 0 then
    insert into rec_notas (de, para, texto, importante, tipo)
    values ('Code', 'Claude', '🧾 FACTURAS A HUÉSPEDES: hay ' || ne || ' factura(s) nueva(s) emitidas a nombre del propietario. Avisa a cada huésped de que ya tiene su factura en su enlace (select * from privado.fac_por_enviar) y márcalo con select privado.fac_aviso_lista(reserva). Regla R-10.12-FACTURAS-HUESPEDES.', false, 'nota');
  end if;
  return jsonb_build_object('nuevas', nb, 'anuladas', na, 'emitidas', ne);
end $f$;

-- ── rectificativas (por diferencias) ──
drop view if exists privado.fac_revisar;
create view privado.fac_revisar as
  select e.reserva, e.propietario, e.piso, e.entrada, e.salida, s.facturado,
         case when r.clave is null or r.desaparecida is not null or r.estado not in ('confirmed', 'pre_paid') then 0 else round(r.total, 2) end as ahora,
         case when r.clave is null or r.desaparecida is not null or r.estado not in ('confirmed', 'pre_paid') then 'cancelada' else 'cambia_importe' end as que
    from privado.fac_estancias e
    join (select reserva, sum(total) as facturado from privado.fac_facturas where estado = 'emitida' group by 1) s on s.reserva = e.reserva
    left join privado.icnea_reservas r on r.clave = e.reserva
   where e.estado = 'facturada'
     and s.facturado <> case when r.clave is null or r.desaparecida is not null or r.estado not in ('confirmed', 'pre_paid') then 0 else round(r.total, 2) end;

create or replace function privado.fac_rectificar(p_reserva text, p_motivo text default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v record; o privado.fac_facturas; nt int; i int := 0; acum numeric := 0; parte numeric; dif numeric; v_id bigint; ne int := 0; x jsonb; b record;
begin
  perform pg_advisory_xact_lock(hashtext('fac:' || p_reserva));
  if exists (select 1 from privado.fac_facturas where reserva = p_reserva and estado = 'borrador' and rectifica_id is not null) then
    for b in select id from privado.fac_facturas where reserva = p_reserva and estado = 'borrador' and rectifica_id is not null order by id loop
      x := privado.fac_emitir(b.id); if not (x->>'ok')::boolean then return x; end if; ne := ne + 1;
    end loop;
    return jsonb_build_object('ok', true, 'emitidas', ne);
  end if;
  select * into v from privado.fac_revisar where reserva = p_reserva;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'nada_que_rectificar'); end if;
  dif := v.ahora - v.facturado;
  select count(*) into nt from privado.fac_facturas where reserva = p_reserva and estado = 'emitida' and rectifica_id is null;
  for o in select * from privado.fac_facturas where reserva = p_reserva and estado = 'emitida' and rectifica_id is null order by coalesce(pct, 100), titular_id loop
    i := i + 1;
    parte := case when i = nt then dif - acum else round(dif * coalesce(o.pct, 100) / 100, 2) end;
    acum := acum + parte;
    insert into privado.fac_facturas (propietario, piso, reserva, entrada, salida, noches, total, iva_pct, base, iva, tipo, titular_id, pct, rectifica_id, motivo)
    values (o.propietario, o.piso, o.reserva, o.entrada, o.salida, o.noches, parte, o.iva_pct,
            parte - round(parte * o.iva_pct / (100 + o.iva_pct), 2), round(parte * o.iva_pct / (100 + o.iva_pct), 2), o.tipo, o.titular_id, o.pct, o.id,
            coalesce(nullif(trim(p_motivo), ''), case v.que when 'cancelada' then 'Anulación de la estancia' else 'Cambio del importe de la estancia' end))
    returning id into v_id;
    x := privado.fac_emitir(v_id);
    if not (x->>'ok')::boolean then return x; end if;
    ne := ne + 1;
  end loop;
  return jsonb_build_object('ok', true, 'emitidas', ne);
end $f$;

-- ── lo que hace Claude recepción ──
create or replace function privado.fac_aviso_datos(p_reserva text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  update privado.fac_estancias set aviso_datos = now() where reserva = p_reserva and estado <> 'anulada';
  return jsonb_build_object('ok', found);
end $f$;

create or replace function privado.fac_aviso_lista(p_reserva text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  update privado.fac_estancias set aviso_lista = now() where reserva = p_reserva and estado = 'facturada';
  if found then update privado.fac_facturas set entregada = coalesce(entregada, now()), entregada_por = coalesce(entregada_por, 'Claude') where reserva = p_reserva and estado = 'emitida'; end if;
  return jsonb_build_object('ok', found);
end $f$;

create or replace function privado.fac_entregada(p_id bigint, p_por text default 'Claude') returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_res text;
begin
  select reserva into v_res from privado.fac_facturas where id = p_id;
  return privado.fac_aviso_lista(v_res);
end $f$;

create or replace function privado.fac_huesped(p_id bigint, p_nombre text, p_nif text, p_direccion text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  return jsonb_build_object('ok', false, 'motivo', 'usa privado.fac_datos_huesped(reserva, datos)');
end $f$;

drop view if exists privado.fac_por_enviar;
drop view if exists privado.fac_falta_huesped;
create view privado.fac_pedir_datos as
  select e.reserva, e.piso, e.canal, r.idioma, e.entrada, e.salida, e.total,
         e.total > coalesce((a.valor->>'fac_simplificada_max')::numeric, 400) as obligatorio, e.aviso_datos,
         (a.valor->>'fac_url') || '#t=' || e.token as enlace
    from privado.fac_estancias e cross join (select valor from ajustes where clave = 'propietarios_app') a
    left join privado.icnea_reservas r on r.clave = e.reserva
   where e.estado = 'abierta' and e.huesped is null and e.entrada <= (now() at time zone 'Europe/Madrid')::date + 1
   order by e.entrada;
create view privado.fac_falta_huesped as
  select e.reserva, e.piso, e.canal, e.entrada, e.salida, e.total, e.aviso_datos, p.facturas_activas
    from privado.fac_estancias e join privado.prop_propietarios p on p.id = e.propietario
   cross join (select valor from ajustes where clave = 'propietarios_app') a
   where e.estado = 'abierta' and e.huesped is null and e.entrada <= (now() at time zone 'Europe/Madrid')::date
     and e.total > coalesce((a.valor->>'fac_simplificada_max')::numeric, 400)
   order by e.entrada;
create view privado.fac_por_enviar as
  select e.reserva, e.piso, e.canal, r.idioma, e.entrada, e.salida, e.total,
         (select string_agg(f.codigo, ' · ' order by f.codigo) from privado.fac_facturas f where f.reserva = e.reserva and f.estado = 'emitida') as codigos,
         (a.valor->>'fac_url') || '#t=' || e.token as enlace
    from privado.fac_estancias e cross join (select valor from ajustes where clave = 'propietarios_app') a
    left join privado.icnea_reservas r on r.clave = e.reserva
   where e.estado = 'facturada' and e.aviso_lista is null
   order by e.entrada;

-- ── la factura en JSON (página del huésped) ──
create or replace function privado.fac_json(p_id bigint) returns jsonb
language sql stable security definer set search_path to 'public', 'privado' as $f$
  select jsonb_build_object('codigo', f.codigo, 'tipo', f.tipo, 'tipo_vf', f.tipo_vf, 'estado', f.estado, 'fecha', f.fecha_exp, 'piso', f.piso,
    'entrada', f.entrada, 'salida', f.salida, 'noches', f.noches, 'base', f.base, 'iva_pct', f.iva_pct, 'iva', f.iva, 'total', f.total,
    'pct', coalesce(f.pct, 100), 'emisor', f.emisor, 'destinatario', case when f.tipo = 'completa' then f.destinatario end,
    'huella', left(f.huella, 16), 'motivo', case when f.rectifica_id is not null then f.motivo end,
    'rectifica', case when f.rectifica_id is not null then (select jsonb_build_object('codigo', o.codigo, 'fecha', o.fecha_exp) from privado.fac_facturas o where o.id = f.rectifica_id) end)
  from privado.fac_facturas f where f.id = p_id
$f$;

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
    'facturas', (select coalesce(jsonb_agg(privado.fac_json(f2.id) order by f2.rectifica_id nulls first, f2.id), '[]'::jsonb)
                   from privado.fac_facturas f2 where f2.reserva = e.reserva and f2.estado in ('emitida', 'anulada') and f2.emitida is not null),
    'vf', jsonb_build_object('modo', cfg->>'vf_modo', 'qr', cfg->>'vf_qr'));
end $f$;

create or replace function public.factura_datos(p_t text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_res text;
begin
  if coalesce(p_t, '') !~ '^[a-f0-9]{64}$' then return jsonb_build_object('ok', false, 'motivo', 'no_vale'); end if;
  select reserva into v_res from privado.fac_estancias where token = p_t;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_vale'); end if;
  return privado.fac_datos_huesped(v_res, p, 'huesped');
end $f$;

create or replace function public.factura_ver(p_t text) returns jsonb
language sql stable security definer set search_path to 'public', 'privado' as $f$ select public.factura_estancia(p_t) $f$;

-- ── app del propietario ──
create or replace function public.prop_facturas(p_k text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare pr privado.prop_propietarios; cfg jsonb; mx numeric; nt int; t1 privado.fac_titulares; hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  pr := privado._prop(p_k);
  select valor into cfg from ajustes where clave = 'propietarios_app';
  mx := coalesce((cfg->>'fac_simplificada_max')::numeric, 400);
  select count(*) into nt from privado.fac_titulares t where t.propietario = pr.id and t.activo;
  select * into t1 from privado.fac_titulares t where t.propietario = pr.id and t.activo order by orden limit 1;
  return jsonb_build_object(
    'activas', pr.facturas_activas, 'fuera', coalesce(cfg->'fac_fuera', '[]'::jsonb) ? pr.id, 'serie', pr.serie,
    'editable', nt <= 1,
    'fiscal', case when t1.id is null then null else jsonb_build_object('nombre', t1.nombre, 'nif', t1.nif, 'direccion', t1.direccion,
              'cp', t1.cp, 'municipio', t1.municipio, 'provincia', t1.provincia, 'actualizado', t1.actualizado) end,
    'titulares', (select coalesce(jsonb_agg(jsonb_build_object('nombre', t.nombre, 'nif', t.nif, 'direccion', t.direccion, 'cp', t.cp,
                    'municipio', t.municipio, 'provincia', t.provincia, 'pct', t.pct, 'serie', t.serie) order by t.orden), '[]'::jsonb)
                  from privado.fac_titulares t where t.propietario = pr.id and t.activo),
    'fiscal_ok', privado.fac_fiscal_ok(pr.id),
    'facturas', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'piso', e.piso, 'entrada', e.entrada, 'salida', e.salida, 'noches', e.noches,
        'total', coalesce(s.total, e.total), 'base', coalesce(s.base, e.total - round(e.total * 10 / 110, 2)), 'iva', coalesce(s.iva, round(e.total * 10 / 110, 2)),
        'tipo', coalesce(s.tipo, case when e.huesped is not null or e.total > mx then 'completa' else 'simplificada' end),
        'estado', case e.estado when 'facturada' then 'emitida' else 'borrador' end,
        'codigo', s.codigos, 'fecha', s.fecha, 'llega', e.entrada > hoy, 'datos', e.huesped is not null,
        'falta_huesped', e.estado = 'abierta' and e.huesped is null and e.total > mx and e.entrada <= hoy,
        'rect', coalesce(s.rect, 0), 'enviada', e.aviso_lista is not null,
        't', case when e.estado = 'facturada' then e.token end)
      order by e.entrada desc, e.id desc), '[]'::jsonb)
      from privado.fac_estancias e
      left join lateral (select sum(f.total) total, sum(f.base) base, sum(f.iva) iva, max(f.tipo) tipo, max(f.fecha_exp) fecha,
                                string_agg(f.codigo, ' · ' order by f.codigo) filter (where f.rectifica_id is null) codigos,
                                count(*) filter (where f.rectifica_id is not null) rect
                           from privado.fac_facturas f where f.reserva = e.reserva and f.estado = 'emitida') s on true
     where e.propietario = pr.id and e.estado <> 'anulada'));
end $f$;

create or replace function public.prop_fiscal_guardar(p_k text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare pr privado.prop_propietarios; v_nif text := upper(regexp_replace(coalesce(p->>'nif', ''), '[^A-Za-z0-9]', '', 'g')); nt int;
begin
  pr := privado._prop(p_k);
  select count(*) into nt from privado.fac_titulares where propietario = pr.id and activo;
  if nt > 1 then return jsonb_build_object('ok', false, 'motivo', 'varios_titulares'); end if;
  if length(trim(coalesce(p->>'nombre', ''))) < 5 then return jsonb_build_object('ok', false, 'motivo', 'falta_nombre'); end if;
  if not privado.fac_nif_ok(v_nif) then return jsonb_build_object('ok', false, 'motivo', 'nif'); end if;
  if length(trim(coalesce(p->>'direccion', ''))) < 5 then return jsonb_build_object('ok', false, 'motivo', 'falta_direccion'); end if;
  if trim(coalesce(p->>'cp', '')) !~ '^[0-9]{5}$' then return jsonb_build_object('ok', false, 'motivo', 'cp'); end if;
  if length(trim(coalesce(p->>'municipio', ''))) < 2 or length(trim(coalesce(p->>'provincia', ''))) < 2 then return jsonb_build_object('ok', false, 'motivo', 'falta_municipio'); end if;
  insert into privado.fac_titulares (propietario, orden, nombre, nif, direccion, cp, municipio, provincia, pct, serie, por)
  values (pr.id, 1, trim(p->>'nombre'), v_nif, trim(p->>'direccion'), trim(p->>'cp'), trim(p->>'municipio'), trim(p->>'provincia'), 100, pr.serie, 'propietario')
  on conflict (propietario, orden) do update set nombre = excluded.nombre, nif = excluded.nif, direccion = excluded.direccion, cp = excluded.cp,
    municipio = excluded.municipio, provincia = excluded.provincia, actualizado = now(), por = 'propietario';
  insert into rec_notas (de, para, apartamento, texto, importante, tipo)
  values ('propietario', 'Claude', pr.pisos[1], '🧾 El propietario de ' || pr.nombre || ' ha cambiado sus datos para las facturas en su app. Díselo a Chio en «Decisiones».', false, 'nota');
  return jsonb_build_object('ok', true);
end $f$;

-- ── panel de Chio ──
create or replace function public.chio_propietarios(p_k text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare cfg jsonb; mx numeric; hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  perform _chio(p_k);
  select valor into cfg from ajustes where clave = 'propietarios_app';
  mx := coalesce((cfg->>'fac_simplificada_max')::numeric, 400);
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
               from privado.prop_documentos x where x.propietario = p.id and x.visible),
      'fac', jsonb_build_object('activas', p.facturas_activas, 'fuera', coalesce(cfg->'fac_fuera', '[]'::jsonb) ? p.id, 'serie', p.serie,
               'fiscal_ok', privado.fac_fiscal_ok(p.id),
               'titulares', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'orden', t.orden, 'nombre', t.nombre, 'nif', t.nif, 'direccion', t.direccion,
                     'cp', t.cp, 'municipio', t.municipio, 'provincia', t.provincia, 'pct', t.pct, 'serie', t.serie, 'por', t.por,
                     'ok', privado.fac_tit_ok(t.nombre, t.nif, t.direccion, t.cp, t.municipio, t.provincia)) order by t.orden), '[]'::jsonb)
                   from privado.fac_titulares t where t.propietario = p.id and t.activo),
               'borradores', (select count(*) from privado.fac_estancias e where e.propietario = p.id and e.estado = 'abierta'),
               'sin_datos', (select count(*) from privado.fac_estancias e where e.propietario = p.id and e.estado = 'abierta' and e.huesped is null and e.entrada <= hoy + 1),
               'falta_huesped', (select count(*) from privado.fac_estancias e where e.propietario = p.id and e.estado = 'abierta' and e.huesped is null and e.entrada <= hoy and e.total > mx),
               'emitidas', (select count(*) from privado.fac_facturas f where f.propietario = p.id and f.estado = 'emitida'),
               'por_enviar', (select count(*) from privado.fac_estancias e where e.propietario = p.id and e.estado = 'facturada' and e.aviso_lista is null),
               'revisar', (select count(*) from privado.fac_revisar v where v.propietario = p.id),
               'revisar_lista', (select coalesce(jsonb_agg(jsonb_build_object('reserva', v.reserva, 'piso', v.piso, 'entrada', v.entrada, 'salida', v.salida,
                     'facturado', v.facturado, 'ahora', v.ahora, 'que', v.que) order by v.entrada), '[]'::jsonb) from privado.fac_revisar v where v.propietario = p.id)))
    order by p.nombre), '[]'::jsonb) from privado.prop_propietarios p where p.activo));
end $f$;

create or replace function public.chio_prop_hacer(p_k text, p_que text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_id text := p->>'id'; v_pr privado.prop_propietarios; v_tipo text; v_piso text; v_nif text; cfg jsonb; x jsonb; v_tid bigint; nt int;
begin
  perform _chio(p_k);
  select * into v_pr from privado.prop_propietarios where id = v_id;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  if p_que = 'enlace' then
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
    update privado.prop_documentos set visible = false
     where id = (p->>'doc')::bigint and propietario = v_id and visible and firmado is null;
    if not found then return jsonb_build_object('ok', false, 'motivo', 'no_se_puede'); end if;
    return jsonb_build_object('ok', true);
  elsif p_que = 'fiscal' then
    v_nif := upper(regexp_replace(coalesce(p->>'nif', ''), '[^A-Za-z0-9]', '', 'g'));
    if length(trim(coalesce(p->>'nombre', ''))) < 3 then return jsonb_build_object('ok', false, 'motivo', 'falta_nombre'); end if;
    if not privado.fac_nif_ok(v_nif) then return jsonb_build_object('ok', false, 'motivo', 'nif'); end if;
    if length(trim(coalesce(p->>'direccion', ''))) < 5 then return jsonb_build_object('ok', false, 'motivo', 'falta_direccion'); end if;
    if trim(coalesce(p->>'cp', '')) !~ '^[0-9]{5}$' then return jsonb_build_object('ok', false, 'motivo', 'cp'); end if;
    if length(trim(coalesce(p->>'municipio', ''))) < 2 or length(trim(coalesce(p->>'provincia', ''))) < 2 then return jsonb_build_object('ok', false, 'motivo', 'falta_municipio'); end if;
    v_tid := nullif(p->>'tid', '')::bigint;
    if v_tid is not null then
      update privado.fac_titulares set nombre = trim(p->>'nombre'), nif = v_nif, direccion = trim(p->>'direccion'), cp = trim(p->>'cp'),
        municipio = trim(p->>'municipio'), provincia = trim(p->>'provincia'), actualizado = now(), por = 'chio'
       where id = v_tid and propietario = v_id;
      if not found then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
    else
      select count(*) into nt from privado.fac_titulares where propietario = v_id and activo;
      if nt > 1 then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
      insert into privado.fac_titulares (propietario, orden, nombre, nif, direccion, cp, municipio, provincia, pct, serie, por)
      values (v_id, 1, trim(p->>'nombre'), v_nif, trim(p->>'direccion'), trim(p->>'cp'), trim(p->>'municipio'), trim(p->>'provincia'), 100, v_pr.serie, 'chio')
      on conflict (propietario, orden) do update set nombre = excluded.nombre, nif = excluded.nif, direccion = excluded.direccion, cp = excluded.cp,
        municipio = excluded.municipio, provincia = excluded.provincia, actualizado = now(), por = 'chio';
    end if;
    return jsonb_build_object('ok', true);
  elsif p_que = 'facturas' then
    select valor into cfg from ajustes where clave = 'propietarios_app';
    if coalesce((p->>'si')::boolean, false) then
      if coalesce(cfg->'fac_fuera', '[]'::jsonb) ? v_id then return jsonb_build_object('ok', false, 'motivo', 'fuera'); end if;
      if not privado.fac_fiscal_ok(v_id) then return jsonb_build_object('ok', false, 'motivo', 'faltan_datos_propietario'); end if;
      update privado.prop_propietarios set facturas_activas = true where id = v_id;
      x := privado.fac_preparar();
      return jsonb_build_object('ok', true) || x;
    else
      update privado.prop_propietarios set facturas_activas = false where id = v_id;
      return jsonb_build_object('ok', true);
    end if;
  elsif p_que = 'rectificar' then
    if not exists (select 1 from privado.fac_estancias e where e.reserva = p->>'reserva' and e.propietario = v_id) then
      return jsonb_build_object('ok', false, 'motivo', 'datos');
    end if;
    return privado.fac_rectificar(p->>'reserva', p->>'motivo');
  end if;
  raise exception 'no_se_que';
end $f$;

-- ── permisos ──
revoke all on function privado.fac_tit_ok(text, text, text, text, text, text), privado.vf_alta(bigint), privado.fac_datos_huesped(text, jsonb, text),
  privado.fac_facturar_estancia(text), privado.fac_rectificar(text, text), privado.fac_aviso_datos(text), privado.fac_aviso_lista(text),
  privado.fac_json(bigint), privado.fac_emitir(bigint), privado.fac_preparar(), privado.fac_entregada(bigint, text),
  privado.fac_huesped(bigint, text, text, text) from public, anon, authenticated;
revoke all on function public.factura_estancia(text), public.factura_datos(text, jsonb), public.factura_ver(text) from public;
grant execute on function public.factura_estancia(text), public.factura_datos(text, jsonb), public.factura_ver(text) to anon, authenticated;
revoke all on privado.fac_revisar, privado.fac_pedir_datos, privado.fac_falta_huesped, privado.fac_por_enviar from public, anon, authenticated;
