-- 97 · Facturas: reservas cuyo importe lo confirma el PROPIETARIO (Interhome en Bellevue) + rehacer una factura (Chio, 10/12/2026)
-- «Lo de Interhome lo tendrá que facturar el propietario: nosotros hacemos la factura, los datos y todo, pero que él confirme
--  los importes de la reserva. Eso es súper importante.»
-- Las reservas de Interhome entran en ICNEA con 100 € de relleno (canal «Página web» / «directa/web»), así que su factura
-- NO se emite hasta que el propietario dé el importe real.
--
--  · ajustes.propietarios_app.fac_importe_propietario = {"bellevue": ["Página web", "directa/web"]}: propietario → canales
--    cuyo importe tiene que confirmar él (Booking y los demás portales llevan el precio de verdad y se facturan solos).
--  · fac_estancias: columnas nuevas importe_propietario, importe_por, importe_en (nada se borra).
--  · privado.fac_importe_propietario(reserva, importe, por): apunta el importe que dice el propietario; si el huésped ya
--    llegó, se factura en ese momento con ese importe.
--  · privado.fac_falta_importe: las que esperan el importe del propietario.
--  · privado.fac_rehacer(reserva, motivo): anula con rectificativa(s) todo lo emitido de una estancia y la deja abierta
--    para volver a facturarla (importe mal, o el huésped la quiere a nombre de su empresa).
--  · La factura de Bellevue del 04/12 (100 € de relleno) se anula con su rectificativa y queda esperando el importe.

alter table privado.fac_estancias add column if not exists importe_propietario numeric(10,2);
alter table privado.fac_estancias add column if not exists importe_por text;
alter table privado.fac_estancias add column if not exists importe_en timestamptz;
alter table privado.fac_facturas add column if not exists rehecha boolean not null default false;
comment on column privado.fac_facturas.rehecha is 'Factura original anulada del todo con rectificativa para volver a hacerla (privado.fac_rehacer, sql/97).';
-- una sola factura VIVA por reserva y titular (las rehechas ya no cuentan)
drop index if exists privado.fac_facturas_reserva_tit;
create unique index fac_facturas_reserva_tit on privado.fac_facturas (reserva, titular_id) where estado <> 'anulada' and rectifica_id is null and not rehecha;
comment on column privado.fac_estancias.importe_propietario is 'Importe de la estancia que confirma el propietario (reservas de Interhome, sql/97). Si está, la factura usa este y no el de ICNEA.';

update ajustes set valor = valor || jsonb_build_object('fac_importe_propietario', jsonb_build_object('bellevue', jsonb_build_array('Página web', 'directa/web')))
 where clave = 'propietarios_app' and not (valor ? 'fac_importe_propietario');

create or replace function privado.fac_pide_importe(p_prop text, p_canal text) returns boolean
language sql stable security definer set search_path to 'public', 'privado' as $f$
  select coalesce((select (valor->'fac_importe_propietario'->p_prop) ? coalesce(p_canal, '') from ajustes where clave = 'propietarios_app'), false)
$f$;
revoke all on function privado.fac_pide_importe(text, text) from public, anon, authenticated;

-- ── facturar: espera el importe del propietario si hace falta; no cuenta facturas ya anuladas por rectificativa ──
do $$
declare d text;
begin
  d := pg_get_functiondef('privado.fac_facturar_estancia(text)'::regprocedure);
  d := replace(d, E'  if not pr.facturas_activas or not privado.fac_fiscal_ok(e.propietario) then return 0; end if;\n',
    E'  if not pr.facturas_activas or not privado.fac_fiscal_ok(e.propietario) then return 0; end if;\n' ||
    E'  if e.importe_propietario is not null then e.total := e.importe_propietario;          -- sql/97: importe que confirma el propietario\n' ||
    E'  elsif privado.fac_pide_importe(e.propietario, e.canal) then return 0; end if;\n');
  d := replace(d, 'select id into v_id from privado.fac_facturas where reserva = e.reserva and titular_id = t.id and estado <> ''anulada'' and rectifica_id is null;',
    'select id into v_id from privado.fac_facturas f0 where reserva = e.reserva and titular_id = t.id and estado <> ''anulada'' and rectifica_id is null' ||
    ' and not f0.rehecha;');
  if d !~ 'fac_pide_importe' or d !~ 'not f0.rehecha' then raise exception 'sql/97: fac_facturar_estancia no encaja'; end if;
  execute d;
  -- rectificar por diferencias: solo sobre las facturas vivas
  d := pg_get_functiondef('privado.fac_rectificar(text,text)'::regprocedure);
  d := replace(d, 'where reserva = p_reserva and estado = ''emitida'' and rectifica_id is null', 'where reserva = p_reserva and estado = ''emitida'' and rectifica_id is null and not rehecha');
  if (length(d) - length(replace(d, 'and not rehecha', ''))) / length('and not rehecha') <> 2 then raise exception 'sql/97: fac_rectificar no encaja'; end if;
  execute d;
end $$;

