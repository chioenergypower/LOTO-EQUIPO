-- 62 · Carga de limpieza por pareja y hora estimada de fin (08/12/2026)
--
-- Regla de Chio R-08.12-REPARTO-FIN-DE-JORNADA (08/12 11:15): Claude vigila cuántos pisos le quedan a cada
-- pareja y a qué hora acabaría (~1 h por piso). Si una va a acabar pronto (1 o ninguno) y otra va cargada
-- (3 o más) y acabaría DESPUÉS DE LAS 17:00 → repartir. A partir de las 18:00 no queda bien; un piso sin
-- entrada hoy que no llegue antes de las 18:00 se pasa a otro día.
--
-- Qué hace: `privado.carga_parejas(fecha, ausentes)` SOLO LEE. Devuelve, por cada equipo (personas que tienen
-- los mismos pisos sin terminar): hechos, piso en curso, pendientes, hora estimada de fin, si «acaba pronto»,
-- si va «cargada», y cada piso con su hora estimada, si entra cliente hoy y su próxima entrada.
-- Además: `repartir` (sí/no según la regla) y `para_otro_dia` (pisos sin entrada hoy que pasarían de las 18:00).
--
-- `ausentes`: personas que ya no cuentan (p. ej. array['jose_luis'] cuando se va a las 13:00); no cambia nada
-- en las tareas, solo hace la cuenta sin ellas.
--
-- Supuestos (míos, para la cuenta): 60 min por piso, 80 si lo hace uno solo; orden: el que está en curso,
-- luego los que tienen entrada hoy, luego por próxima entrada más cercana (el último es el que menos prisa tiene).
-- No toca tablas, ni permisos de las apps, ni asignaciones. Solo para Claude (no la pueden llamar las apps).
--
-- Uso:  select privado.carga_parejas();                              -- hoy
--       select privado.carga_parejas(current_date, array['jose_luis']);
-- Deshacer: drop function privado.carga_parejas(date, text[]);

create or replace function privado.carga_parejas(
  p_fecha date default (now() at time zone 'Europe/Madrid')::date,
  p_ausentes text[] default '{}'::text[])
returns jsonb
language sql stable
set search_path = public, privado, pg_temp
as $fn$
with lim as (
  select ((p_fecha + time '17:00') at time zone 'Europe/Madrid') as l17,
         ((p_fecha + time '18:00') at time zone 'Europe/Madrid') as l18
), base as (
  select tl.id, tl.apartamento, tl.inicio, tl.fin,
         (tl.tipo ilike '%entrada%' or tl.hora_entrada is not null) as entra_hoy,
         array(select x from unnest(tl.personas) x
               where x <> all(coalesce(p_ausentes, '{}'::text[])) order by x) as eq
  from tareas_limpieza tl
  where tl.fecha = p_fecha and coalesce(array_length(tl.personas, 1), 0) > 0
), prox as (
  select apartamento, min(d) as d from (
    select apartamento, entrada::date as d from privado.icnea_reservas
     where entrada::date > p_fecha and desaparecida is null
    union all
    select apartamento, llegada::date from estancias where llegada::date > p_fecha
  ) s group by apartamento
), b2 as (
  select b.*, p.d as prox,
         case when coalesce(array_length(b.eq, 1), 0) <= 1 then 80 else 60 end as dur
  from base b left join prox p on p.apartamento = b.apartamento
), pp as (
  select x as persona, b2.id, b2.fin from b2 cross join lateral unnest(b2.eq) x
), cola as (
  select persona,
         coalesce(array_agg(id order by id) filter (where fin is null), '{}') as ids,
         count(*) filter (where fin is not null) as hechos
  from pp group by persona
), eqs as (
  select ids, array_agg(persona order by persona) as personas, max(hechos) as hechos
  from cola group by ids
), fila as (
  select e.personas, e.hechos, t.id, t.apartamento, t.inicio, t.entra_hoy, t.prox, t.dur,
         row_number() over (partition by e.personas
                            order by (t.inicio is null), (not t.entra_hoy), t.prox nulls last, t.id) as ord
  from eqs e join b2 t on t.id = any(e.ids)
), acum as (
  select f.*,
         coalesce(max(case when f.inicio is not null
                           then greatest(now() + interval '10 minutes', f.inicio + f.dur * interval '1 minute') end)
                    over (partition by f.personas), now())
         + (sum(case when f.inicio is null then f.dur else 0 end)
              over (partition by f.personas order by f.ord)) * interval '1 minute' as fin_est
  from fila f
), eqj as (
  select a.personas,
         max(a.hechos) as hechos,
         max(a.apartamento) filter (where a.inicio is not null) as en_curso,
         count(*) filter (where a.inicio is null) as pendientes,
         max(a.fin_est) as fin_est,
         jsonb_agg(jsonb_build_object(
           'id', a.id, 'apartamento', a.apartamento, 'en_curso', a.inicio is not null,
           'entra_hoy', a.entra_hoy, 'proxima_entrada', a.prox,
           'fin_estimado', to_char(a.fin_est at time zone 'Europe/Madrid', 'HH24:MI'),
           'pasa_de_18', a.fin_est > (select l18 from lim)) order by a.ord) as pisos
  from acum a group by a.personas
)
select jsonb_build_object(
  'fecha', p_fecha,
  'ahora', to_char(now() at time zone 'Europe/Madrid', 'HH24:MI'),
  'equipos', coalesce((select jsonb_agg(jsonb_build_object(
      'personas', e.personas, 'hechos', e.hechos, 'en_curso', e.en_curso, 'pendientes', e.pendientes,
      'fin_estimado', to_char(e.fin_est at time zone 'Europe/Madrid', 'HH24:MI'),
      'acaba_pronto', e.pendientes <= 1,
      'cargada', e.pendientes >= 3 and e.fin_est > (select l17 from lim),
      'pisos', e.pisos) order by e.fin_est) from eqj e), '[]'::jsonb),
  'terminados', coalesce((select jsonb_agg(p order by p) from eqs q cross join lateral unnest(q.personas) p
                          where coalesce(array_length(q.ids, 1), 0) = 0), '[]'::jsonb),
  'repartir', (exists (select 1 from eqj e where e.pendientes <= 1)
               or exists (select 1 from eqs q where coalesce(array_length(q.ids, 1), 0) = 0))
              and exists (select 1 from eqj e where e.pendientes >= 3 and e.fin_est > (select l17 from lim)),
  'para_otro_dia', coalesce((select jsonb_agg(jsonb_build_object(
      'apartamento', a.apartamento, 'personas', a.personas, 'proxima_entrada', a.prox,
      'fin_estimado', to_char(a.fin_est at time zone 'Europe/Madrid', 'HH24:MI')) order by a.fin_est)
     from acum a where a.inicio is null and not a.entra_hoy and a.fin_est > (select l18 from lim)), '[]'::jsonb),
  'nota', '≈60 min por piso (80 si lo hace uno solo). Orden supuesto: en curso, con entrada hoy, próxima entrada más cercana.'
);
$fn$;

revoke all on function privado.carga_parejas(date, text[]) from public, anon, authenticated;
