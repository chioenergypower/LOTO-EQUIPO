-- 89 · Las ausencias apuntadas también cuentan en la carga de las parejas y en la hora de empezar
-- Aplicado en real el 09/12/2026 ~22:25 (revisión automática de Code).
--
-- Qué faltaba (pendiente menor de sql/76): privado.ausencias ya impedía asignar pisos a quien no
-- trabaja, pero dos cuentas no la miraban:
--   · privado.carga_parejas  → seguía contando a la persona ausente dentro de su pareja
--     (60 min por piso en vez de 80 si el otro se queda solo).
--   · privado.hora_inicio_persona → podía decirle «empiezas a las …» a quien ese día no trabaja.
--
-- Qué cambia:
--   · carga_parejas: a los ausentes que ya usaba (jornada terminada o los que le pasan) les suma
--     privado.ausentes_dia(fecha). Salen también en 'ausentes'.
--   · hora_inicio_persona: devuelve null si la persona está en privado.ausentes_dia(fecha).
-- Sin ausencias apuntadas el resultado es idéntico (comprobado: hoy, ayer, mañana y +3 días).
-- Probado con una ausencia de prueba dentro de una transacción deshecha (no quedó ningún dato):
--   11/12, pareja de 2 con 5 pisos → con uno ausente queda el otro solo, 80 min por piso.
-- No toca tablas ni datos. No toca ICNEA ni las apps.

do $$
declare d text;
begin
  d := pg_get_functiondef('privado.carga_parejas(date,text[])'::regprocedure);
  if position('privado.ausentes_dia(p_fecha)' in d) = 0 then
    d := replace(d, 'coalesce(p_ausentes, privado.ausentes_hoy(p_fecha))',
      'array(select distinct u from unnest(coalesce(p_ausentes, privado.ausentes_hoy(p_fecha)) || privado.ausentes_dia(p_fecha)) u order by 1)');
    execute d;
  end if;
  d := pg_get_functiondef('privado.hora_inicio_persona(text,date)'::regprocedure);
  if position('privado.ausentes_dia(p_fecha)' in d) = 0 then
    d := replace(d, 'select case when n = 0 or privado._aj',
      'select case when n = 0 or p_persona = any(privado.ausentes_dia(p_fecha)) or privado._aj');
    execute d;
  end if;
end $$;

-- CÓMO DESHACERLO (vuelve a lo de antes, sin perder nada):
-- do $$
-- declare d text;
-- begin
--   d := pg_get_functiondef('privado.carga_parejas(date,text[])'::regprocedure);
--   d := replace(d, 'array(select distinct u from unnest(coalesce(p_ausentes, privado.ausentes_hoy(p_fecha)) || privado.ausentes_dia(p_fecha)) u order by 1)',
--     'coalesce(p_ausentes, privado.ausentes_hoy(p_fecha))');
--   execute d;
--   d := pg_get_functiondef('privado.hora_inicio_persona(text,date)'::regprocedure);
--   d := replace(d, 'select case when n = 0 or p_persona = any(privado.ausentes_dia(p_fecha)) or privado._aj',
--     'select case when n = 0 or privado._aj');
--   execute d;
-- end $$;
