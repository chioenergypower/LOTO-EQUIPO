-- 93 · Facturas a los huéspedes, a nombre de cada propietario (Loto las expide en su nombre y por su cuenta, art. 5 RD 1619/2012).
--      Pedido de Chio el 10/12/2026: «la factura la genera nuestra app»; datos del huésped SOLO dentro de la factura (más de 400 €).
--
--  · Cada estancia terminada desde el 01/12/2026 (IVA 10 %) de un piso de propietario → un BORRADOR (sin número).
--  · Solo se EMITE (número correlativo de su serie, fecha y huella encadenada) cuando Chio activa las facturas de ese
--    propietario en su panel y están sus datos fiscales (los escribe él en su app o Chio en el panel).
--  · Hasta 400 € IVA incluido → factura simplificada (art. 4.1.a y 7). Más de 400 € → factura completa (art. 6):
--    hacen falta nombre, NIF y domicilio del huésped; los pone Claude recepción con privado.fac_huesped(...).
--  · El huésped la ve en /LOTO-EQUIPO/factura/#t=<enlace>; el propietario, en su app (pestaña «Facturas»).
--  · Una factura emitida no se cambia ni se borra. Si la reserva cambia o se cancela, sale en privado.fac_revisar.
--  · Se quedan fuera (ajuste propietarios_app.fac_fuera): Blossom (4 propietarios) y Suite Avalanch (forma propia).
--  · VeriFactu: obligatorio para personas físicas desde el 01/07/2027 (RDL 15/2025). Ya se guarda la huella encadenada;
--    antes de esa fecha hay que completar el registro y el QR.
-- Aplicado como facturas_93_huespedes_20261210 el 10/12/2026.

alter table privado.prop_propietarios add column if not exists facturas_activas boolean not null default false;
alter table privado.prop_propietarios add column if not exists serie text;
update privado.prop_propietarios set serie = upper(left(regexp_replace(translate(id, 'áéíóúñ', 'aeioun'), '[^a-z0-9]', '', 'g'), 8)) where serie is null;
create unique index if not exists prop_propietarios_serie on privado.prop_propietarios (serie);

update ajustes set valor = valor || jsonb_build_object('fac_desde', '2026-12-01', 'fac_simplificada_max', 400, 'fac_iva', 10,
  'fac_fuera', jsonb_build_array('blossom', 'suite-avalanch'), 'fac_url', 'https://chioenergypower.github.io/LOTO-EQUIPO/factura/',
  'fac_emisor_tercero', 'Loto Nevada S.L.') where clave = 'propietarios_app';

-- Datos fiscales del propietario (titular que factura)
create table if not exists privado.prop_fiscal (
  propietario text primary key references privado.prop_propietarios(id),
  nombre text not null, nif text not null, direccion text not null, cp text not null, municipio text not null, provincia text not null,
  actualizado timestamptz not null default now(), por text not null default 'propietario');
alter table privado.prop_fiscal enable row level security;

create table if not exists privado.fac_contador (serie text, anio int, ultimo int not null default 0, huella text, primary key (serie, anio));
alter table privado.fac_contador enable row level security;

create table if not exists privado.fac_facturas (
  id bigserial primary key,
  propietario text not null references privado.prop_propietarios(id),
  piso text not null,
  reserva text not null,                 -- clave interna de privado.icnea_reservas (huella, no es el número de reserva)
  entrada date not null, salida date not null, noches int not null,
  total numeric(10,2) not null, iva_pct numeric(5,2) not null default 10, base numeric(10,2) not null, iva numeric(10,2) not null,
  tipo text not null check (tipo in ('simplificada', 'completa')),
  estado text not null default 'borrador' check (estado in ('borrador', 'emitida', 'anulada')),
  serie text, anio int, numero int, codigo text unique,
  fecha_exp date, emisor jsonb, destinatario jsonb,   -- destinatario SOLO en las completas (nombre, nif, direccion)
  token text unique, huella text, huella_ant text,
  creado timestamptz not null default now(), emitida timestamptz, entregada timestamptz, entregada_por text,
  anulada timestamptz, motivo text);
