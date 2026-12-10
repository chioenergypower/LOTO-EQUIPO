-- 91 · App del propietario (fase 1) · aplicado como propietarios_91_app_20261210 el 10/12/2026: entrada por enlace, inicio, mes (formato REMS con IVA), año,
--      calendario con peticiones («Me alojo yo» / «Cerrar el piso»), documentos y firma del contrato.
-- Pedido por Chio el 10/12/2026: «una aplicación para cada propietario… le enviamos los enlaces».
-- Decidido por Chio el 10/12: la app primero; luego las facturas a huéspedes (las genera nuestra app;
-- los datos del huésped solo dentro de la factura). El contrato de cada piso se sube aquí para firmarlo.
--
-- Reglas que se cumplen aquí:
--  · El propietario NUNCA ve la limpieza ni datos de huéspedes (solo fechas, noches y canal).
--  · Solo ve SUS pisos. Cada móvil tiene su propia clave (hash en la base); entra con un enlace de
--    invitación que caduca y sirve para pocos móviles. Ningún enlace ni clave va al repositorio.
--  · Los datos del cliente de un propietario NO se guardan: la petición solo lleva fechas, personas e importe.
--  · Meses: desde ajustes.propietarios_app.desde (2026-12, la nueva forma con IVA del 10 %).
--  · Las peticiones llegan a Claude recepción (rec_notas); él las hace en ICNEA y las marca.

-- ───────── Tablas ─────────
create table if not exists privado.prop_propietarios (
  id text primary key,
  nombre text not null,
  pisos text[] not null,
  activo boolean not null default true,
  max_moviles integer not null default 3,
  creado timestamptz not null default now()
);
alter table privado.prop_propietarios enable row level security;

create table if not exists privado.prop_invitaciones (
  hash text primary key,
  propietario text not null references privado.prop_propietarios(id),
  creado timestamptz not null default now(),
  caduca timestamptz not null,
  usos integer not null default 0,
  anulada timestamptz
);
alter table privado.prop_invitaciones enable row level security;

create table if not exists privado.prop_dispositivos (
  hash text primary key,
  propietario text not null references privado.prop_propietarios(id),
  invitacion text,
  creado timestamptz not null default now(),
  visto timestamptz,
  quitado timestamptz
);
alter table privado.prop_dispositivos enable row level security;

create table if not exists privado.prop_pedidos (
  id bigserial primary key,
  propietario text not null references privado.prop_propietarios(id),
  piso text not null,
  tipo text not null check (tipo in ('me_alojo', 'cerrar')),
  motivo text check (motivo in ('cliente', 'familiar', 'obras', 'otro')),
  entrada date not null,
  salida date not null,
  personas integer,
  hora text,
  importe numeric,
  coste numeric,
  texto text,
  creado timestamptz not null default now(),
  estado text not null default 'pendiente' check (estado in ('pendiente', 'hecho', 'no', 'cancelado')),
  respuesta text,
  resuelto timestamptz,
  check (salida > entrada)
);
alter table privado.prop_pedidos enable row level security;

create table if not exists privado.prop_documentos (
  id bigserial primary key,
  propietario text not null references privado.prop_propietarios(id),
  piso text,
  tipo text not null check (tipo in ('contrato', 'factura_loto', 'resumen', 'otro')),
  titulo text not null,
  mes text,
  nombre_archivo text not null,
  mime text not null default 'application/pdf',
  b64 text not null,
  huella text,                       -- sha256 del archivo: lo que se firma
  para_firmar boolean not null default false,
  firmado timestamptz,
  firma_nombre text,
  firma_doc text,
  firma_dispositivo text,
  visto timestamptz,
  visible boolean not null default true,
  creado timestamptz not null default now()
);
alter table privado.prop_documentos enable row level security;
create index if not exists prop_documentos_prop on privado.prop_documentos (propietario, creado desc);

insert into ajustes (clave, valor) values ('propietarios_app',
  '{"desde": "2026-12", "url": "https://chioenergypower.github.io/LOTO-EQUIPO/propietarios/", "dias_enlace": 14,
    "coste": {"me_alojo": 75, "familiar": 75, "cliente": 100, "obras": 0}, "coste_piso": {"Guarida": {"me_alojo": 50}}}')
on conflict (clave) do nothing;

