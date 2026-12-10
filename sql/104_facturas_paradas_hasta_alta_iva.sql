-- 104 · Chio 10/12/2026 ~13:15 (lo dice la asesora): hasta que cada propietario no esté dado de alta en el IVA, NO se factura en su nombre.
--   «Vamos a parar ahora mismo todo… Todo lo que ha salido ya, bórralo, quítalo de emisión… empezar de cero… Tú ves recogiendo datos.»
-- Parte A (migración facturas_104a_…): parada total.
--   · ajustes.propietarios_app.fac_parado = true (interruptor general).
--   · prop_propietarios: iva_alta_fecha, iva_alta_marcada (lo marca el propietario en su app), iva_alta_ok (lo comprueba Loto con la copia del 036), iva_alta_nota.
--   · privado.fac_puede_emitir(prop) = no parado y iva_alta_ok puesto. Lo exigen fac_emitir (motivo 'sin_alta_iva') y fac_facturar_estancia.
--   · Se siguen creando estancias y recogiendo los datos de los huéspedes (fac_preparar, registro de ICNEA, formulario del enlace).
-- Parte B (migración facturas_104b_…): retirada de las 19 facturas emitidas (ninguna llegó a Hacienda: VeriFactu en «preparado», registros «pendiente»).
--   · Copia de seguridad completa en ajustes 'fac_retiro_20261210' (contadores, cadena VeriFactu, ids y códigos).
--   · fac_facturas: estado nuevo 'retirada', código con sufijo '-RET' (libera el número), motivo. No se ven en el enlace del huésped ni en la app del propietario.
--   · vf_registros de esas facturas → 'no_enviar'; vf_cadena y fac_contador a cero → la numeración empieza otra vez en 0001.
--   · fac_estancias 'facturada' → 'abierta' (se facturarán de nuevo cuando el propietario esté dado de alta), aviso_lista a null.
-- Parte C (migración facturas_104c_…): botón en la app del propietario (public.prop_iva_alta) y confirmación de Loto (privado.prop_iva_confirmar).
-- Nada se borra.

-- ===== B =====
alter table privado.fac_facturas drop constraint fac_facturas_estado_check;
alter table privado.fac_facturas add constraint fac_facturas_estado_check check (estado = any (array['borrador', 'emitida', 'anulada', 'retirada']));
drop index if exists privado.fac_facturas_reserva_tit;
create unique index fac_facturas_reserva_tit on privado.fac_facturas (reserva, titular_id)
  where estado not in ('anulada', 'retirada') and rectifica_id is null and not rehecha;

insert into ajustes (clave, valor) values ('fac_retiro_20261210', jsonb_build_object(
  'motivo', 'Chio 10/12/2026: los propietarios no pueden facturar hasta estar dados de alta en el IVA; se retiran todas y se empieza de cero',
  'facturas', (select jsonb_agg(jsonb_build_object('id', id, 'codigo', codigo, 'estado', estado, 'reserva_estancia', (select e.id from privado.fac_estancias e where e.reserva = f.reserva)) order by id)
                 from privado.fac_facturas f where estado = 'emitida'),
  'contador', (select jsonb_agg(to_jsonb(c)) from privado.fac_contador c),
  'vf_cadena', (select jsonb_agg(to_jsonb(v)) from privado.vf_cadena v),
  'estancias_facturadas', (select jsonb_agg(id) from privado.fac_estancias where estado = 'facturada')))
on conflict (clave) do nothing;

update privado.vf_registros set estado = 'no_enviar'
 where estado = 'pendiente' and factura_id in (select id from privado.fac_facturas where estado = 'emitida');
update privado.fac_facturas set estado = 'retirada', codigo = codigo || '-RET',
       motivo = 'Retirada el 10/12/2026: el propietario aún no estaba dado de alta en el IVA (Chio). Se volverá a emitir desde 0001.'
 where estado = 'emitida';
