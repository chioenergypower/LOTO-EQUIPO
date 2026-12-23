-- 198 · Chio 23/12: martes y miércoles el móvil de Recepción lo lleva José Luis.
-- La app de Recepción entra con la cuenta de Santi; desde ahora, el día que el móvil
-- es de otro (privado.recepcion_movil), todo lo que se hace en ella se apunta a esa persona
-- (saludo, activado por, tiempo de activar, notas, respuestas, piso sucio…).
-- Si Santi pone en «📱 Móvil» que lo lleva él, vuelve a ser Santi.

create or replace function privado.rec_quien(r equipo) returns equipo
language plpgsql stable security definer set search_path to 'public', 'privado' as $$
declare v text; x equipo;
begin
  if r.id is distinct from 'santi' then return r; end if;
  v := privado.recepcion_movil(_hoy());
  if v is null or v = r.id then return r; end if;
  select * into x from equipo where id = v and activo;
  if found then return x; end if;
  return r;
end $$;
revoke all on function privado.rec_quien(equipo) from public, anon, authenticated;

do $$
declare f text; d text; d2 text;
begin
  -- _rec(p_k) y _recepcion(): devuelven a quien lleva el móvil
  d := pg_get_functiondef('public._rec(text)'::regprocedure);
  d2 := replace(d, E'  return r;\nend', E'  return privado.rec_quien(r);\nend');
  if d2 = d then raise exception 'no cambió _rec'; end if; execute d2;

  d := pg_get_functiondef('public._recepcion()'::regprocedure);
  d2 := replace(d, E' return yo;\nend', E' return privado.rec_quien(yo);\nend');
  if d2 = d then raise exception 'no cambió _recepcion'; end if; execute d2;

  -- Las que leen la llave directamente
  foreach f in array array['public.rec_activado(text,bigint,boolean)','public.rec_activar_turno(text,text)',
                           'public.rec_nota_responder(text,bigint,text)','public.rec_piso_sucio(text,bigint,text)'] loop
    d := pg_get_functiondef(f::regprocedure);
    d2 := regexp_replace(d, '(if yo is null then raise exception ''enlace_no_valido''[^;]*; end if;)', '\1 yo := privado.rec_quien(yo);');
    if d2 = d then raise exception 'no cambió %', f; end if; execute d2;
  end loop;
end $$;

-- Lo ya apuntado mal: activaciones de días de José Luis que salían «por Santi»
update tareas_limpieza set activado_por = 'José Luis'
 where activado_por = 'Santi' and fecha >= '2026-12-15' and privado.recepcion_movil(fecha) = 'jose_luis';

-- Ronda de activar del 22/12 (día de José Luis) que se quedó abierta: a su nombre y cerrada en su última activación
update rec_turnos_activar set persona = 'jose_luis',
       fin = coalesce(fin, (select max(activado) from tareas_limpieza where fecha = '2026-12-22' and activado_por = 'José Luis')),
       pisos = coalesce(pisos, (select count(*) from tareas_limpieza where fecha = '2026-12-22' and activado_por = 'José Luis'))
 where id = 11 and persona = 'santi' and fecha = '2026-12-22';
