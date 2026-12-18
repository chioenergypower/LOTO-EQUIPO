-- 174 · Chio 18/12: los equipos (ciclismo y demás) no son "reservas sin pagar" ni se cancelan solos;
-- a Santi no le llegan avisos de reservas que crea Claude/Code; en «Activar pisos» se ve qué pisos son del equipo.
create or replace function privado._es_equipo(t text) returns boolean language sql immutable as $f$
  select coalesce(t, '') ~* '(lidl|trek|ciclis|cycling|visma|tudor|bike|\mteam\M|\mequipo\M)'
$f$;

do $do$
declare d text; n text;
begin
  -- 1) Agenda: «sin pagar» sin equipos
  d := pg_get_functiondef('public.rec_agenda(text,integer)'::regprocedure);
  n := replace(d, $a$from privado.rec_reservas r where r.estado in ('pendiente', 'creando', 'creada')), '[]'::jsonb));$a$,
                  $a$from privado.rec_reservas r where r.estado in ('pendiente', 'creando', 'creada')
              and not privado._es_equipo(coalesce(r.notas, '') || ' ' || coalesce(r.nombre, '') || ' ' || coalesce(r.apellidos, ''))), '[]'::jsonb));$a$);
  if n = d then raise exception '174: rec_agenda no cambia'; end if; execute n;

  -- 2) Alarma de pago 72 h + 8 h: los equipos fuera (no se escribe al cliente ni se cancela sola)
  d := pg_get_functiondef('public.rec_reserva_avisos_pago()'::regprocedure);
  n := replace(d, $a$and x.nombre not ilike 'PRUEBA%'$a$,
                  $a$and x.nombre not ilike 'PRUEBA%'
       and not privado._es_equipo(coalesce(x.notas, '') || ' ' || coalesce(x.nombre, '') || ' ' || coalesce(x.apellidos, ''))$a$);
  if n = d then raise exception '174: avisos_pago no cambia'; end if; execute n;

  -- 3) «La reserva hecha desde Recepción sigue sin crearse»: solo las que hace Recepción, no Claude/Code ni equipos
  d := pg_get_functiondef('privado.avisos_reloj(timestamptz)'::regprocedure);
  n := replace(d, $a$and (q.error is not null or q.icnea_id is null) loop$a$,
                  $a$and (q.error is not null or q.icnea_id is null)
                and coalesce(q.creado_por, '') not in ('Claude', 'Code')
                and not privado._es_equipo(coalesce(q.notas, '') || ' ' || coalesce(q.nombre, '')) loop$a$);
  if n = d then raise exception '174: avisos_reloj no cambia'; end if; execute n;

  -- 4) Activar pisos: nombre del equipo si el piso es para un equipo
  d := pg_get_functiondef('public.rec_activar_lista(text,date)'::regprocedure);
  n := replace(d, $a$'sitio', (select jsonb_build_object($a$,
                  $a$'equipo', (select s.cliente from estancias s where s.apartamento = t.apartamento and s.llegada <= f and s.salida > f
                                  and privado._es_equipo(s.cliente) order by s.llegada desc limit 1),
      'sitio', (select jsonb_build_object($a$);
  if n = d then raise exception '174: activar_lista no cambia'; end if; execute n;
end $do$;

-- Avisos viejos de reservas de Claude que ya están en ICNEA: dejan de salir como urgentes a Recepción.
update mensajes m set urgente = false
 where m.urgente and m.de = 'sistema' and m.para ilike 'recepci%' and m.ts > now() - interval '7 days'
   and m.texto like '%La reserva hecha desde Recepción%'
   and exists (select 1 from privado.avisos a join privado.rec_reservas q on q.id = (a.detalle ->> 'rec_reserva')::bigint
                where a.tipo = 'reserva_error' and a.apartamento = m.apartamento and q.icnea_id is not null
                  and (coalesce(q.creado_por, '') in ('Claude', 'Code') or privado._es_equipo(q.notas)));
