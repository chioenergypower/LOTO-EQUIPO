-- 156 · Reparto sin solapes ni nadie solo (Chio 15/12). Aplicado 16/12/2026.
-- pareja_con_menos: 1) equipo del día que cumple reglas; 2) pareja libre por orden de llamada; 3) equipo con menos trabajo.
-- Vistas privado.solapes_personas / tareas_en_solitario; vigilante cada 10 min que avisa a Claude (nota «🚫 REPARTO MAL»).
-- Deshacer: select cron.unschedule('reparto-reglas-vigia'); y volver a la pareja_con_menos anterior (sql/128-134).
create or replace function privado.equipo_vale(p_fecha date, p_personas text[]) returns boolean language sql immutable as
$f$ select cardinality(p_personas) >= 2
      and (select count(*) from unnest(p_personas) u where u in ('seba','jose_luis','denzel','charlie')) < 3
      and not p_personas @> array['grishell','denzel']
      and not (p_fecha = date '2026-12-21' and 'charlie' = any(p_personas)) $f$;

create or replace function privado.pareja_con_menos(p_fecha date, p_apartamento text)
 returns text[] language sql stable security definer set search_path to 'public','privado' as $f$
  with n as (select edificio, portal from apartamentos where id = p_apartamento),
  dia as (
    select t.* from tareas_limpieza t
    where t.fecha = p_fecha and t.tipo in ('salida','salida-entrada','obra','limpieza')
      and t.origen is distinct from 'prueba' and t.apartamento <> p_apartamento and cardinality(t.personas) > 0
  ),
  g as (
    select (select array_agg(x order by x) from unnest(t.personas) x) as clave,
           (min(t.personas::text))::text[] as pareja,
           sum(coalesce(a.minutos, 60)) as minutos,
           coalesce(bool_or(a.edificio = (select edificio from n) and a.portal is not distinct from (select portal from n)), false) as mismo_portal,
           coalesce(bool_or(a.edificio = (select edificio from n)), false) as mismo_edificio
    from dia t left join apartamentos a on a.id = t.apartamento group by 1
  ),
  libres as (
    select array_agg(p order by o) as l from unnest(privado._reparto_orden()) with ordinality q(p, o)
    join equipo e on e.id = p and e.activo
    where p <> all(privado.ausentes_dia(p_fecha))
      and not (p = 'charlie' and p_fecha = date '2026-12-21')
      and not exists (select 1 from dia t where p = any(t.personas))
  )
  select coalesce(
    (select pareja from g where not pareja && privado.ausentes_dia(p_fecha) and privado.equipo_vale(p_fecha, pareja)
      order by minutos, mismo_portal desc, mismo_edificio desc, pareja::text limit 1),
    (select array[l[i], l[j]] from libres, generate_series(1, cardinality(l)) i, generate_series(1, cardinality(l)) j
      where i < j and privado.equipo_vale(p_fecha, array[l[i], l[j]]) order by j, i limit 1),
    (select pareja from g order by minutos, pareja::text limit 1),
    array['yudi','julieta'])
$f$;

create or replace view privado.solapes_personas as
  select distinct a.fecha, a.id as tarea_a, a.apartamento as piso_a, a.personas as equipo_a,
         b.id as tarea_b, b.apartamento as piso_b, b.personas as equipo_b
  from tareas_limpieza a join tareas_limpieza b on a.fecha = b.fecha and a.id < b.id and a.personas && b.personas
       and not (a.personas @> b.personas and a.personas <@ b.personas)
  where a.tipo in ('salida','salida-entrada','obra','limpieza') and b.tipo in ('salida','salida-entrada','obra','limpieza')
    and a.origen is distinct from 'prueba' and b.origen is distinct from 'prueba';

create or replace view privado.tareas_en_solitario as
  select fecha, id, apartamento, tipo, personas from tareas_limpieza
  where tipo in ('salida','salida-entrada','limpieza') and origen is distinct from 'prueba' and cardinality(personas) < 2;

create or replace function privado.reparto_reglas_fallos(p_desde date, p_hasta date) returns text language sql stable security definer set search_path to 'public','privado' as $f$
  select string_agg(x.t, ' · ' order by x.f, x.t) from (
    select fecha as f, to_char(fecha,'DD/MM') || ' SOLAPE: ' || piso_a || ' (' || array_to_string(equipo_a,'+') || ') y ' || piso_b || ' (' || array_to_string(equipo_b,'+') || ')' as t
      from privado.solapes_personas where fecha between p_desde and p_hasta
    union all
    select fecha, to_char(fecha,'DD/MM') || ' SIN PAREJA: ' || apartamento || ' (' || coalesce(nullif(array_to_string(personas,'+'),''),'nadie') || ')'
      from privado.tareas_en_solitario where fecha between p_desde and p_hasta
    union all
    select fecha, to_char(fecha,'DD/MM') || case when personas @> array['grishell','denzel'] then ' GRISHELL Y DENZEL JUNTOS: ' else ' 3 HOMBRES JUNTOS: ' end || apartamento || ' (' || array_to_string(personas,'+') || ')'
      from tareas_limpieza where fecha between p_desde and p_hasta and origen is distinct from 'prueba' and cardinality(personas) >= 2
       and ((select count(*) from unnest(personas) u where u in ('seba','jose_luis','denzel','charlie')) >= 3 or personas @> array['grishell','denzel'])
  ) x
$f$;

create or replace function privado.reparto_reglas_vigilar() returns boolean language plpgsql security definer set search_path to 'public','privado' as $f$
declare h date := (now() at time zone 'Europe/Madrid')::date; t text;
begin
  t := privado.reparto_reglas_fallos(h, h + 45);
  if t is null then return false; end if;
  if exists (select 1 from rec_notas where de = 'sistema' and para = 'Claude' and texto = '🚫 REPARTO MAL · ' || left(t, 900) and ts > now() - interval '12 hours') then return false; end if;
  insert into rec_notas(de, para, texto, importante, tipo) values ('sistema', 'Claude', '🚫 REPARTO MAL · ' || left(t, 900), true, 'aviso');
  return true;
end $f$;
revoke all on function privado.reparto_reglas_fallos(date,date), privado.reparto_reglas_vigilar(), privado.equipo_vale(date,text[]) from public;
select cron.schedule('reparto-reglas-vigia', '*/10 * * * *', 'select privado.reparto_reglas_vigilar()');
