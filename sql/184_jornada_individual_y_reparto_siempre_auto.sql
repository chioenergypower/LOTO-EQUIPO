-- 184 · Chio 21/12/2026:
-- A) «Cada trabajador trabaja por individual»: que tu compañero empiece o termine NO empieza ni termina tu jornada
--    (R-21.12-JORNADA-INDIVIDUAL). Antes, al pulsar «Empiezo» en un piso compartido se abría también la jornada del compañero,
--    y al terminar la jornada se cerraba la del compañero si ya no le quedaban pisos. Ahora cada uno la suya.
--    (Si a alguien se le olvida «Comenzar jornada», se sigue abriendo SOLA la SUYA al pulsar «Empiezo» en su primer piso.)
-- B) «En el reparto nunca pongo nada a mano»: cambiar a alguien de piso ya NO congela ese piso; el reparto automático
--    lo sigue renovando con cada reserva nueva (R-21.12-REPARTO-SIEMPRE-AUTOMATICO). Hoy y mañana siguen quietos
--    (reparto_congelar_dias = 2) para no mover a nadie que ya sabe lo que tiene.
-- Deshacer: volver a crear public.tarea, public.jornada y privado.trg_personas_manual de antes (historial del repo).

-- A) -----------------------------------------------------------------------------------------------
do $d$
declare v text := pg_get_functiondef('public.tarea(text,bigint,text)'::regprocedure);
        a text := '      if yo.id = any(t.personas) then
        perform privado.jornada_asegurar(x, ini, yo.id, t.apartamento) from unnest(t.personas) x where x <> yo.id;
      end if;
';
begin
  if position(a in v) = 0 then raise exception 'tarea: no encuentro el ancla'; end if;
  execute replace(v, a, '      -- 184: la jornada del compañero NO se abre (cada uno la suya, R-21.12-JORNADA-INDIVIDUAL)
');
end $d$;

do $d$
declare v text := pg_get_functiondef('public.jornada(text,text)'::regprocedure);
        a text := '    if found and privado._aj(''jornada_sola'', ''false'') = ''true'' then';
begin
  if position(a in v) = 0 then raise exception 'jornada: no encuentro el ancla'; end if;
  -- 184: terminar cierra SOLO tu jornada (el bloque que cerraba la del compañero queda apagado)
  execute replace(v, a, '    if false then  -- 184: antes cerraba también la del compañero (R-21.12-JORNADA-INDIVIDUAL)');
end $d$;

-- B) -----------------------------------------------------------------------------------------------
create or replace function privado.trg_personas_manual()
 returns trigger language plpgsql
as $f$
begin
  -- 184: un cambio de personas ya NO deja el piso «a mano»: el reparto lo sigue renovando solo (Chio 21/12).
  -- Solo si algún día Chio enciende el ajuste reparto_respeta_cambios = true se volvería a congelar.
  if new.personas is distinct from old.personas
     and coalesce(current_setting('loto.auto', true), '') <> 'si'
     and privado._aj('reparto_respeta_cambios', 'false') = 'true' then
    new.personas_manual := true;
  end if;
  return new;
end $f$;

-- Quitar la marca «a mano» de los pisos sin empezar desde pasado mañana (hoy y mañana siguen quietos).
-- No se toca un piso que alguien avisó de que estaba sucio y sigue sin limpiar.
update tareas_limpieza t set personas_manual = false
 where t.personas_manual and t.fecha >= current_date + coalesce((select (valor #>> '{}')::int from ajustes where clave = 'reparto_congelar_dias'), 2)
   and t.inicio is null and t.fin is null and t.activado is null and t.origen is distinct from 'prueba'
   and not exists (select 1 from privado.pisos_sucios s where s.tarea = t.id and s.limpio is null);

-- C) El reparto automático tiene que salir bien él solo (sin arreglos a mano), con las reglas de siempre:
--  1. los pisos de TimeTree (externos) y los que crea Claude también entran en el reparto (antes se quedaban «fijos»
--     y por eso salían personas en dos parejas el mismo día);
--  2. Suite Avalanch solo con un grupo que vale (Yudi o Julieta, nunca José Luis ni Seba);
--  3. al poner a José Luis con Seba o Grishell, nunca se junta a Grishell con Denzel.
do $d$
declare v text := pg_get_functiondef('privado.plan_reparto(date,date)'::regprocedure);
        a1 text := '            or t.origen is distinct from ''icnea'' or t.tipo not in (''activar'', ''salida'', ''salida-entrada'')),';
        a2 text := '    -- sumar al dinero lo repartido hoy';
begin
  if position(a1 in v) = 0 or position(a2 in v) = 0 then raise exception 'plan_reparto: no encuentro el ancla'; end if;
  v := replace(v, a1, '            or coalesce(t.origen, '''') not in (''icnea'', ''timetree'', ''claude'', ''interhome'') or t.tipo not in (''activar'', ''salida'', ''salida-entrada'')),  -- 184');
  v := replace(v, a2, '    -- 184: Suite Avalanch solo con un grupo que vale (Yudi o Julieta, nunca José Luis ni Seba)
    for x in select p.tarea_id from _plan p where p.fecha = d and p.tarea_id is not null and not p.fija and p.apartamento = ''Suite Avalanch''
             and p.personas_plan is not null and not privado.equipo_vale_piso(p.apartamento, p.personas_plan) loop
      v_pair := null;
      select array(select jsonb_array_elements_text(g)) into v_pair from jsonb_array_elements(v_pairs) g
       where privado.equipo_vale_piso(''Suite Avalanch'', array(select jsonb_array_elements_text(g))) limit 1;
      if cardinality(v_pair) > 0 then update _plan p set personas_plan = v_pair, nota = concat_ws('' · '', p.nota, ''Suite Avalanch: Yudi o Julieta'') where p.tarea_id = x.tarea_id; end if;
    end loop;
' || a2);
  execute v;
end $d$;

create or replace function privado._jl_con_quien(p jsonb, av text[])
 returns jsonb language plpgsql immutable
as $f$
declare gi int; i int; c text; m text; a text[]; b text[]; a2 text[]; b2 text[]; ok text[] := array['seba', 'grishell'];
begin
  for i in 0 .. jsonb_array_length(p) - 1 loop
    if (p -> i) ? 'jose_luis' then gi := i; end if;
  end loop;
  if gi is null then return p; end if;
  a := array(select jsonb_array_elements_text(p -> gi));
  if a && ok then return p; end if;
  select x into m from unnest(a) x where x <> 'jose_luis' limit 1;
  if m is null then return p; end if;
  for i in 0 .. jsonb_array_length(p) - 1 loop
    continue when i = gi;
    b := array(select jsonb_array_elements_text(p -> i));
    foreach c in array ok loop
      continue when not c = any(b);
      a2 := array_replace(a, m, c); b2 := array_replace(b, c, m);
      -- 184: nunca Grishell con Denzel
      continue when b2 @> array['grishell', 'denzel'] or a2 @> array['grishell', 'denzel'];
      return jsonb_set(jsonb_set(p, array[gi::text], to_jsonb(a2)), array[i::text], to_jsonb(b2));
    end loop;
  end loop;
  return p;
end $f$;