-- ── revisar: si el propietario dio el importe, ese es el bueno ──
create or replace view privado.fac_revisar as
  select e.reserva, e.propietario, e.piso, e.entrada, e.salida, s.facturado,
         case when r.clave is null or r.desaparecida is not null or r.estado not in ('confirmed', 'pre_paid') then 0 else coalesce(e.importe_propietario, round(r.total, 2)) end as ahora,
         case when r.clave is null or r.desaparecida is not null or r.estado not in ('confirmed', 'pre_paid') then 'cancelada' else 'cambia_importe' end as que
    from privado.fac_estancias e
    join (select reserva, sum(total) as facturado from privado.fac_facturas where estado = 'emitida' group by 1) s on s.reserva = e.reserva
    left join privado.icnea_reservas r on r.clave = e.reserva
   where e.estado = 'facturada'
     and s.facturado <> case when r.clave is null or r.desaparecida is not null or r.estado not in ('confirmed', 'pre_paid') then 0 else coalesce(e.importe_propietario, round(r.total, 2)) end;

-- ── rehacer: anula lo emitido con rectificativa(s) y deja la estancia abierta ──
create or replace function privado.fac_rehacer(p_reserva text, p_motivo text) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare o record; v_id bigint; x jsonb; ne int := 0;
begin
  perform pg_advisory_xact_lock(hashtext('fac:' || p_reserva));
  if length(trim(coalesce(p_motivo, ''))) < 5 then return jsonb_build_object('ok', false, 'motivo', 'falta_motivo'); end if;
  for o in select f.*, (select coalesce(sum(z.total), 0) from privado.fac_facturas z where (z.id = f.id or z.rectifica_id = f.id) and z.estado = 'emitida') as vivo
             from privado.fac_facturas f where f.reserva = p_reserva and f.estado = 'emitida' and f.rectifica_id is null and not f.rehecha order by f.id loop
    if o.vivo = 0 then continue; end if;
    insert into privado.fac_facturas (propietario, piso, reserva, entrada, salida, noches, total, iva_pct, base, iva, tipo, titular_id, pct, rectifica_id, motivo, destinatario)
    values (o.propietario, o.piso, o.reserva, o.entrada, o.salida, o.noches, -o.vivo, o.iva_pct,
            -o.vivo - round(-o.vivo * o.iva_pct / (100 + o.iva_pct), 2), round(-o.vivo * o.iva_pct / (100 + o.iva_pct), 2), o.tipo, o.titular_id, o.pct, o.id, trim(p_motivo), o.destinatario)
    returning id into v_id;
    x := privado.fac_emitir(v_id);
    if not coalesce((x->>'ok')::boolean, false) then raise exception 'no se pudo emitir la rectificativa: %', x; end if;
    update privado.fac_facturas set rehecha = true where id = o.id;
    ne := ne + 1;
  end loop;
  if ne = 0 then return jsonb_build_object('ok', false, 'motivo', 'nada_que_rehacer'); end if;
  update privado.fac_estancias set estado = 'abierta', aviso_lista = null, actualizado = now() where reserva = p_reserva;
  return jsonb_build_object('ok', true, 'rectificativas', ne);
end $f$;
revoke all on function privado.fac_rehacer(text, text) from public, anon, authenticated;

-- ── el propietario confirma el importe ──
create or replace function privado.fac_importe_propietario(p_reserva text, p_importe numeric, p_por text default 'Chio') returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare e privado.fac_estancias; n int;
begin
  select * into e from privado.fac_estancias where reserva = p_reserva for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  if e.estado <> 'abierta' then return jsonb_build_object('ok', false, 'motivo', 'ya_facturada', 'ayuda', 'si el importe está mal: privado.fac_rehacer(reserva, motivo) y después esto'); end if;
  if p_importe is null or p_importe <= 0 or p_importe > 50000 then return jsonb_build_object('ok', false, 'motivo', 'importe'); end if;
  update privado.fac_estancias set importe_propietario = round(p_importe, 2), importe_por = coalesce(nullif(trim(p_por), ''), 'Chio'), importe_en = now(), actualizado = now()
   where reserva = p_reserva;
  n := privado.fac_facturar_estancia(p_reserva);
  return jsonb_build_object('ok', true, 'emitidas', n);
end $f$;
revoke all on function privado.fac_importe_propietario(text, numeric, text) from public, anon, authenticated;

create or replace view privado.fac_falta_importe as
  select e.reserva, e.propietario, e.piso, e.canal, e.entrada, e.salida, e.noches, e.total as importe_icnea,
         e.entrada <= (now() at time zone 'Europe/Madrid')::date as ya_llego
    from privado.fac_estancias e
   where e.estado = 'abierta' and e.importe_propietario is null and privado.fac_pide_importe(e.propietario, e.canal)
   order by e.entrada;

-- ── la factura de relleno de Bellevue (04/12, 100 €): se anula y queda esperando el importe del propietario ──
select privado.fac_rehacer(e.reserva, 'Anulada: el importe de la reserva de Interhome lo tiene que confirmar el propietario')
  from privado.fac_estancias e
 where e.propietario = 'bellevue' and e.estado = 'facturada' and privado.fac_pide_importe(e.propietario, e.canal);
