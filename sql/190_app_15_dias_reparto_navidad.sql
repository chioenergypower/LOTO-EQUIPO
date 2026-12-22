-- ⚠️ ESTADO 22/12: EN CURSO. Aplicado en la base solo el ajuste reparto_navidad, _navidad y _parejas_navidad. Falta el resto (B a F) y completar este fichero.
-- 190 · Chio 22/12/2026 · R-22.12-APP-15-DIAS-TODOS-ACTUALIZADA y R-22.12-TODOS-TRABAJAN-HASTA-FIN-NAVIDAD
-- Por qué: a Grishell, Denzel… no les salía trabajo en la app. El reparto automático solo llamaba a los primeros del orden
-- (hasta 5 pisos, Yudi + Julieta; con más, dos parejas). Hasta fin de Navidad trabajan TODOS, en tres parejas fijas.
--
-- Qué hace:
--  A) Ajuste «reparto_navidad» (hasta qué día, las parejas y quién activa). Fuera de esas fechas todo sigue como antes.
--  B) plan_reparto: en Navidad usa las parejas fijas (1 pareja hasta 6 pisos; 2 hasta 12; 3 si hay 3 o más salida-entrada,
--     15 pisos o más, o no caben). Suite Avalanch solo con Yudi o Julieta; Nature nunca con Yudi ni Julieta. Activar: Santi.
--  C) pareja_con_menos (tarea nueva de la sincronización en un día vacío): pareja fija en vez de Yudi + Julieta.
--  D) Aviso de cambios de hoy y mañana (hora o personas) a cada persona en su app y a Claude en rec_notas.
--  E) Alerta de huecos a las 08:00: alguien sin ninguna tarea en 15 días, tareas sin persona, pareja con más de 6 pisos.
--  F) El reparto se recalcula también cada noche (23:00) y cada mañana (08:15), además de con cada reserva nueva. Ventana: 15 días.
-- Qué NO cambia: la sincronización ya no pisaba personas, horas ni nota. Las tareas de reservas canceladas se siguen
--  quitando (queda copia entera en privado.icnea_cambios, accion 'tarea_quitada'): marcarlas en vez de quitarlas obligaría a
--  cambiar todos los contadores y vigías; pendiente de decidir con Chio.
-- Deshacer: delete from ajustes where clave = 'reparto_navidad';  (todo vuelve al reparto de antes)
--           select cron.unschedule('reparto-noche'); select cron.unschedule('reparto-manana'); select cron.unschedule('huecos-vigia');
--           drop trigger trg_aviso_cambio_tarea on tareas_limpieza;

-- A) -----------------------------------------------------------------------------------------------
insert into ajustes(clave, valor) values ('reparto_navidad', jsonb_build_object(
  'hasta', '2027-01-10', 'activa', 'santi',
  'parejas', jsonb_build_array(jsonb_build_array('yudi', 'denzel'), jsonb_build_array('grishell', 'seba'), jsonb_build_array('julieta', 'jose_luis'))))
on conflict (clave) do nothing;
update ajustes set valor = to_jsonb(15) where clave = 'reparto_dias';

create or replace function privado._navidad(p_fecha date)
 returns jsonb language sql stable security definer set search_path to 'public', 'privado'
as $f$
  select valor from ajustes
   where clave = 'reparto_navidad' and p_fecha <= (valor->>'hasta')::date and jsonb_array_length(coalesce(valor->'parejas', '[]')) > 0
$f$;

-- Suite Avalanch: siempre Yudi o Julieta, nunca José Luis ni Seba. Nature: nunca Yudi ni Julieta (Chio 21/12).
create or replace function privado.equipo_vale_piso(p_apartamento text, p_personas text[])
 returns boolean language sql immutable
as $f$ select (p_apartamento <> 'Suite Avalanch' or (not p_personas && array['jose_luis','seba'] and p_personas && array['yudi','julieta']))
          and (p_apartamento <> 'Nature' or not p_personas && array['yudi','julieta']) $f$;

-- Las parejas de un día de Navidad. p_fijos = equipos que ya tienen pisos fijos ese día (a mano o empezados).
create or replace function privado._parejas_navidad(p_fecha date, p_pisos int, p_se int, p_suite boolean, p_nature boolean, p_fijos jsonb)
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado'
as $f$
declare
  cfg jsonb := privado._navidad(p_fecha);
  aus text[] := privado.ausentes_dia(p_fecha);
  fij text[] := array(select distinct e from jsonb_array_elements(coalesce(p_fijos, '[]')) g, jsonb_array_elements_text(g) e);
  rot int := ((p_fecha - date '2026-01-05') % 3 + 3) % 3;
  sueltos text[] := '{}'; par text[]; o int := 0; np int; i int;
  cand jsonb := '[]'; res jsonb := '[]'; g jsonb;