create unique index if not exists fac_facturas_reserva on privado.fac_facturas (reserva) where estado <> 'anulada';
create index if not exists fac_facturas_prop on privado.fac_facturas (propietario, salida);
alter table privado.fac_facturas enable row level security;

-- ───────── Comprobaciones ─────────
create or replace function privado.fac_nif_ok(p text) returns boolean
language plpgsql immutable as $f$
declare n text := upper(regexp_replace(coalesce(p, ''), '[^A-Za-z0-9]', '', 'g')); num text;
begin
  if n ~ '^[0-9]{8}[A-Z]$' then num := left(n, 8);
  elsif n ~ '^[XYZ][0-9]{7}[A-Z]$' then num := translate(left(n, 1), 'XYZ', '012') || substr(n, 2, 7);
  elsif n ~ '^[ABCDEFGHJNPQRSUVW][0-9]{7}[0-9A-J]$' then return true;   -- CIF: se acepta la forma
  else return false; end if;
  return substr('TRWAGMYFPDXBNJZSQVHLCKE', (num::bigint % 23)::int + 1, 1) = right(n, 1);
end $f$;

create or replace function privado.fac_fiscal_ok(p_prop text) returns boolean
language sql stable as $f$
  select exists (select 1 from privado.prop_fiscal f where f.propietario = p_prop and length(trim(f.nombre)) >= 5 and privado.fac_nif_ok(f.nif)
                  and length(trim(f.direccion)) >= 5 and trim(f.cp) ~ '^[0-9]{5}$' and length(trim(f.municipio)) >= 2 and length(trim(f.provincia)) >= 2)
$f$;

-- ───────── Emitir (número, fecha, huella) ─────────
create or replace function privado.fac_emitir(p_id bigint) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado', 'extensions' as $f$
declare f privado.fac_facturas; pr privado.prop_propietarios; fi privado.prop_fiscal; c privado.fac_contador; y int; n int; cod text; h text; cfg jsonb;
begin
  select * into f from privado.fac_facturas where id = p_id for update;
  if not found or f.estado <> 'borrador' then return jsonb_build_object('ok', false, 'motivo', 'no_borrador'); end if;
  select * into pr from privado.prop_propietarios where id = f.propietario;
  if not pr.facturas_activas then return jsonb_build_object('ok', false, 'motivo', 'no_activas'); end if;
  if not privado.fac_fiscal_ok(f.propietario) then return jsonb_build_object('ok', false, 'motivo', 'faltan_datos_propietario'); end if;
  if f.tipo = 'completa' and (f.destinatario is null or length(coalesce(f.destinatario->>'nombre', '')) < 3
      or length(coalesce(f.destinatario->>'nif', '')) < 5
      or length(coalesce(f.destinatario->>'direccion', '')) < 5) then
    return jsonb_build_object('ok', false, 'motivo', 'faltan_datos_huesped');
  end if;
  select * into fi from privado.prop_fiscal where propietario = f.propietario;
  select valor into cfg from ajustes where clave = 'propietarios_app';
  y := extract(year from (now() at time zone 'Europe/Madrid'))::int;
  insert into privado.fac_contador (serie, anio) values (pr.serie, y) on conflict do nothing;
  select * into c from privado.fac_contador where serie = pr.serie and anio = y for update;
  n := c.ultimo + 1;
  cod := pr.serie || '-' || y || '-' || lpad(n::text, 4, '0');
  h := encode(digest(concat_ws('|', upper(regexp_replace(fi.nif, '[^A-Za-z0-9]', '', 'g')), cod, (now() at time zone 'Europe/Madrid')::date, f.tipo,
         to_char(f.base, 'FM999999990.00'), to_char(f.iva, 'FM999999990.00'), to_char(f.total, 'FM999999990.00'), coalesce(c.huella, '')), 'sha256'), 'hex');
  update privado.fac_contador set ultimo = n, huella = h where serie = pr.serie and anio = y;
  update privado.fac_facturas set estado = 'emitida', serie = pr.serie, anio = y, numero = n, codigo = cod,
    fecha_exp = (now() at time zone 'Europe/Madrid')::date, emitida = now(),
    emisor = jsonb_build_object('nombre', fi.nombre, 'nif', upper(regexp_replace(fi.nif, '[^A-Za-z0-9]', '', 'g')), 'direccion', fi.direccion,
                                'cp', fi.cp, 'municipio', fi.municipio, 'provincia', fi.provincia,
                                'tercero', coalesce(cfg->>'fac_emisor_tercero', 'Loto Nevada S.L.')),
    token = replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), huella = h, huella_ant = c.huella
  where id = p_id;
  return jsonb_build_object('ok', true, 'codigo', cod);
