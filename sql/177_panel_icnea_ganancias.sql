-- 177 · Panel nuevo, fase 2 (19/12): calendario como ICNEA (barras de reservas, cierres, precios y pisos de TimeTree)
-- y lo que ve cada propietario (su cuenta del mes y sus documentos) desde «Ganancias». Solo lectura.
create or replace function public.chio_icnea_cal(p_k text, p_desde date, p_dias int, p_piso text default null)
returns jsonb language plpgsql stable security definer set search_path = public, privado as $f$
declare h date := _hoy(); d1 date; n int; d2 date; v_ext text[];
begin
  perform _chio(p_k);
  d1 := greatest(coalesce(p_desde, h), h - 62);
  n := least(greatest(coalesce(p_dias, 31), 1), case when p_piso is null then 62 else 120 end);
  d2 := d1 + n;
  select array(select jsonb_array_elements_text(coalesce(valor->'pisos', '[]'::jsonb))) into v_ext from ajustes where clave = 'externos_limpieza';
  v_ext := coalesce(v_ext, '{}');
  return jsonb_build_object('hoy', h, 'desde', d1, 'dias', n, 'pisos', (select coalesce(jsonb_agg(jsonb_build_object(
      'piso', a.id, 'edificio', a.edificio, 'propio', coalesce(a.propio, false), 'externo', a.id = any(v_ext),
      'res', coalesce((select jsonb_agg(jsonb_build_object('clave', r.clave, 'cliente', r.cliente, 'entrada', r.entrada, 'salida', r.salida,
            'canal', r.canal, 'total', r.total, 'estado', r.estado, 'noches', r.noches, 'pers', coalesce(r.adultos, 0) + coalesce(r.ninos, 0),
            'prop', coalesce(r.propietario, false), 'tel', r.telefono, 'hora', r.hora_llegada, 'origen', 'icnea') order by r.entrada)
          from privado.icnea_reservas r where r.apartamento = a.id and r.desaparecida is null and r.entrada < d2 and r.salida > d1), '[]'::jsonb)
        || coalesce((select jsonb_agg(jsonb_build_object('entrada', e.fecha, 'salida', s.fecha, 'origen', 'timetree', 'cliente', 'TimeTree') order by e.fecha)
          from tareas_limpieza e
          cross join lateral (select min(x.fecha) fecha from tareas_limpieza x where x.apartamento = e.apartamento and x.fecha > e.fecha
                                and x.tipo in ('salida', 'salida-entrada') and x.origen is distinct from 'prueba') s
          where a.id = any(v_ext) and e.apartamento = a.id and e.tipo in ('activar', 'entrada', 'salida-entrada') and e.origen is distinct from 'prueba'
            and e.fecha < d2 and coalesce(s.fecha, e.fecha + 1) > d1), '[]'::jsonb),
      'cierres', coalesce((select jsonb_agg(jsonb_build_object('desde', b.desde, 'hasta', b.hasta, 'tipo', b.tipo, 'motivo', b.motivo) order by b.desde)
          from bloqueos b where b.apartamento = a.id and b.desde < d2 and b.hasta >= d1), '[]'::jsonb),
      'precios', case when a.id = any(v_ext) then null else (select jsonb_agg((select t.precio_noche from tarifas t where t.apartamento = a.id
              and gd.d between t.desde and t.hasta order by t.cargado desc limit 1) order by gd.d)
          from (select g::date d from generate_series(d1::timestamp, (d2 - 1)::timestamp, interval '1 day') g) gd) end)
      order by (a.id = any(v_ext)), coalesce(a.propio, false) desc, a.id), '[]'::jsonb)
    from apartamentos a where a.id not in ('KOMODIN', 'Casa Chio') and (p_piso is null or a.id = p_piso)));
end $f$;
revoke all on function public.chio_icnea_cal(text, date, int, text) from public;
grant execute on function public.chio_icnea_cal(text, date, int, text) to anon, authenticated;

create or replace function public.chio_prop_piso(p_k text, p_piso text, p_mes text)
returns jsonb language plpgsql stable security definer set search_path = public, privado as $f$
declare v_mes text := coalesce(p_mes, to_char(_hoy(), 'YYYY-MM'));
begin
  perform _chio(p_k);
  if not exists (select 1 from apartamentos where id = p_piso) then return jsonb_build_object('error', 'no_existe'); end if;
  return jsonb_build_object('piso', p_piso, 'mes', v_mes,
    'propietarios', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'nombre', p.nombre)), '[]'::jsonb)
                       from privado.prop_propietarios p where p.activo and p_piso = any(p.pisos)),
    'cuenta', privado.prop_mes_json(p_piso, v_mes),
    'docs', (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'tipo', d.tipo, 'titulo', d.titulo, 'mes', d.mes, 'nombre', d.nombre_archivo,
              'fecha', coalesce(d.fecha, d.creado::date), 'importe', d.importe, 'para_firmar', d.para_firmar, 'firmado', d.firmado, 'visto', d.visto,
              'mio', d.subido_por_propietario, 'kb', round(length(d.b64) * 3 / 4 / 1024.0)) order by d.creado desc), '[]'::jsonb)
             from privado.prop_documentos d join privado.prop_propietarios p on p.id = d.propietario
             where d.visible and p_piso = any(p.pisos) and (d.piso = p_piso or d.piso is null)));
end $f$;
revoke all on function public.chio_prop_piso(text, text, text) from public;
grant execute on function public.chio_prop_piso(text, text, text) to anon, authenticated;

create or replace function public.chio_prop_doc(p_k text, p_id bigint)
returns jsonb language plpgsql stable security definer set search_path = public, privado as $f$
declare d privado.prop_documentos;
begin
  perform _chio(p_k);
  select * into d from privado.prop_documentos where id = p_id;
  if not found then return jsonb_build_object('error', 'no_existe'); end if;
  return jsonb_build_object('nombre', d.nombre_archivo, 'mime', d.mime, 'b64', d.b64);
end $f$;
revoke all on function public.chio_prop_doc(text, bigint) from public;
grant execute on function public.chio_prop_doc(text, bigint) to anon, authenticated;