begin
  if cfg is null then return null; end if;
  for g in select v from jsonb_array_elements(cfg->'parejas') v loop
    o := o + 1;
    par := array(select e from jsonb_array_elements_text(g) e
                 where e <> all(aus) and exists (select 1 from equipo q where q.id = e and q.activo));
    if cardinality(par) >= 2 then
      -- si alguno ya va ese día en otro equipo fijo distinto, esta pareja no se usa (nadie en dos sitios)
      if par && fij and not exists (select 1 from jsonb_array_elements(coalesce(p_fijos, '[]')) f
                                    where array(select e from jsonb_array_elements_text(f) e order by 1) = array(select e from unnest(par) e order by 1)) then
        continue;
      end if;
      cand := cand || jsonb_build_object('p', to_jsonb(par), 'o', o, 'fijo', par && fij);
    elsif cardinality(par) = 1 and not par && fij then
      sueltos := sueltos || par;
    end if;
  end loop;
  -- quien se queda sin pareja (el compañero no está) se une a otra pareja, si las reglas lo permiten
  for i in 1..coalesce(cardinality(sueltos), 0) loop
    select jsonb_agg(case when x.n = y.n then jsonb_set(x.v, '{p}', (x.v->'p') || to_jsonb(sueltos[i])) else x.v end order by x.n) into g
    from jsonb_array_elements(cand) with ordinality x(v, n),
         (select n from jsonb_array_elements(cand) with ordinality z(v, n)
           where jsonb_array_length(z.v->'p') = 2
             and privado.equipo_vale(p_fecha, array(select jsonb_array_elements_text(z.v->'p')) || sueltos[i]) order by n limit 1) y;
    if g is not null then cand := g; end if;
  end loop;
  if jsonb_array_length(cand) = 0 then
    if cardinality(sueltos) >= 2 and privado.equipo_vale(p_fecha, sueltos[1:2]) then return jsonb_build_array(to_jsonb(sueltos[1:2])); end if;
    return null;
  end if;

  np := case when p_se >= 3 or p_pisos >= 15 then 3 when p_pisos > 6 then 2 else 1 end;
  np := greatest(np, ceil(p_pisos / 6.0)::int);
  np := least(np, jsonb_array_length(cand), greatest(p_pisos, 1));

  -- orden: primero las que ya tienen pisos fijos ese día; con 1 o 2 pisos, descansan Yudi y Julieta; después, por turno
  select coalesce(jsonb_agg(s.v order by s.k), '[]') into cand from (
    select x.v, row_number() over (order by (x.v->>'fijo')::boolean desc,
             case when p_pisos <= 2 and not p_suite and (x.v->'p') ?| array['yudi','julieta'] then 1 else 0 end,
             ((x.v->>'o')::int - 1 - rot + 3) % 3) k
    from jsonb_array_elements(cand) x(v)) s;
  for i in 0..np - 1 loop res := res || jsonb_build_array(cand->i->'p'); end loop;

  if p_suite and not exists (select 1 from jsonb_array_elements(res) r where privado.equipo_vale_piso('Suite Avalanch', array(select jsonb_array_elements_text(r)))) then
    select x.v->'p' into g from jsonb_array_elements(cand) with ordinality x(v, n)
     where privado.equipo_vale_piso('Suite Avalanch', array(select jsonb_array_elements_text(x.v->'p'))) order by n limit 1;
    if g is not null then
      if p_pisos <= 6 and not p_nature and p_se < 3 then res := jsonb_build_array(g); else res := res || jsonb_build_array(g); end if;
    end if;
  end if;
  if p_nature and not exists (select 1 from jsonb_array_elements(res) r where privado.equipo_vale_piso('Nature', array(select jsonb_array_elements_text(r)))) then
    select x.v->'p' into g from jsonb_array_elements(cand) with ordinality x(v, n)
     where privado.equipo_vale_piso('Nature', array(select jsonb_array_elements_text(x.v->'p'))) order by n limit 1;
    if g is not null then res := res || jsonb_build_array(g); end if;
  end if;
  return res;
end $f$;