end $f$;

-- ───────── Preparar borradores y emitir lo que se pueda (lo llama el reloj) ─────────
create or replace function privado.fac_preparar() returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare cfg jsonb; desde date; mx numeric; v_pct numeric; fuera jsonb; nb int := 0; ne int := 0; r record; hoy date := (now() at time zone 'Europe/Madrid')::date; x jsonb;
begin
  select valor into cfg from ajustes where clave = 'propietarios_app';
  desde := coalesce((cfg->>'fac_desde')::date, date '2026-12-01'); mx := coalesce((cfg->>'fac_simplificada_max')::numeric, 400);
  v_pct := coalesce((cfg->>'fac_iva')::numeric, 10); fuera := coalesce(cfg->'fac_fuera', '[]'::jsonb);
  for r in
    select p.id prop, rv.clave, rv.apartamento, rv.entrada, rv.salida, rv.noches, round(rv.total, 2) total
      from privado.prop_propietarios p
      join privado.icnea_reservas_cuentan rv on rv.apartamento = any (p.pisos)
     where p.activo and not (fuera ? p.id)
       and rv.desaparecida is null and rv.estado in ('confirmed', 'pre_paid') and not coalesce(rv.propietario, false)
       and rv.salida >= desde and rv.salida <= hoy and coalesce(rv.total, 0) > 0
       and not exists (select 1 from privado.fac_facturas f where f.reserva = rv.clave and f.estado <> 'anulada')
  loop
    insert into privado.fac_facturas (propietario, piso, reserva, entrada, salida, noches, total, iva_pct, base, iva, tipo)
    values (r.prop, r.apartamento, r.clave, r.entrada, r.salida, coalesce(r.noches, r.salida - r.entrada), r.total, v_pct,
            r.total - round(r.total * v_pct / (100 + v_pct), 2), round(r.total * v_pct / (100 + v_pct), 2),
            case when r.total <= mx then 'simplificada' else 'completa' end);
    nb := nb + 1;
  end loop;
  for r in select f.id from privado.fac_facturas f join privado.prop_propietarios p on p.id = f.propietario
            where f.estado = 'borrador' and p.facturas_activas order by f.salida, f.id loop
    x := privado.fac_emitir(r.id);
    if (x->>'ok')::boolean then ne := ne + 1; end if;
  end loop;
  if ne > 0 then
    insert into rec_notas (de, para, texto, importante, tipo)
    values ('Code', 'Claude', '🧾 FACTURAS A HUÉSPEDES: hay ' || ne || ' factura(s) nueva(s) emitidas a nombre del propietario. Envía a cada huésped su enlace (select * from privado.fac_por_enviar) y márcala con select privado.fac_entregada(id). Regla R-10.12-FACTURAS-HUESPEDES.', false, 'nota');
  end if;
  return jsonb_build_object('borradores', nb, 'emitidas', ne);