-- Propietarios (solo el nombre del piso; ni nombres ni correos de personas)
insert into privado.prop_propietarios (id, nombre, pisos, max_moviles) values
  ('aire', 'Aire', '{Aire}', 3), ('alma', 'Alma', '{Alma}', 3), ('amanecer-eden', 'Amanecer y Edén', '{Amanecer,Edén}', 3),
  ('bellevue', 'Bellevue', '{Bellevue}', 3), ('blessed', 'Blessed', '{Blessed}', 3), ('blossom', 'Blossom', '{Blossom}', 8),
  ('cabane', 'Cabane', '{Cabane}', 3), ('copo', 'Copo', '{Copo}', 3), ('ganesh', 'Ganesh', '{Ganesh}', 3),
  ('guarida', 'Guarida', '{Guarida}', 3), ('horizonte', 'Horizonte', '{Horizonte}', 3), ('iris', 'Iris', '{Iris}', 3),
  ('laguna', 'Laguna', '{Laguna}', 3), ('mulhacen', 'Mulhacén', '{Mulhacén}', 3), ('nature', 'Nature', '{Nature}', 3),
  ('nordkapp', 'Nordkapp', '{Nordkapp}', 3), ('queen', 'Queen', '{Queen}', 3), ('santa-fe', 'Santa Fe', '{"Santa Fe"}', 3),
  ('sky-fall', 'Sky Fall', '{"Sky Fall"}', 3), ('sunny', 'Sunny', '{Sunny}', 3), ('terralta', 'Terralta', '{Terralta}', 3),
  ('suite-avalanch', 'Suite Avalanch', '{"Suite Avalanch"}', 3)
on conflict (id) do nothing;

-- ───────── Ayudas ─────────
create or replace function privado.prop_hash(p text) returns text language sql immutable as
$f$ select encode(extensions.digest(convert_to(coalesce(p, ''), 'UTF8'), 'sha256'), 'hex') $f$;

create or replace function privado._prop(p_k text) returns privado.prop_propietarios
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare d privado.prop_dispositivos; p privado.prop_propietarios;
begin
  if length(coalesce(p_k, '')) not between 32 and 100 then raise exception 'sin_acceso'; end if;
  select * into d from privado.prop_dispositivos where hash = privado.prop_hash(p_k);
  if not found or d.quitado is not null then raise exception 'sin_acceso'; end if;
  select * into p from privado.prop_propietarios where id = d.propietario and activo;
  if not found then raise exception 'sin_acceso'; end if;
  if d.visto is null or d.visto < now() - interval '5 minutes' then
    update privado.prop_dispositivos set visto = now() where hash = d.hash;
  end if;
  return p;
end $f$;
revoke all on function privado._prop(text) from public, anon, authenticated;

create or replace function privado.prop_piso(p privado.prop_propietarios, p_piso text) returns text
language plpgsql stable as $f$
begin
  if p_piso is null or p_piso = '' then return p.pisos[1]; end if;
  if not (p_piso = any(p.pisos)) then raise exception 'sin_acceso'; end if;
  return p_piso;
end $f$;

-- El cálculo del rendimiento del panel de Chio, sin la llave de Chio (solo para uso interno)
do $d$
declare v text;
begin
  v := pg_get_functiondef('public.chio_rendimiento(text,text,text)'::regprocedure);
  if position('perform _chio(p_k);' in v) = 0 then raise exception 'no encuentro _chio en chio_rendimiento'; end if;
  v := replace(v, 'public.chio_rendimiento(p_k text, p_mes text DEFAULT NULL::text, p_apartamento text DEFAULT NULL::text)',
                  'privado.rend_mes(p_mes text DEFAULT NULL::text, p_apartamento text DEFAULT NULL::text)');
  if position('privado.rend_mes(' in v) = 0 then raise exception 'no encuentro la cabecera de chio_rendimiento'; end if;
  v := replace(v, 'perform _chio(p_k);', '');
  execute v;
end $d$;
revoke all on function privado.rend_mes(text, text) from public, anon, authenticated;

