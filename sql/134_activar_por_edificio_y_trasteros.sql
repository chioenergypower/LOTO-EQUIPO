-- 134 · «Activar pisos» de Recepción por edificio / portal / planta, con los datos de acceso del piso,
--       y bloque «TRASTEROS» para Recepción y Limpieza.  (Chio 11/12/2026, regla R-11.12-TRASTEROS; pedido nº 18)
--
-- Qué hace:
--   1) ajustes.trasteros = dónde está cada cosa (texto que mantiene Claude recepción; sin códigos).
--   2) public.trasteros(p_k): lo devuelve a cualquier persona activa del equipo (para la app de Limpieza).
--   3) public.rec_activar_lista: cada piso lleva además «sitio» (edificio, portal, planta, puerta, parking,
--      llave, cajetín, código, acceso) y la respuesta lleva «trasteros». El código de cajetín solo sale de la
--      base con el enlace de Recepción (igual que ya pasa en la pestaña «Apartamentos»); NUNCA está en el repo.
--
-- Deshacer:
--   drop function public.trasteros(text);
--   delete from ajustes where clave = 'trasteros';
--   y volver a crear public.rec_activar_lista sin las líneas marcadas con «-- 134».
--   (La app antigua no usa «sitio» ni «trasteros»: funciona igual con esta función.)

insert into ajustes(clave, valor) values ('trasteros', jsonb_build_object(
  'donde', 'Todos en Alpes 2',
  'lista', jsonb_build_array(
    jsonb_build_object('n', '1', 'que', 'Productos de limpieza'),
    jsonb_build_object('n', '2', 'que', 'Ropa sucia'),
    jsonb_build_object('n', '3', 'que', 'Ropa limpia (sábanas) y llaves. En su cajetín está la llave del trastero 55'),
    jsonb_build_object('n', '4', 'que', 'Ropa de reposición'),
    jsonb_build_object('n', '55 · SOL', 'que', 'Lo de IKEA: tostadoras, cafeteras, radiadores y lo que haga falta reponer'),
    jsonb_build_object('n', '56 · LUNA', 'que', 'Cunas, nórdicos, almohadas'),
    jsonb_build_object('n', 'Ganesh · plaza 60', 'que', 'Radiadores y electrodomésticos grandes (mismo número que su plaza de parking)'))))
on conflict (clave) do nothing;

create or replace function public.trasteros(p_k text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
begin
  if not exists (select 1 from equipo where clave = p_k and activo) then
    raise exception 'enlace_no_valido' using errcode = 'P0001';
  end if;
  return coalesce((select valor from ajustes where clave = 'trasteros'), '{}'::jsonb);
end $function$;
revoke all on function public.trasteros(text) from public;
grant execute on function public.trasteros(text) to anon, authenticated;

create or replace function public.rec_activar_lista(p_k text, p_fecha date default null::date)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare yo equipo; f date := coalesce(p_fecha, (now() at time zone 'Europe/Madrid')::date);
begin
  select * into yo from equipo where clave = p_k and activo and rol = 'recepcion';
  if yo is null then raise exception 'enlace_no_valido' using errcode = 'P0001'; end if;
  return jsonb_build_object('fecha', f,
    'trasteros', coalesce((select valor from ajustes where clave = 'trasteros'), '{}'::jsonb),   -- 134
    'pisos', coalesce((
    select jsonb_agg(jsonb_build_object('id', t.id, 'apartamento', t.apartamento, 'tipo', t.tipo, 'hora_entrada', t.hora_entrada,
      'energia', t.energia, 'peticiones', t.peticiones, 'limpio', t.fin, 'activado', t.activado, 'activado_por', t.activado_por,
      'sitio', (select jsonb_build_object('edificio', a.edificio, 'portal', a.portal, 'planta', a.planta, 'puerta', a.puerta,   -- 134
                  'parking', a.parking, 'llave', a.llave, 'cajetin', a.cajetin, 'codigo', a.codigo, 'acceso', a.acceso)          -- 134
                from apartamentos a where a.id = t.apartamento),                                                                -- 134
      'sucio', (select jsonb_build_object('hora', to_char(s.creado at time zone 'Europe/Madrid', 'HH24:MI'), 'por', s.avisado_por, 'nota', s.nota,
                  'personas', privado._nombres(t.personas), 'limpio', s.limpio,
                  'llamar', case when s.limpio is null then privado._tels(t.personas) else '[]'::jsonb end,
                  'empezado', to_char(t.inicio at time zone 'Europe/Madrid', 'HH24:MI'))
                from privado.pisos_sucios s where s.tarea = t.id order by s.id desc limit 1),
      'reposiciones', (select coalesce(jsonb_agg(jsonb_build_object('objeto', r.objeto, 'precio', r.precio)), '[]') from reposiciones r
                       where r.apartamento = t.apartamento and (r.creado at time zone 'Europe/Madrid')::date = f),
      'partes', (select coalesce(jsonb_agg(jsonb_build_object('descripcion', p.descripcion, 'urgente', p.urgente, 'estado', p.estado)), '[]') from partes p
                       where p.apartamento = t.apartamento and p.cerrado is null))
      order by t.activado nulls first, t.hora_entrada nulls last, t.apartamento)
    from tareas_limpieza t where t.fecha = f and t.tipo in ('activar','entrada','salida-entrada')), '[]'));
end $function$;