update privado.fac_estancias set estado = 'abierta', aviso_lista = null, actualizado = now() where estado = 'facturada';
update privado.fac_contador set ultimo = 0, huella = null;
update privado.vf_cadena set ultimo = null, huella = null;

do $$ declare d text; begin
  d := pg_get_functiondef('privado.fac_facturar_estancia(text)'::regprocedure);
  d := replace(d, $x$where reserva = e.reserva and titular_id = t.id and estado <> 'anulada' and rectifica_id is null$x$,
                  $x$where reserva = e.reserva and titular_id = t.id and estado not in ('anulada', 'retirada') and rectifica_id is null$x$);
  if d !~ 'retirada' then raise exception 'fac_facturar_estancia sin cambiar'; end if;
  execute d;
end $$;

-- ===== C =====
-- El propietario marca en su app que ya está dado de alta (o que ya hizo la modificación del 036). Loto lo comprueba con la copia y confirma.
create or replace function public.prop_iva_alta(p_k text, p_fecha date, p_nota text default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare pr privado.prop_propietarios;
begin
  pr := privado._prop(p_k);
  if pr.iva_alta_ok is not null then return jsonb_build_object('ok', false, 'motivo', 'ya_comprobada'); end if;
  if p_fecha is null then  -- «Corregir»: lo quita
    update privado.prop_propietarios set iva_alta_fecha = null, iva_alta_marcada = null, iva_alta_nota = null where id = pr.id;
    return jsonb_build_object('ok', true);
  end if;
  if p_fecha > (now() at time zone 'Europe/Madrid')::date + 60 or p_fecha < date '2000-01-01' then return jsonb_build_object('ok', false, 'motivo', 'fecha'); end if;
  update privado.prop_propietarios set iva_alta_fecha = p_fecha, iva_alta_marcada = now(), iva_alta_nota = left(nullif(trim(p_nota), ''), 300) where id = pr.id;
  insert into rec_notas (de, para, texto, importante, tipo)
  values ('Code', 'Claude', '🧾 ALTA EN EL IVA: el propietario de ' || array_to_string(pr.pisos, ' y ') || ' dice en su app que está dado de alta en el IVA desde el '
          || to_char(p_fecha, 'DD/MM/YYYY') || '. Ponlo en las Decisiones del panel de Chio: hay que ver la copia del 036 y, si está bien, '
          || 'confirmar con select privado.prop_iva_confirmar(''' || pr.id || '''). Hasta entonces no se factura en su nombre. Regla R-10.12-FACTURAS-PARADAS-ALTA-IVA.', true, 'nota');
  return jsonb_build_object('ok', true);
end $f$;
revoke all on function public.prop_iva_alta(text, date, text) from public;
grant execute on function public.prop_iva_alta(text, date, text) to anon, authenticated;

create or replace function privado.prop_iva_confirmar(p_id text, p_fecha date default null) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
begin
  update privado.prop_propietarios set iva_alta_ok = now(), iva_alta_fecha = coalesce(p_fecha, iva_alta_fecha) where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  return jsonb_build_object('ok', true, 'parado_general', coalesce((select (valor->>'fac_parado')::boolean from ajustes where clave = 'propietarios_app'), true));
end $f$;
revoke all on function privado.prop_iva_confirmar(text, date) from public, anon, authenticated;

-- prop_facturas devuelve el estado del alta
do $$ declare d text; begin
  d := pg_get_functiondef('public.prop_facturas(text)'::regprocedure);
  d := replace(d, $x$'fiscal_ok', privado.fac_fiscal_ok(pr.id),$x$,
                  $x$'fiscal_ok', privado.fac_fiscal_ok(pr.id),
    'iva_alta', jsonb_build_object('fecha', pr.iva_alta_fecha, 'marcada', pr.iva_alta_marcada, 'ok', pr.iva_alta_ok is not null,
                                   'parado', coalesce((cfg->>'fac_parado')::boolean, true)),  -- sql/104$x$);
  if d !~ 'iva_alta' then raise exception 'prop_facturas sin cambiar'; end if;
  execute d;
end $$;
