-- 176 · Panel de Chio nuevo (19/12): calendario de Limpieza y de Recepción por días, y cambiar de equipo una tarea.
-- Solo lectura + un cambio (personas de una tarea) que pasa por privado.tarea_personas (avisa a las apps como siempre).
create or replace function public.chio_semana(p_k text, p_desde date, p_dias int)
returns jsonb language plpgsql stable security definer set search_path = public, privado as $f$
declare h date := _hoy(); d1 date; n int;
begin
  perform _chio(p_k);
  d1 := greatest(coalesce(p_desde, h), h - 31); n := least(greatest(coalesce(p_dias, 7), 1), 42);
  return jsonb_build_object('hoy', h, 'desde', d1, 'dias', (select jsonb_agg(x order by x->>'fecha') from (
    select jsonb_build_object(
      'fecha', g.d,
      'tareas', coalesce((select jsonb_agg(jsonb_build_object(
          'id', t.id, 'piso', t.apartamento, 'tipo', t.tipo, 'hs', t.hora_salida, 'he', t.hora_entrada,
          'per', coalesce(to_jsonb(t.personas), '[]'), 'min', coalesce(a.minutos, 60), 'ed', a.edificio,
          'ini', t.inicio, 'fin', t.fin, 'act', t.activado, 'actp', t.activado_por, 'pet', t.peticiones, 'nota', t.nota,
          'camas', coalesce(to_jsonb(t.solo_camas), '[]'), 'eq', (select s.cliente from estancias s where s.apartamento = t.apartamento
               and s.llegada <= g.d and s.salida > g.d and privado._es_equipo(s.cliente) order by s.llegada desc limit 1))
          order by t.hora_salida nulls last, t.apartamento)
        from tareas_limpieza t left join apartamentos a on a.id = t.apartamento
        where t.fecha = g.d and t.origen is distinct from 'prueba'), '[]'),
      'llegadas', coalesce((select jsonb_agg(jsonb_build_object(
          'piso', r.apartamento, 'cliente', r.cliente, 'tel', r.telefono, 'hora', r.hora_llegada, 'noches', r.noches,
          'ad', r.adultos, 'ni', r.ninos, 'be', r.bebes, 'total', r.total, 'canal', r.canal, 'estado', r.estado,
          'salida', r.salida, 'extras', r.extras_detalle, 'obs', nullif(concat_ws(' · ', nullif(r.obs_reserva, ''), nullif(r.obs_llegada, '')), ''),
          'idioma', r.idioma,
          'tarea', (select jsonb_build_object('id', t.id, 'tipo', t.tipo, 'act', t.activado, 'fin', t.fin, 'pet', t.peticiones)
                      from tareas_limpieza t where t.fecha = g.d and t.apartamento = r.apartamento and t.origen is distinct from 'prueba'
                      order by (t.tipo in ('activar','salida-entrada','entrada')) desc limit 1),
          'llegado', (select s.llegado from estancias s where s.apartamento = r.apartamento and s.llegada = g.d limit 1))
          order by coalesce(r.hora_llegada, '99'), r.apartamento)
        from privado.icnea_reservas r where r.entrada = g.d and r.desaparecida is null), '[]'),
      'otras', coalesce((select jsonb_agg(jsonb_build_object('piso', s.apartamento, 'cliente', s.cliente, 'origen', s.origen,
          'hora', s.hora_entrada, 'llegado', s.llegado) order by s.hora_entrada nulls last)
        from estancias s where s.llegada = g.d
          and not exists (select 1 from privado.icnea_reservas r where r.entrada = g.d and r.apartamento = s.apartamento and r.desaparecida is null)), '[]'),
      'salidas', (select count(*) from privado.icnea_reservas r where r.salida = g.d and r.desaparecida is null)
    ) x
    from (select gs::date d from generate_series(d1::timestamp, (d1 + n - 1)::timestamp, interval '1 day') gs) g) z),
    'personas', (select jsonb_agg(jsonb_build_object('id', e.id, 'nombre', e.nombre, 'rol', e.rol) order by e.nombre)
                   from equipo e where e.activo and e.rol in ('limpieza','mantenimiento')),
    'pisos', (select jsonb_agg(a.id order by a.id) from apartamentos a where a.id not in ('KOMODIN','Casa Chio')));
end $f$;
revoke all on function public.chio_semana(text, date, int) from public;
grant execute on function public.chio_semana(text, date, int) to anon, authenticated;

create or replace function public.chio_tarea_mover(p_k text, p_id bigint, p_personas text[])
returns jsonb language plpgsql security definer set search_path = public, privado as $f$
begin
  perform _chio(p_k);
  if p_personas is null or cardinality(p_personas) = 0 then return jsonb_build_object('ok', false, 'motivo', 'sin_personas'); end if;
  return privado.tarea_personas(p_id, p_personas, null, 'Chio');
end $f$;
revoke all on function public.chio_tarea_mover(text, bigint, text[]) from public;
grant execute on function public.chio_tarea_mover(text, bigint, text[]) to anon, authenticated;
