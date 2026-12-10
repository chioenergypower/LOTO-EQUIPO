-- 107 · Chio 10/12/2026: las facturas a huéspedes de los 15 pisos de Loto Nevada (los de ICNEA «LOTO GROUP», que Loto Nevada
--   tiene alquilados y explota) salen SIEMPRE desde Holded (Loto Nevada S.L.), para toda estancia con salida desde el 01/12/2026.
--   Los otros 7 pisos «EMPRESA» (Alpino, Atlas, Cumbres, Estrella, Himalaya, Mariola, Valsaín) NO: su dueño es otra empresa.
--   Amanecer y Edén y el resto de propietarios: NUNCA desde Holded (los hace su app a nombre del propietario).
-- Cómo funciona:
--   · Los datos del huésped se recogen igual que en los pisos de propietarios (registro de ICNEA + enlace del huésped):
--     «propietario» técnico 'loto-nevada' en prop_propietarios, INACTIVO (no entra en la app de propietarios, ni en
--     liquidaciones, ni en el panel) y sin facturas_activas (el programa NUNCA emite por su cuenta en estos pisos).
--   · privado.fac_holded_pendientes = estancias listas para facturar en Holded (las hace Claude Code en su revisión).
--   · privado.fac_holded_registrar(...) apunta la factura de Holded y deja la estancia «facturada» → el huésped la ve en su
--     enlace (PDF de Holded) y sale en privado.fac_por_enviar para que Claude recepción le avise.
--   · El PDF se sube con herramientas/pdf_holded_a_base.py (llave de un rato, como la hoja de ruta).
-- Nada se borra.

insert into privado.prop_propietarios (id, nombre, pisos, activo, facturas_activas)
values ('loto-nevada', 'Loto Nevada S.L. (facturas desde Holded)',
        array['Cielo','Nieve','Sunset','Montaña','Nirvana','Sol','Luna','Loto','Lakhasmi','Luz','Valle','Silencio','Hamsa','Shiva','Atardecer'],
        false, false)
on conflict (id) do update set pisos = excluded.pisos, activo = false, facturas_activas = false;

update ajustes set valor = valor || '{"fac_holded": ["loto-nevada"]}'::jsonb where clave = 'propietarios_app';

create table if not exists privado.fac_holded (
  reserva     text primary key references privado.fac_estancias(reserva),
  holded_id   text not null unique,
  numero      text not null,
  tipo        text not null default 'completa' check (tipo in ('completa', 'simplificada')),
  fecha       date not null,
  base        numeric(12,2) not null,
  iva_pct     numeric(5,2) not null,
  iva         numeric(12,2) not null,
  total       numeric(12,2) not null,
  contacto    text,
  pdf_b64     text,
  pdf_en      timestamptz,
  creado      timestamptz not null default now(),
  por         text not null default 'Claude Code'
);
alter table privado.fac_holded enable row level security;
revoke all on privado.fac_holded from public, anon, authenticated;

-- fac_preparar: también crea las estancias de los pisos de Holded (aunque su «propietario» esté inactivo)
do $do$ declare d text; begin
  d := pg_get_functiondef('privado.fac_preparar()'::regprocedure);
  d := replace(d, $x$where p.activo and not (coalesce(cfg->'fac_fuera', '[]'::jsonb) ? p.id)$x$,
                  $x$where (p.activo or coalesce(cfg->'fac_holded', '[]'::jsonb) ? p.id) and not (coalesce(cfg->'fac_fuera', '[]'::jsonb) ? p.id)$x$);
  if d !~ 'fac_holded' then raise exception 'fac_preparar sin cambiar'; end if;
  execute d;
end $do$;

create or replace view privado.fac_holded_pendientes with (security_invoker = true) as
  select e.reserva, e.piso, e.canal, e.entrada, e.salida, e.noches, e.total,
         case when e.noches > coalesce((select (r.valor->>'iva_max_noches')::int from ajustes r where r.clave = 'rendimiento_reglas'), 30)
              then 0 else coalesce((a.valor->>'fac_iva')::numeric, 10) end as iva_pct,
         case when e.huesped is not null then 'completa' else 'simplificada' end as tipo,
         'APARTAMENTO ' || upper(translate(e.piso, 'áéíóúÁÉÍÓÚ', 'aeiouAEIOU')) || ' ' || to_char(e.entrada, 'DD/MM/YYYY') || ' - ' || to_char(e.salida, 'DD/MM/YYYY') as concepto,
         e.huesped
    from privado.fac_estancias e
    cross join (select valor from ajustes where clave = 'propietarios_app') a
   where coalesce(a.valor->'fac_holded', '[]'::jsonb) ? e.propietario
     and e.estado = 'abierta'
     and e.entrada <= (now() at time zone 'Europe/Madrid')::date - coalesce((a.valor->>'fac_espera_dias')::int, 1)
     and not exists (select 1 from privado.fac_holded h where h.reserva = e.reserva)
     and (e.huesped is not null or e.total <= coalesce((a.valor->>'fac_simplificada_max')::numeric, 400))
   order by e.entrada, e.reserva;
revoke all on privado.fac_holded_pendientes from public, anon, authenticated;

create or replace function privado.fac_holded_registrar(p_reserva text, p_holded_id text, p_numero text, p_fecha date,
    p_total numeric, p_iva_pct numeric, p_contacto text default null, p_tipo text default 'completa') returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare e privado.fac_estancias; v_iva numeric;