end $f$;

-- ───────── Para Claude recepción ─────────
-- Datos del huésped de una factura completa (más de 400 €). Solo aquí dentro se guardan.
create or replace function privado.fac_huesped(p_id bigint, p_nombre text, p_nif text, p_direccion text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare f privado.fac_facturas;
begin
  select * into f from privado.fac_facturas where id = p_id for update;
  if not found or f.estado <> 'borrador' or f.tipo <> 'completa' then return jsonb_build_object('ok', false, 'motivo', 'no_se_puede'); end if;
  if length(trim(coalesce(p_nombre, ''))) < 3 or length(regexp_replace(coalesce(p_nif, ''), '[^A-Za-z0-9]', '', 'g')) < 5 or length(trim(coalesce(p_direccion, ''))) < 5 then
    return jsonb_build_object('ok', false, 'motivo', 'datos');
  end if;
  update privado.fac_facturas set destinatario = jsonb_build_object('nombre', trim(p_nombre), 'nif', upper(regexp_replace(p_nif, '[^A-Za-z0-9]', '', 'g')), 'direccion', trim(p_direccion))
   where id = p_id;
  return privado.fac_emitir(p_id) || jsonb_build_object('guardado', true);
end $f$;

create or replace function privado.fac_entregada(p_id bigint, p_por text default 'Claude') returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  update privado.fac_facturas set entregada = now(), entregada_por = p_por where id = p_id and estado = 'emitida' and entregada is null;
  return jsonb_build_object('ok', found);
end $f$;

create or replace view privado.fac_por_enviar as
  select f.id, f.piso, f.entrada, f.salida, f.total, f.tipo, f.codigo, (select valor->>'fac_url' from ajustes where clave = 'propietarios_app') || '#t=' || f.token as enlace
    from privado.fac_facturas f where f.estado = 'emitida' and f.entregada is null order by f.salida;

create or replace view privado.fac_falta_huesped as
  select f.id, f.piso, f.entrada, f.salida, f.total, p.facturas_activas
    from privado.fac_facturas f join privado.prop_propietarios p on p.id = f.propietario
   where f.estado = 'borrador' and f.tipo = 'completa' and f.destinatario is null order by f.salida;

-- Facturas emitidas cuya reserva ha cambiado de importe o ha desaparecido (hará falta una rectificativa)
create or replace view privado.fac_revisar as
  select f.id, f.codigo, f.piso, f.entrada, f.salida, f.total as facturado, r.total as ahora,
         case when r.clave is null or r.desaparecida is not null then 'cancelada' else 'cambia_importe' end as que
    from privado.fac_facturas f left join privado.icnea_reservas r on r.clave = f.reserva
   where f.estado = 'emitida' and (r.clave is null or r.desaparecida is not null or round(r.total, 2) <> f.total);

-- ───────── Para la página pública de la factura (por enlace) ─────────
create or replace function public.factura_ver(p_t text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare f privado.fac_facturas;
begin
  if coalesce(p_t, '') !~ '^[a-f0-9]{64}$' then return jsonb_build_object('error', 'no_vale'); end if;
  select * into f from privado.fac_facturas where token = p_t and estado in ('emitida', 'anulada');
  if not found then return jsonb_build_object('error', 'no_vale'); end if;
  return jsonb_build_object('codigo', f.codigo, 'tipo', f.tipo, 'estado', f.estado, 'fecha', f.fecha_exp, 'piso', f.piso,
    'entrada', f.entrada, 'salida', f.salida, 'noches', f.noches, 'base', f.base, 'iva_pct', f.iva_pct, 'iva', f.iva, 'total', f.total,
    'emisor', f.emisor, 'destinatario', case when f.tipo = 'completa' then f.destinatario end, 'huella', left(f.huella, 16));
end $f$;

-- ───────── Para la app del propietario ─────────
create or replace function public.prop_facturas(p_k text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare pr privado.prop_propietarios; fi privado.prop_fiscal; cfg jsonb;
begin
  pr := privado._prop(p_k);
  select * into fi from privado.prop_fiscal where propietario = pr.id;
  select valor into cfg from ajustes where clave = 'propietarios_app';
  return jsonb_build_object(
    'activas', pr.facturas_activas, 'fuera', coalesce(cfg->'fac_fuera', '[]'::jsonb) ? pr.id, 'serie', pr.serie,
    'fiscal', case when fi.propietario is null then null else jsonb_build_object('nombre', fi.nombre, 'nif', fi.nif, 'direccion', fi.direccion,
              'cp', fi.cp, 'municipio', fi.municipio, 'provincia', fi.provincia, 'actualizado', fi.actualizado) end,
    'fiscal_ok', privado.fac_fiscal_ok(pr.id),
    'facturas', (select coalesce(jsonb_agg(jsonb_build_object('id', f.id, 'piso', f.piso, 'entrada', f.entrada, 'salida', f.salida, 'noches', f.noches,
        'total', f.total, 'base', f.base, 'iva', f.iva, 'tipo', f.tipo, 'estado', f.estado, 'codigo', f.codigo, 'fecha', f.fecha_exp,
        'falta_huesped', f.tipo = 'completa' and f.destinatario is null and f.estado = 'borrador',
        'enviada', f.entregada is not null, 't', case when f.estado in ('emitida', 'anulada') then f.token end)
      order by f.salida desc, f.id desc), '[]'::jsonb)
      from privado.fac_facturas f where f.propietario = pr.id));
end $f$;

create or replace function public.prop_fiscal_guardar(p_k text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare pr privado.prop_propietarios; v_nif text := upper(regexp_replace(coalesce(p->>'nif', ''), '[^A-Za-z0-9]', '', 'g'));
begin
  pr := privado._prop(p_k);
  if length(trim(coalesce(p->>'nombre', ''))) < 5 then return jsonb_build_object('ok', false, 'motivo', 'falta_nombre'); end if;
  if not privado.fac_nif_ok(v_nif) then return jsonb_build_object('ok', false, 'motivo', 'nif'); end if;
  if length(trim(coalesce(p->>'direccion', ''))) < 5 then return jsonb_build_object('ok', false, 'motivo', 'falta_direccion'); end if;
  if trim(coalesce(p->>'cp', '')) !~ '^[0-9]{5}$' then return jsonb_build_object('ok', false, 'motivo', 'cp'); end if;
  if length(trim(coalesce(p->>'municipio', ''))) < 2 or length(trim(coalesce(p->>'provincia', ''))) < 2 then return jsonb_build_object('ok', false, 'motivo', 'falta_municipio'); end if;
  insert into privado.prop_fiscal (propietario, nombre, nif, direccion, cp, municipio, provincia, actualizado, por)
  values (pr.id, trim(p->>'nombre'), v_nif, trim(p->>'direccion'), trim(p->>'cp'), trim(p->>'municipio'), trim(p->>'provincia'), now(), 'propietario')
  on conflict (propietario) do update set nombre = excluded.nombre, nif = excluded.nif, direccion = excluded.direccion, cp = excluded.cp,
    municipio = excluded.municipio, provincia = excluded.provincia, actualizado = now(), por = 'propietario';
  insert into rec_notas (de, para, apartamento, texto, importante, tipo)
  values ('propietario', 'Claude', pr.pisos[1], '🧾 El propietario de ' || pr.nombre || ' ha puesto sus datos para las facturas en su app. Díselo a Chio: ya puede activar sus facturas en el panel (pestaña «Propietarios»).', false, 'nota');
  return jsonb_build_object('ok', true);
end $f$;

-- ───────── Para el panel de Chio ─────────
create or replace function public.chio_propietarios(p_k text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare cfg jsonb;
begin
  perform _chio(p_k);
  select valor into cfg from ajustes where clave = 'propietarios_app';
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
               'fiscal_ok', privado.fac_fiscal_ok(p.id), 'fiscal_por', (select f.por from privado.prop_fiscal f where f.propietario = p.id),
               'borradores', (select count(*) from privado.fac_facturas f where f.propietario = p.id and f.estado = 'borrador'),
               'falta_huesped', (select count(*) from privado.fac_facturas f where f.propietario = p.id and f.estado = 'borrador' and f.tipo = 'completa' and f.destinatario is null),
               'emitidas', (select count(*) from privado.fac_facturas f where f.propietario = p.id and f.estado = 'emitida'),
               'por_enviar', (select count(*) from privado.fac_facturas f where f.propietario = p.id and f.estado = 'emitida' and f.entregada is null),
               'revisar', (select count(*) from privado.fac_revisar v join privado.fac_facturas f on f.id = v.id where f.propietario = p.id)))
    order by p.nombre), '[]'::jsonb) from privado.prop_propietarios p where p.activo));