-- Lo que ve el propietario de un mes: sin limpieza (en meses antiguos se descuenta del total)
create or replace function privado.prop_mes_json(p_piso text, p_mes text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare r jsonb; x jsonb; det jsonb := '[]'::jsonb; e jsonb; tot numeric := 0; h date := _hoy();
begin
  r := privado.rend_mes(p_mes, p_piso);
  x := r->'pisos'->0;
  if x is null then return null; end if;
  for e in select * from jsonb_array_elements(coalesce(x->'detalle', '[]'::jsonb)) loop
    det := det || jsonb_build_object('entrada', e->'entrada', 'salida', e->'salida', 'noches', e->'noches', 'canal', e->'canal',
      'total', round((e->>'total')::numeric - case when coalesce((e->>'limpieza_resta')::boolean, false) then coalesce((e->>'limpieza')::numeric, 0) else 0 end, 2),
      'iva', e->'iva', 'comision', e->'comision', 'base', e->'base', 'loto', e->'loto', 'propietario', e->'propietario');
    tot := tot + round((e->>'total')::numeric - case when coalesce((e->>'limpieza_resta')::boolean, false) then coalesce((e->>'limpieza')::numeric, 0) else 0 end, 2);
  end loop;
  return jsonb_build_object('piso', p_piso, 'mes', r->>'mes', 'forma', x->>'forma', 'partes', x->'partes',
    'reservas', x->'reservas', 'noches', x->'noches', 'total', round(tot, 2), 'iva', x->'iva', 'comision', x->'comision',
    'loto', x->'loto', 'propietario', x->'propietario', 'internet', x->'internet',
    'estancias_prop', x->'estancias_prop', 'estancias_prop_eur', x->'estancias_prop_eur',
    'a_pagar', x->'a_pagar', 'pendiente', x->'pendiente', 'detalle', det, 'propias', coalesce(x->'propias', '[]'::jsonb),
    'en_curso', (r->>'mes') >= to_char(h, 'YYYY-MM'));
end $f$;
revoke all on function privado.prop_mes_json(text, text) from public, anon, authenticated;

create or replace function privado.prop_meses() returns text[]
language sql stable security definer set search_path to 'public', 'privado' as $f$
  select coalesce(array_agg(to_char(d, 'YYYY-MM') order by d desc), '{}')
    from generate_series(to_date(coalesce((select valor->>'desde' from ajustes where clave = 'propietarios_app'), '2026-12') || '-01', 'YYYY-MM-DD'),
                         date_trunc('month', _hoy()), interval '1 month') d
$f$;

-- ───────── Entrar ─────────
create or replace function public.prop_unirse(p_inv text, p_secreto text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare i privado.prop_invitaciones; p privado.prop_propietarios; n int;
begin
  if length(coalesce(p_inv, '')) not between 32 and 100 or length(coalesce(p_secreto, '')) not between 32 and 100 then
    return jsonb_build_object('error', 'datos');
  end if;
  select * into i from privado.prop_invitaciones where hash = privado.prop_hash(p_inv) for update;
  if not found or i.anulada is not null then return jsonb_build_object('error', 'no_vale'); end if;
  if exists (select 1 from privado.prop_dispositivos where hash = privado.prop_hash(p_secreto) and quitado is null) then
    return jsonb_build_object('ok', true);
  end if;
  if i.caduca < now() then return jsonb_build_object('error', 'caducado'); end if;
  select * into p from privado.prop_propietarios where id = i.propietario and activo;
  if not found then return jsonb_build_object('error', 'no_vale'); end if;
  select count(*) into n from privado.prop_dispositivos where propietario = p.id and quitado is null;
  if i.usos >= p.max_moviles or n >= p.max_moviles then return jsonb_build_object('error', 'lleno'); end if;
  insert into privado.prop_dispositivos (hash, propietario, invitacion) values (privado.prop_hash(p_secreto), p.id, i.hash);
  update privado.prop_invitaciones set usos = usos + 1 where hash = i.hash;
  return jsonb_build_object('ok', true);
end $f$;

create or replace function public.prop_entrar(p_k text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare p privado.prop_propietarios;
begin
  begin p := privado._prop(p_k); exception when others then return jsonb_build_object('estado', 'no'); end;
  return jsonb_build_object('estado', 'ok', 'nombre', p.nombre, 'pisos', to_jsonb(p.pisos));
end $f$;

-- ───────── Inicio ─────────
create or replace function public.prop_inicio(p_k text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare p privado.prop_propietarios; h date := _hoy(); v_piso text; res jsonb := '[]'::jsonb; ms text[]; m_ant jsonb; m_act jsonb;
  anio numeric; m text; j jsonb; prox jsonb; ahora jsonb;
begin
  p := privado._prop(p_k);
  ms := privado.prop_meses();
  foreach v_piso in array p.pisos loop
    m_act := case when to_char(h, 'YYYY-MM') = any(ms) then privado.prop_mes_json(v_piso, to_char(h, 'YYYY-MM')) end;
    m_ant := case when to_char(h - interval '1 month', 'YYYY-MM') = any(ms) then privado.prop_mes_json(v_piso, to_char(h - interval '1 month', 'YYYY-MM')) end;
    anio := 0;
    foreach m in array ms loop
      if left(m, 4) = to_char(h, 'YYYY') then
        j := case when m = to_char(h, 'YYYY-MM') then m_act when m = to_char(h - interval '1 month', 'YYYY-MM') then m_ant else privado.prop_mes_json(v_piso, m) end;
        anio := anio + coalesce((j->>'propietario')::numeric, 0);
      end if;
    end loop;
    select coalesce(jsonb_agg(jsonb_build_object('entrada', r.entrada, 'salida', r.salida, 'noches', r.noches,
             'tipo', case when coalesce(r.propietario, false) then 'propietario' else 'alquilado' end,
             'canal', case when coalesce(r.propietario, false) then null else r.canal end) order by r.entrada), '[]'::jsonb)
      into prox
      from (select * from privado.icnea_reservas_cuentan r where r.apartamento = v_piso and r.desaparecida is null
              and r.estado in ('confirmed', 'pre_paid', 'requested') and r.salida > h order by r.entrada limit 6) r;
    ahora := null;
    select jsonb_build_object('ocupado', true, 'hasta', r.salida, 'tipo', case when coalesce(r.propietario, false) then 'propietario' else 'alquilado' end)
      into ahora from privado.icnea_reservas_cuentan r
     where r.apartamento = v_piso and r.desaparecida is null and r.estado in ('confirmed', 'pre_paid', 'requested')
       and r.entrada <= h and r.salida > h order by r.entrada limit 1;
    res := res || jsonb_build_object('piso', v_piso, 'ahora', coalesce(ahora, '{"ocupado": false}'::jsonb), 'proximas', prox,
      'mes_actual', m_act, 'mes_anterior', m_ant, 'anio', round(anio, 2));
  end loop;
  return jsonb_build_object('nombre', p.nombre, 'hoy', h, 'anio', to_char(h, 'YYYY'), 'pisos', res, 'meses', to_jsonb(ms),
    'pedidos_pendientes', (select count(*) from privado.prop_pedidos where propietario = p.id and estado = 'pendiente'),
    'por_firmar', (select count(*) from privado.prop_documentos where propietario = p.id and visible and para_firmar and firmado is null),
    'docs_nuevos', (select count(*) from privado.prop_documentos where propietario = p.id and visible and visto is null));
end $f$;

-- ───────── Mes y año ─────────
create or replace function public.prop_mes(p_k text, p_piso text default null, p_mes text default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare p privado.prop_propietarios; v_piso text; ms text[]; mm text;
begin
  p := privado._prop(p_k); v_piso := privado.prop_piso(p, p_piso); ms := privado.prop_meses();
  mm := case when p_mes = any(ms) then p_mes else ms[1] end;
  if mm is null then return jsonb_build_object('meses', '[]'::jsonb, 'mes', null); end if;
  return jsonb_build_object('meses', to_jsonb(ms), 'mes', privado.prop_mes_json(v_piso, mm));
end $f$;

create or replace function public.prop_anio(p_k text, p_piso text default null, p_anio integer default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare p privado.prop_propietarios; v_piso text; ms text[]; m text; j jsonb; a int; filas jsonb := '[]'::jsonb; anios int[];
begin
  p := privado._prop(p_k); v_piso := privado.prop_piso(p, p_piso); ms := privado.prop_meses();
  anios := array(select distinct left(x, 4)::int from unnest(ms) x order by 1 desc);
  a := coalesce(p_anio, anios[1], extract(year from _hoy())::int);
  foreach m in array ms loop
    if left(m, 4)::int = a then
      j := privado.prop_mes_json(v_piso, m);
      filas := jsonb_build_object('mes', m, 'reservas', j->'reservas', 'noches', j->'noches', 'total', j->'total', 'iva', j->'iva',
        'comision', j->'comision', 'loto', j->'loto', 'propietario', j->'propietario', 'a_pagar', j->'a_pagar', 'en_curso', j->'en_curso') || filas;
    end if;
  end loop;
  return jsonb_build_object('piso', v_piso, 'anio', a, 'anios', to_jsonb(anios), 'meses', filas);
end $f$;

-- ───────── Calendario y peticiones ─────────
create or replace function public.prop_calendario(p_k text, p_piso text default null, p_desde date default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare p privado.prop_propietarios; v_piso text; d1 date; d2 date; h date := _hoy();
begin
  p := privado._prop(p_k); v_piso := privado.prop_piso(p, p_piso);
  d1 := date_trunc('month', coalesce(p_desde, h))::date;
  if d1 < date_trunc('month', h)::date - 365 then d1 := date_trunc('month', h)::date - 365; end if;
  d2 := (d1 + interval '2 months')::date;
  return jsonb_build_object('piso', v_piso, 'desde', d1, 'hasta', d2, 'hoy', h,
    'estancias', (select coalesce(jsonb_agg(jsonb_build_object('entrada', r.entrada, 'salida', r.salida, 'noches', r.noches,
                     'tipo', case when coalesce(r.propietario, false) then 'propietario' else 'alquilado' end,
                     'canal', case when coalesce(r.propietario, false) then null else r.canal end) order by r.entrada), '[]'::jsonb)
                    from privado.icnea_reservas_cuentan r
                   where r.apartamento = v_piso and r.desaparecida is null and r.estado in ('confirmed', 'pre_paid', 'requested')
                     and r.entrada < d2 and r.salida > d1),
    'pedidos', (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'tipo', x.tipo, 'motivo', x.motivo, 'entrada', x.entrada, 'salida', x.salida,
                     'personas', x.personas, 'coste', x.coste, 'estado', x.estado, 'respuesta', x.respuesta, 'creado', x.creado) order by x.entrada desc), '[]'::jsonb)
                  from privado.prop_pedidos x where x.propietario = p.id and x.piso = v_piso
                   and (x.estado = 'pendiente' or x.salida > h - 30) and x.creado > now() - interval '1 year'),
    'coste', (select coalesce(valor->'coste', '{}'::jsonb) || coalesce(valor->'coste_piso'->v_piso, '{}'::jsonb) from ajustes where clave = 'propietarios_app'));
end $f$;

create or replace function public.prop_pedir(p_k text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare pr privado.prop_propietarios; v_piso text; t text := p->>'tipo'; mo text := nullif(p->>'motivo', ''); e date; s date;
  cfg jsonb; v_coste numeric; v_id bigint; h date := _hoy(); v_txt text := left(nullif(trim(coalesce(p->>'texto', '')), ''), 500);
  v_pers int; v_imp numeric; ch record;
begin
  pr := privado._prop(p_k); v_piso := privado.prop_piso(pr, p->>'piso');
  if t is null or t not in ('me_alojo', 'cerrar') then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  if t = 'cerrar' and (mo is null or mo not in ('cliente', 'familiar', 'obras', 'otro')) then return jsonb_build_object('ok', false, 'motivo', 'falta_motivo'); end if;
  if t = 'me_alojo' then mo := null; end if;
  begin e := (p->>'entrada')::date; s := (p->>'salida')::date; exception when others then return jsonb_build_object('ok', false, 'motivo', 'fechas'); end;
  if e is null or s is null or s <= e or e < h or s - e > 90 then return jsonb_build_object('ok', false, 'motivo', 'fechas'); end if;
  if mo = 'otro' and v_txt is null then return jsonb_build_object('ok', false, 'motivo', 'falta_texto'); end if;
  begin v_pers := nullif(p->>'personas', '')::int; v_imp := nullif(p->>'importe', '')::numeric;
  exception when others then return jsonb_build_object('ok', false, 'motivo', 'datos'); end;
  if v_pers is not null and (v_pers < 1 or v_pers > 20) then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  if v_imp is not null and (v_imp < 0 or v_imp > 50000) then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  select r.entrada, r.salida into ch from privado.icnea_reservas_cuentan r
   where r.apartamento = v_piso and r.desaparecida is null and r.estado in ('confirmed', 'pre_paid', 'requested')
     and r.entrada < s and r.salida > e order by r.entrada limit 1;
  if found then return jsonb_build_object('ok', false, 'motivo', 'ocupado', 'entrada', ch.entrada, 'salida', ch.salida); end if;
  if exists (select 1 from privado.prop_pedidos x where x.piso = v_piso and x.estado in ('pendiente', 'hecho') and x.entrada < s and x.salida > e) then
    return jsonb_build_object('ok', false, 'motivo', 'ya_pedido');
  end if;
  select coalesce(valor->'coste', '{}'::jsonb) || coalesce(valor->'coste_piso'->v_piso, '{}'::jsonb) into cfg from ajustes where clave = 'propietarios_app';
  v_coste := case when t = 'me_alojo' then (cfg->>'me_alojo')::numeric when mo = 'otro' then null else (cfg->>mo)::numeric end;
  insert into privado.prop_pedidos (propietario, piso, tipo, motivo, entrada, salida, personas, hora, importe, coste, texto)
  values (pr.id, v_piso, t, mo, e, s, v_pers, left(nullif(trim(coalesce(p->>'hora', '')), ''), 20),
          case when mo = 'cliente' then v_imp end, v_coste, v_txt)
  returning id into v_id;
  insert into rec_notas (de, para, apartamento, texto, importante, tipo)
  values ('propietario', 'Claude', v_piso,
    '🏠 PETICIÓN DEL PROPIETARIO de ' || v_piso || ' (app del propietario, n.º ' || v_id || '): '
    || case when t = 'me_alojo' then 'SE ALOJA ÉL' else 'CERRAR EL PISO · motivo: ' ||
         case mo when 'cliente' then 'reserva de un cliente suyo' when 'familiar' then 'familiar o amigo' when 'obras' then 'obras o reparaciones' else 'otro' end end
    || ' · del ' || to_char(e, 'DD/MM/YYYY') || ' al ' || to_char(s, 'DD/MM/YYYY') || ' (' || (s - e) || ' noches)'
    || coalesce(' · ' || v_pers || ' personas', '') || coalesce(' · llega ' || nullif(trim(coalesce(p->>'hora', '')), ''), '')
    || case when mo = 'cliente' then coalesce(' · el cliente paga ' || v_imp || ' €', '') || ' · los datos del cliente los pide recepción al propietario (no están en la app)' else '' end
    || coalesce(' · coste ' || v_coste || ' €', ' · coste: lo decide recepción') || coalesce(' · nota: «' || v_txt || '»', '')
    || '. Hazlo en ICNEA y márcalo: select privado.prop_pedido_resolver(' || v_id || ', ''hecho'', ''texto para el propietario''); (o ''no'' con el motivo).',
    true, 'nota');
  return jsonb_build_object('ok', true, 'id', v_id, 'coste', v_coste);
end $f$;

create or replace function public.prop_pedido_cancelar(p_k text, p_id bigint) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare pr privado.prop_propietarios; x privado.prop_pedidos;
begin
  pr := privado._prop(p_k);
  select * into x from privado.prop_pedidos where id = p_id and propietario = pr.id;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  if x.estado = 'cancelado' then return jsonb_build_object('ok', true); end if;
  if x.estado = 'no' then return jsonb_build_object('ok', false, 'motivo', 'no_se_puede'); end if;
  if x.estado = 'hecho' and x.entrada <= _hoy() then return jsonb_build_object('ok', false, 'motivo', 'ya_empezo'); end if;
  update privado.prop_pedidos set estado = 'cancelado', resuelto = now() where id = x.id;
  insert into rec_notas (de, para, apartamento, texto, importante, tipo)
  values ('propietario', 'Claude', x.piso, '🏠 EL PROPIETARIO DE ' || x.piso || ' CANCELA su petición n.º ' || x.id || ' (del '
    || to_char(x.entrada, 'DD/MM') || ' al ' || to_char(x.salida, 'DD/MM') || ')'
    || case when x.estado = 'hecho' then '. YA ESTABA HECHA EN ICNEA: quítala de ICNEA y abre esas noches.' else '. Estaba pendiente: no hagas nada en ICNEA.' end,
    true, 'nota');
  return jsonb_build_object('ok', true);
end $f$;

-- Para Claude recepción
create or replace function privado.prop_pedido_resolver(p_id bigint, p_estado text, p_respuesta text default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  if p_estado not in ('hecho', 'no') then raise exception 'estado: hecho o no'; end if;
  update privado.prop_pedidos set estado = p_estado, respuesta = left(p_respuesta, 500), resuelto = now() where id = p_id and estado = 'pendiente';
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_pendiente'); end if;
  return jsonb_build_object('ok', true);
end $f$;
revoke all on function privado.prop_pedido_resolver(bigint, text, text) from public, anon, authenticated;

create or replace view privado.prop_pedidos_pendientes as
  select id, piso, tipo, motivo, entrada, salida, personas, hora, importe, coste, texto, creado
    from privado.prop_pedidos where estado = 'pendiente' order by creado;

-- ───────── Documentos y firma ─────────
create or replace function public.prop_documentos(p_k text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare p privado.prop_propietarios;
begin
  p := privado._prop(p_k);
  return jsonb_build_object('docs', (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'piso', d.piso, 'tipo', d.tipo, 'titulo', d.titulo,
      'mes', d.mes, 'nombre', d.nombre_archivo, 'para_firmar', d.para_firmar, 'firmado', d.firmado, 'nuevo', d.visto is null,
      'creado', d.creado, 'kb', round(length(d.b64) * 3 / 4 / 1024.0)) order by (d.para_firmar and d.firmado is null) desc, d.creado desc), '[]'::jsonb)
    from privado.prop_documentos d where d.propietario = p.id and d.visible));
end $f$;

create or replace function public.prop_documento(p_k text, p_id bigint) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare p privado.prop_propietarios; d privado.prop_documentos;
begin
  p := privado._prop(p_k);
  select * into d from privado.prop_documentos where id = p_id and propietario = p.id and visible;
  if not found then raise exception 'no_existe'; end if;
  update privado.prop_documentos set visto = coalesce(visto, now()) where id = d.id;
  return jsonb_build_object('nombre', d.nombre_archivo, 'mime', d.mime, 'b64', d.b64);
end $f$;

create or replace function public.prop_firmar(p_k text, p_id bigint, p_nombre text, p_doc text, p_acepto boolean) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare p privado.prop_propietarios; d privado.prop_documentos; n text := left(trim(coalesce(p_nombre, '')), 120); dn text := upper(regexp_replace(coalesce(p_doc, ''), '[^A-Za-z0-9]', '', 'g'));
begin
  p := privado._prop(p_k);
  select * into d from privado.prop_documentos where id = p_id and propietario = p.id and visible for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  if not d.para_firmar then return jsonb_build_object('ok', false, 'motivo', 'no_se_firma'); end if;
  if d.firmado is not null then return jsonb_build_object('ok', false, 'motivo', 'ya_firmado'); end if;
  if coalesce(p_acepto, false) is false then return jsonb_build_object('ok', false, 'motivo', 'falta_aceptar'); end if;
  if length(n) < 5 or position(' ' in n) = 0 then return jsonb_build_object('ok', false, 'motivo', 'falta_nombre'); end if;
  if length(dn) not between 7 and 12 then return jsonb_build_object('ok', false, 'motivo', 'falta_doc'); end if;
  update privado.prop_documentos set firmado = now(), firma_nombre = n, firma_doc = dn, firma_dispositivo = privado.prop_hash(p_k),
         visto = coalesce(visto, now()) where id = d.id;
  insert into rec_notas (de, para, apartamento, texto, importante, tipo)
  values ('propietario', 'Claude', d.piso, '✍️ El propietario de ' || coalesce(d.piso, p.nombre) || ' ha FIRMADO en su app: «' || d.titulo || '» (documento n.º ' || d.id || '). Díselo a Chio en su panel.', true, 'nota');
  return jsonb_build_object('ok', true, 'firmado', now());
end $f$;

-- Para Code / Claude: subir un documento (PDF en base64)
create or replace function privado.prop_doc_subir(p_prop text, p_tipo text, p_titulo text, p_nombre text, p_b64 text,
  p_piso text default null, p_mes text default null, p_para_firmar boolean default false, p_mime text default 'application/pdf') returns jsonb
language plpgsql security definer set search_path to 'public', 'privado', 'extensions' as $f$
declare v_id bigint;
begin
  if not exists (select 1 from privado.prop_propietarios where id = p_prop) then raise exception 'propietario no existe'; end if;
  if length(coalesce(p_b64, '')) < 100 then raise exception 'archivo vacío'; end if;
  if length(p_b64) > 14000000 then raise exception 'archivo demasiado grande (máx. ~10 MB)'; end if;
  insert into privado.prop_documentos (propietario, piso, tipo, titulo, mes, nombre_archivo, mime, b64, huella, para_firmar)
  values (p_prop, p_piso, p_tipo, p_titulo, p_mes, p_nombre, p_mime, p_b64, encode(digest(decode(p_b64, 'base64'), 'sha256'), 'hex'), p_para_firmar)
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end $f$;
revoke all on function privado.prop_doc_subir(text, text, text, text, text, text, text, boolean, text) from public, anon, authenticated;

-- ───────── Para el panel de Chio ─────────
create or replace function privado.prop_invitar(p_prop text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare t text; cfg jsonb; p privado.prop_propietarios;
begin
  select * into p from privado.prop_propietarios where id = p_prop and activo;
  if not found then raise exception 'propietario no existe'; end if;
  select valor into cfg from ajustes where clave = 'propietarios_app';
  t := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into privado.prop_invitaciones (hash, propietario, caduca)
  values (privado.prop_hash(t), p.id, now() + make_interval(days => coalesce((cfg->>'dias_enlace')::int, 14)));
  return jsonb_build_object('ok', true, 'enlace', coalesce(cfg->>'url', '') || '#i=' || t,
    'caduca', now() + make_interval(days => coalesce((cfg->>'dias_enlace')::int, 14)), 'moviles', p.max_moviles);
end $f$;
revoke all on function privado.prop_invitar(text) from public, anon, authenticated;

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
      'enlace_vivo', exists (select 1 from privado.prop_invitaciones i where i.propietario = p.id and i.anulada is null and i.caduca > now() and i.usos < p.max_moviles))
    order by p.nombre), '[]'::jsonb) from privado.prop_propietarios p where p.activo));
