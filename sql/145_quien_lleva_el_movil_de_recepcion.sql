-- sql/145 · Chio 15/12/2026: el móvil de Recepción (una sola app, la del móvil de la empresa) lo lleva Santi o José Luis.
-- Martes y miércoles: José Luis (días de descanso de Santi). El resto: Santi. Desde Recepción › «📱 Móvil» se cambia el de cualquier día.
-- Mientras lo lleve otro, a Santi NO le llega nada al móvil: privado.avisar('recepcion'|'santi', …) va a quien lleve el móvil.
-- Ajuste: ajustes.recepcion_movil = {por_defecto, dias_semana (1=lunes … 7=domingo), cambios {fecha: persona}}.
-- Deshacer: volver privado.avisar a la versión anterior (cambiar las dos líneas marcadas «sql/145») y drop de las funciones nuevas.

insert into ajustes(clave, valor) values ('recepcion_movil',
  jsonb_build_object('por_defecto', 'santi', 'dias_semana', jsonb_build_object('2', 'jose_luis', '3', 'jose_luis'),
                     'cambios', jsonb_build_object('2026-12-15', 'jose_luis', '2026-12-16', 'jose_luis')))
on conflict (clave) do nothing;

create or replace function privado.recepcion_movil(p_fecha date default null)
returns text language sql stable security definer set search_path to 'public','privado' as $f$
  select coalesce(a.valor->'cambios'->>(coalesce(p_fecha, _hoy()))::text,
                  a.valor->'dias_semana'->>extract(isodow from coalesce(p_fecha, _hoy()))::int::text,
                  a.valor->>'por_defecto', 'santi')
  from ajustes a where a.clave = 'recepcion_movil'
  union all select 'santi' where not exists (select 1 from ajustes where clave = 'recepcion_movil')
  limit 1;
$f$;
revoke all on function privado.recepcion_movil(date) from public, anon, authenticated;

-- Para todas las apps: quién lleva hoy el móvil y los próximos 14 días.
create or replace function public.rec_movil(p_k text)
returns jsonb language plpgsql stable security definer set search_path to 'public','privado' as $f$
declare yo equipo; h date := _hoy();
begin
  yo := _quien(p_k);
  return jsonb_build_object(
    'hoy', h,
    'persona', privado.recepcion_movil(h),
    'nombre', (select nombre from equipo where id = privado.recepcion_movil(h)),
    'puede_cambiar', yo.rol ilike 'recep%' or yo.id in ('chio', 'santi', 'jose_luis'),
    'opciones', jsonb_build_array(jsonb_build_object('id', 'santi', 'nombre', (select nombre from equipo where id = 'santi')),
                                  jsonb_build_object('id', 'jose_luis', 'nombre', (select nombre from equipo where id = 'jose_luis'))),
    'dias', (select jsonb_agg(jsonb_build_object('fecha', g.d, 'persona', privado.recepcion_movil(g.d),
                     'nombre', (select nombre from equipo where id = privado.recepcion_movil(g.d))) order by g.d)
             from (select gs::date d from generate_series(h::timestamp, (h + 13)::timestamp, interval '1 day') gs) g));
end $f$;

create or replace function public.rec_movil_poner(p_k text, p_persona text, p_fecha date default null)
returns jsonb language plpgsql security definer set search_path to 'public','privado' as $f$
declare yo equipo; f date := coalesce(p_fecha, _hoy()); antes text; nom text;
begin
  yo := _quien(p_k);
  if not (yo.rol ilike 'recep%' or yo.id in ('chio', 'santi', 'jose_luis')) then raise exception 'solo_recepcion'; end if;
  if p_persona not in ('santi', 'jose_luis') then raise exception 'persona_no_valida'; end if;
  if f < _hoy() or f > _hoy() + 60 then raise exception 'fecha_no_valida'; end if;
  antes := privado.recepcion_movil(f);
  update ajustes set valor = jsonb_set(valor, '{cambios}', coalesce(valor->'cambios', '{}'::jsonb) || jsonb_build_object(f::text, p_persona))
   where clave = 'recepcion_movil';
  if antes is distinct from p_persona then
    select nombre into nom from equipo where id = p_persona;
    insert into mensajes(de, para, texto) values ('recepcion', 'limpieza',
      '📱 ' || case when f = _hoy() then 'Hoy' else 'El ' || to_char(f, 'DD/MM') end || ' el móvil de Recepción lo lleva ' || nom || '. Cualquier cosa, a él por la app («Mensajes») o al móvil de Recepción.');
    insert into rec_notas(de, para, texto, importante, tipo) values ('Code', 'Claude',
      '📱 ' || to_char(f, 'DD/MM') || ': el móvil de Recepción lo lleva ' || nom || ' (antes ' || coalesce((select nombre from equipo where id = antes), antes) || '). Ese día todo lo de Recepción es para ' || nom || '; a quien no lo lleva, no le escribas.', true, 'nota');
  end if;
  return jsonb_build_object('ok', true, 'persona', p_persona);
end $f$;

revoke all on function public.rec_movil(text), public.rec_movil_poner(text,text,date) from public;
grant execute on function public.rec_movil(text), public.rec_movil_poner(text,text,date) to anon, authenticated;

-- privado.avisar: lo de Recepción va solo a quien lleva el móvil; a Santi, si no lo lleva, no le llega nada.
do $p$
declare d text := pg_get_functiondef('privado.avisar(text,text,boolean)'::regprocedure);
  a1 text := $x$  elsif exists (select 1 from equipo where id = v_p and activo) then v_dest := array[v_p];$x$;
  b1 text := $x$  elsif v_p = 'santi' and privado.recepcion_movil(_hoy()) <> 'santi' then v_dest := array['recepcion']; -- sql/145
  elsif exists (select 1 from equipo where id = v_p and activo) then v_dest := array[v_p];$x$;
  a2 text := $x$(d = 'recepcion' and e.rol ilike 'recep%' and e.id <> 'chio')$x$;
  b2 text := $x$(d = 'recepcion' and e.id = privado.recepcion_movil(_hoy())) /* sql/145 */$x$;
begin
  if position(a1 in d) = 0 or position(a2 in d) = 0 then raise exception 'privado.avisar ha cambiado: revisar sql/145'; end if;
  d := replace(replace(d, a1, b1), a2, b2);
  execute d;
end $p$;