end $f$;

create or replace function public.chio_prop_hacer(p_k text, p_que text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_id text := p->>'id'; v_pr privado.prop_propietarios; v_tipo text; v_piso text; v_nif text; cfg jsonb; x jsonb;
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
    -- Chio escribe los datos fiscales del propietario (si los tiene ella)
    v_nif := upper(regexp_replace(coalesce(p->>'nif', ''), '[^A-Za-z0-9]', '', 'g'));
    if length(trim(coalesce(p->>'nombre', ''))) < 5 then return jsonb_build_object('ok', false, 'motivo', 'falta_nombre'); end if;
    if not privado.fac_nif_ok(v_nif) then return jsonb_build_object('ok', false, 'motivo', 'nif'); end if;
    if length(trim(coalesce(p->>'direccion', ''))) < 5 then return jsonb_build_object('ok', false, 'motivo', 'falta_direccion'); end if;
    if trim(coalesce(p->>'cp', '')) !~ '^[0-9]{5}$' then return jsonb_build_object('ok', false, 'motivo', 'cp'); end if;
    if length(trim(coalesce(p->>'municipio', ''))) < 2 or length(trim(coalesce(p->>'provincia', ''))) < 2 then return jsonb_build_object('ok', false, 'motivo', 'falta_municipio'); end if;
    insert into privado.prop_fiscal (propietario, nombre, nif, direccion, cp, municipio, provincia, actualizado, por)
    values (v_id, trim(p->>'nombre'), v_nif, trim(p->>'direccion'), trim(p->>'cp'), trim(p->>'municipio'), trim(p->>'provincia'), now(), 'chio')
    on conflict (propietario) do update set nombre = excluded.nombre, nif = excluded.nif, direccion = excluded.direccion, cp = excluded.cp,
      municipio = excluded.municipio, provincia = excluded.provincia, actualizado = now(), por = 'chio';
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
  end if;
  raise exception 'no_se_que';
end $f$;

revoke all on function privado.fac_nif_ok(text), privado.fac_fiscal_ok(text), privado.fac_emitir(bigint), privado.fac_preparar(),
  privado.fac_huesped(bigint, text, text, text), privado.fac_entregada(bigint, text) from public, anon, authenticated;
revoke all on function public.factura_ver(text), public.prop_facturas(text), public.prop_fiscal_guardar(text, jsonb) from public;
grant execute on function public.factura_ver(text), public.prop_facturas(text), public.prop_fiscal_guardar(text, jsonb) to anon, authenticated;
revoke all on privado.fac_por_enviar, privado.fac_falta_huesped, privado.fac_revisar from public, anon, authenticated;

-- Reloj: cada hora, a y 20
select cron.schedule('facturas-huespedes', '20 * * * *', 'select privado.fac_preparar()');