begin
  select * into e from privado.fac_estancias where reserva = p_reserva for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  if not (coalesce((select valor->'fac_holded' from ajustes where clave = 'propietarios_app'), '[]'::jsonb) ? e.propietario) then
    return jsonb_build_object('ok', false, 'motivo', 'no_es_de_holded'); end if;
  v_iva := round(p_total * p_iva_pct / (100 + p_iva_pct), 2);
  insert into privado.fac_holded (reserva, holded_id, numero, tipo, fecha, base, iva_pct, iva, total, contacto)
  values (p_reserva, p_holded_id, p_numero, p_tipo, p_fecha, p_total - v_iva, p_iva_pct, v_iva, p_total, p_contacto);
  update privado.fac_estancias set estado = 'facturada', actualizado = now() where reserva = p_reserva;
  return jsonb_build_object('ok', true);
end $f$;
revoke all on function privado.fac_holded_registrar(text, text, text, date, numeric, numeric, text, text) from public, anon, authenticated;

-- Subir el PDF de Holded sin que pase por ningún chat: llave de un rato (ajustes.fac_holded_llave = {hash, hasta})
create or replace function public.fac_holded_pdf_guardar(p_llave text, p_numero text, p_b64 text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado', 'extensions' as $f$
declare k jsonb;
begin
  select valor into k from ajustes where clave = 'fac_holded_llave';
  if k is null or (k->>'hasta')::timestamptz < now() or encode(digest(coalesce(p_llave, ''), 'sha256'), 'hex') <> k->>'hash' then
    return jsonb_build_object('ok', false, 'motivo', 'llave'); end if;
  if p_b64 is null or length(p_b64) < 500 or length(p_b64) > 3000000 or left(p_b64, 6) <> 'JVBERi' then
    return jsonb_build_object('ok', false, 'motivo', 'pdf'); end if;
  update privado.fac_holded set pdf_b64 = p_b64, pdf_en = now() where numero = p_numero;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'numero'); end if;
  return jsonb_build_object('ok', true);
end $f$;
revoke all on function public.fac_holded_pdf_guardar(text, text, text) from public;
grant execute on function public.fac_holded_pdf_guardar(text, text, text) to anon, authenticated;

-- Enlace del huésped: también las facturas de Holded (y el PDF aparte, para no cargarlo siempre)
do $do$ declare d text; begin
  d := pg_get_functiondef('public.factura_estancia(text)'::regprocedure);
  d := replace(d, $x$    'vf', jsonb_build_object('modo', cfg->>'vf_modo', 'qr', cfg->>'vf_qr'));
end $function$$x$,
                  $x$    'vf', jsonb_build_object('modo', cfg->>'vf_modo', 'qr', cfg->>'vf_qr'),
    'emisor', case when coalesce(cfg->'fac_holded', '[]'::jsonb) ? e.propietario then 'Loto Nevada S.L.' end,
    'holded', (select coalesce(jsonb_agg(jsonb_build_object('numero', h.numero, 'fecha', h.fecha, 'tipo', h.tipo, 'base', h.base, 'iva_pct', h.iva_pct,
                        'iva', h.iva, 'total', h.total, 'pdf', h.pdf_b64 is not null) order by h.creado), '[]'::jsonb)
                 from privado.fac_holded h where h.reserva = e.reserva));
end $function$$x$);
  if d !~ 'fac_holded' then raise exception 'factura_estancia sin cambiar'; end if;
  execute d;
end $do$;

create or replace function public.factura_holded_pdf(p_t text, p_numero text) returns jsonb
language sql stable security definer set search_path to 'public', 'privado' as $f$
  select coalesce((select jsonb_build_object('nombre', 'Factura ' || h.numero || '.pdf', 'b64', h.pdf_b64)
                     from privado.fac_estancias e join privado.fac_holded h on h.reserva = e.reserva
                    where coalesce(p_t, '') ~ '^[a-f0-9]{64}$' and e.token = p_t and h.numero = p_numero and h.pdf_b64 is not null),
                  jsonb_build_object('error', 'no_vale'))
$f$;
revoke all on function public.factura_holded_pdf(text, text) from public;
grant execute on function public.factura_holded_pdf(text, text) to anon, authenticated;

-- Aviso al huésped (Claude recepción): que salgan también los números de Holded
create or replace view privado.fac_por_enviar as
 SELECT e.reserva, e.piso, e.canal, r.idioma, e.entrada, e.salida, e.total,
    coalesce((SELECT string_agg(f.codigo, ' · '::text ORDER BY f.codigo) FROM privado.fac_facturas f WHERE f.reserva = e.reserva AND f.estado = 'emitida'::text),
             (SELECT string_agg(h.numero, ' · '::text ORDER BY h.numero) FROM privado.fac_holded h WHERE h.reserva = e.reserva)) AS codigos,
    (((a.valor ->> 'fac_url'::text) || '#t='::text) || e.token) AS enlace
   FROM privado.fac_estancias e
     CROSS JOIN (SELECT ajustes.valor FROM ajustes WHERE ajustes.clave = 'propietarios_app'::text) a
     LEFT JOIN privado.icnea_reservas r ON r.clave = e.reserva
  WHERE e.estado = 'facturada'::text AND e.aviso_lista IS NULL AND e.factura_externa IS NULL
    AND (exists (select 1 from privado.fac_facturas f where f.reserva = e.reserva and f.estado = 'emitida')
         or exists (select 1 from privado.fac_holded h where h.reserva = e.reserva and h.pdf_b64 is not null))
  ORDER BY e.entrada;

-- 107b (aplicado el 10/12 tras las primeras facturas): las simplificadas (sin datos) esperan a que el huésped se haya ido
--   (por si aún deja sus datos): en fac_holded_pendientes la condición pasa a ser
--   huesped is not null or (total <= fac_simplificada_max and salida < hoy).