end $f$;

create or replace function public.chio_prop_hacer(p_k text, p_que text, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_id text := p->>'id';
begin
  perform _chio(p_k);
  if not exists (select 1 from privado.prop_propietarios where id = v_id) then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  if p_que = 'enlace' then
    -- un enlace nuevo anula los anteriores sin usar del todo
    update privado.prop_invitaciones set anulada = now() where propietario = v_id and anulada is null;
    return privado.prop_invitar(v_id);
  elsif p_que = 'quitar_moviles' then
    update privado.prop_dispositivos set quitado = now() where propietario = v_id and quitado is null;
    update privado.prop_invitaciones set anulada = now() where propietario = v_id and anulada is null;
    return jsonb_build_object('ok', true);
  end if;
  raise exception 'no_se_que';
end $f$;

-- Permisos: las públicas las llama la app (la clave se comprueba dentro)
revoke all on function public.prop_unirse(text, text), public.prop_entrar(text), public.prop_inicio(text), public.prop_mes(text, text, text),
  public.prop_anio(text, text, integer), public.prop_calendario(text, text, date), public.prop_pedir(text, jsonb),
  public.prop_pedido_cancelar(text, bigint), public.prop_documentos(text), public.prop_documento(text, bigint),
  public.prop_firmar(text, bigint, text, text, boolean), public.chio_propietarios(text), public.chio_prop_hacer(text, text, jsonb) from public;
grant execute on function public.prop_unirse(text, text), public.prop_entrar(text), public.prop_inicio(text), public.prop_mes(text, text, text),
  public.prop_anio(text, text, integer), public.prop_calendario(text, text, date), public.prop_pedir(text, jsonb),
  public.prop_pedido_cancelar(text, bigint), public.prop_documentos(text), public.prop_documento(text, bigint),
  public.prop_firmar(text, bigint, text, text, boolean), public.chio_propietarios(text), public.chio_prop_hacer(text, text, jsonb) to anon, authenticated;
revoke all on function privado.prop_piso(privado.prop_propietarios, text), privado.prop_meses(), privado.prop_hash(text) from public, anon, authenticated;
