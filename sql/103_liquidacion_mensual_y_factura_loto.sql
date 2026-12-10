-- 103 · Liquidación mensual por piso + datos de la factura del servicio de Loto (Chio, 10/12/2026: «es perfecto», modelo de la tabla)
-- Modelo (paso 17 de la guía del RDL 29/2026, «en nombre del propietario»):
--   · factura al huésped = del propietario (ya hecha, fac_*);
--   · factura del servicio de Loto al propietario = Holded, IVA 21 % (importe Loto con IVA incluido);
--   · LIQUIDACIÓN del mes (no es factura) = lo cobrado por cuenta del propietario − comisión del canal − servicio de Loto − otros cargos = lo que se le ingresa.
--   · El propietario NO factura a Loto.
--  · privado.liq_base21(total): precio sin IVA para Holded con 4 decimales (así Holded da el total exacto: 100 → 82,6446 → 82,64 + 17,36 = 100,00;
--    regla del manual 09/07/2026: nunca por debajo del importe Loto). En la liquidación: base = redondeo a 2, IVA = total − base.
--  · privado.liq_loto_facturas: enlace piso/mes ↔ factura de Loto en Holded (id y número). Tabla NUEVA, sin datos de huéspedes.
--  · public.prop_liquidacion(p_k, p_piso, p_mes): la liquidación para la app del propietario (cada piso por separado; Edén y Amanecer nunca juntos).
--  · privado.liq_mes_holded(p_mes): lo que hay que facturar en Holded ese mes, piso a piso y titular a titular (para Claude).
--  · ajustes.propietarios_app.liq_fuera: pisos que NO llevan factura de Loto en Holded (Suite Avalanch; Blossom hasta la comunidad de bienes).
-- Nada se borra.

update ajustes set valor = valor || '{"liq_fuera": ["Suite Avalanch", "Blossom"], "liq_regla_66": ["Bellevue"]}'::jsonb where clave = 'propietarios_app';
-- liq_regla_66 (manual 6.6): en esos pisos, las reservas fuera de Booking/Airbnb de menos de 200 € son del propietario y NO se facturan en Holded.

create table if not exists privado.liq_loto_facturas (
  id bigserial primary key,
  piso text not null,
  mes text not null check (mes ~ '^\d{4}-\d{2}$'),
  titular_id bigint,
  holded_id text,
  numero text,
  base numeric(12,2),
  iva numeric(12,2),
  total numeric(12,2),
  estado text not null default 'borrador' check (estado in ('borrador', 'aprobada', 'enviada', 'anulada')),
  creada timestamptz not null default now(),
  actualizada timestamptz not null default now(),
  unique (piso, mes, titular_id)
);
alter table privado.liq_loto_facturas enable row level security;
revoke all on privado.liq_loto_facturas from public, anon, authenticated;

create or replace function privado.liq_base21(p_total numeric) returns numeric
language plpgsql immutable as $f$
begin
  if coalesce(p_total, 0) <= 0 then return 0; end if;
  return round(p_total / 1.21, 4);
end $f$;

create or replace function public.prop_liquidacion(p_k text, p_piso text, p_mes text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare p privado.prop_propietarios; v_piso text; j jsonb; lt numeric;
begin
  p := privado._prop(p_k);
  v_piso := privado.prop_piso(p, p_piso);
  if p_mes is null or not (p_mes = any(privado.prop_meses())) then return jsonb_build_object('error', 'mes'); end if;
  j := privado.prop_mes_json(v_piso, p_mes);
  if j is null then return jsonb_build_object('vacio', true, 'piso', v_piso, 'mes', p_mes); end if;
  lt := coalesce((j->>'loto')::numeric, 0);
  return j || jsonb_build_object('modo', 'liq',
    'loto_base', round(lt / 1.21, 2), 'loto_iva', lt - round(lt / 1.21, 2), 'loto_total', lt,
    'titulares', (select coalesce(jsonb_agg(jsonb_build_object('nombre', t.nombre, 'nif', t.nif, 'direccion', t.direccion, 'cp', t.cp,
                    'municipio', t.municipio, 'provincia', t.provincia, 'pct', t.pct) order by t.orden), '[]'::jsonb)
                    from privado.fac_titulares t where t.propietario = p.id and t.activo),
    'facturas_loto', (select coalesce(jsonb_agg(jsonb_build_object('numero', l.numero, 'total', l.total, 'estado', l.estado) order by l.id), '[]'::jsonb)
                        from privado.liq_loto_facturas l where l.piso = v_piso and l.mes = p_mes and l.estado <> 'anulada'),
    'intermediaria', 'Loto Nevada S.L.');
end $f$;
revoke all on function public.prop_liquidacion(text, text, text) from public;
grant execute on function public.prop_liquidacion(text, text, text) to anon, authenticated;

create or replace function privado.liq_mes_holded(p_mes text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare fuera jsonb; r66 jsonb; r jsonb := '[]'::jsonb; pr record; v_piso text; j jsonb; lt numeric; nt int; i int; acum numeric; parte numeric; t record;
begin
  select coalesce(valor->'liq_fuera', '[]'::jsonb), coalesce(valor->'liq_regla_66', '[]'::jsonb) into fuera, r66 from ajustes where clave = 'propietarios_app';
  for pr in select * from privado.prop_propietarios order by id loop
    foreach v_piso in array pr.pisos loop
      if fuera ? v_piso then continue; end if;
      j := privado.prop_mes_json(v_piso, p_mes);
      lt := coalesce((j->>'loto')::numeric, 0);
      if r66 ? v_piso then
        select coalesce(sum((d->>'loto')::numeric), 0) into lt from jsonb_array_elements(coalesce(j->'detalle', '[]'::jsonb)) d
         where not (coalesce(d->>'canal', '') !~* '(booking|airbnb)' and coalesce((d->>'total')::numeric, 0) < 200);
      end if;
      if j is null or lt <= 0 then continue; end if;
      select count(*) into nt from privado.fac_titulares where propietario = pr.id and activo;
      i := 0; acum := 0;
      for t in select * from privado.fac_titulares where propietario = pr.id and activo order by orden loop
        i := i + 1;
        parte := case when i = nt then lt - acum else round(lt * t.pct / 100, 2) end; acum := acum + parte;
        r := r || jsonb_build_object('piso', v_piso, 'mes', p_mes, 'propietario', pr.id, 'titular_id', t.id, 'nombre', t.nombre, 'nif', t.nif, 'pct', t.pct,
          'total', parte, 'precio_holded', privado.liq_base21(parte),
          'ya', (select jsonb_build_object('holded_id', l.holded_id, 'numero', l.numero, 'estado', l.estado) from privado.liq_loto_facturas l
                  where l.piso = v_piso and l.mes = p_mes and l.titular_id = t.id and l.estado <> 'anulada'),
          'reservas', (select coalesce(jsonb_agg(jsonb_build_object('entrada', d->'entrada', 'salida', d->'salida', 'noches', d->'noches', 'canal', d->'canal', 'total', d->'total', 'loto', d->'loto')), '[]'::jsonb)
                        from jsonb_array_elements(coalesce(j->'detalle', '[]'::jsonb)) d));
      end loop;
    end loop;
  end loop;
  return r;
end $f$;
revoke all on function privado.liq_mes_holded(text) from public, anon, authenticated;
