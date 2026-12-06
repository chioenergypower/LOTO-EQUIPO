-- 35 · Previsión de personal de limpieza y camas por piso · 06/12/2026 (pedido de Chio)
-- Aplicada: prevision_personal_20261206 y camas_por_piso_vista_y_numeros_20261206.
-- Solo funciones, una vista, dos filas de ajustes, un reloj diario y números corregidos en apartamentos_ficha. No se añaden columnas.

-- ─────────── 1. Previsión de personal ───────────
-- Usa el mismo reparto automático (privado.plan_reparto) y mira, día a día, si se llega.
create or replace function privado.prevision_personal(p_dias int default 35)
returns table(fecha date, limpiezas int, sale_entra int, minutos int, personas int, grupos int, acaba text, no_llegan int, sin_asignar int, estado text, reparto text)
language sql stable security definer set search_path to 'public', 'privado' as $f$
  with hoy as (select (now() at time zone 'Europe/Madrid')::date d),
  p as (select x.* from hoy, privado.plan_reparto(hoy.d + 1, hoy.d + greatest(least(p_dias, 60), 1)) x),
  t as (select p.fecha, p.apartamento, p.minutos,
               array(select u from unnest(coalesce(p.personas_plan, p.personas_antes, '{}')) u order by 1) pers,
               case when p.tipo = 'salida-entrada' then (case when tl.hora_entrada ~ '^\d{2}:\d{2}$' then tl.hora_entrada else '17:00' end)::time end lim
        from p join tareas_limpieza tl on tl.id = p.tarea_id where p.tipo in ('salida', 'salida-entrada')),
  o as (select t.*, sum(t.minutos) over (partition by t.fecha, t.pers order by t.lim nulls last, t.apartamento) acum from t),
  g as (select o.fecha, o.pers, count(*) n, sum(o.minutos) m, max(o.acum) fin, count(*) filter (where o.lim is not null) se,
               count(*) filter (where o.lim is not null and o.acum > extract(epoch from o.lim - time '11:00') / 60) tarde
        from o group by 1, 2),
  d as (select g.fecha, sum(g.n)::int limpiezas, sum(g.se)::int sale_entra, sum(g.m)::int minutos,
               (select count(distinct x)::int from g g2, unnest(g2.pers) x where g2.fecha = g.fecha) personas,
               (count(*) filter (where cardinality(g.pers) > 0))::int grupos,
               coalesce(max(g.fin) filter (where cardinality(g.pers) > 0), 0) fin,
               coalesce(min(g.m) filter (where cardinality(g.pers) > 0), 0) m_min,
               sum(g.tarde)::int no_llegan, coalesce(sum(g.n) filter (where cardinality(g.pers) = 0), 0)::int sin_asignar,
               string_agg(array_to_string(g.pers, ' + ') || ': ' || g.n || ' pisos, acaba '
                          || to_char(time '11:00' + least(g.fin, 720) * interval '1 minute', 'HH24:MI'), ' · ' order by g.m desc) reparto
        from g group by g.fecha)
  -- Se empieza a las 11:00. «no se llega»: un piso con entrada no estaría a su hora, queda algo sin persona o se acabaría después de las 19:30.
  -- «sin margen»: trabaja casi todo el equipo (6 o más) y el último grupo acaba a las 17:30 o más tarde, o todos van a 5 horas y media o más.
  select d.fecha, d.limpiezas, d.sale_entra, d.minutos, d.personas, d.grupos,
         to_char(time '11:00' + least(d.fin, 720) * interval '1 minute', 'HH24:MI'), d.no_llegan, d.sin_asignar,
         case when d.no_llegan > 0 or d.sin_asignar > 0 or d.fin > 510 then 'no se llega'
              when d.personas >= 6 and (d.fin >= 390 or d.m_min >= 330) then 'sin margen'
              else 'bien' end,
         d.reparto
  from d order by d.fecha
$f$;
revoke all on function privado.prevision_personal(int) from public, anon, authenticated;

-- Una vez al día: si cambia la lista de días para vigilar, se lo escribe a Claude recepción para que avise a Chio.
create or replace function privado.prevision_personal_avisar()
returns text language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_txt text; v_ant text;
begin
  select string_agg((array['domingo', 'lunes', 'martes', 'miércoles', 'jueves', 'viernes', 'sábado'])[extract(dow from p.fecha)::int + 1] || ' ' || to_char(p.fecha, 'DD/MM')
                    || ': ' || p.limpiezas || ' limpiezas, ' || p.personas || ' personas, acaban ' || p.acaba || ' → ' || upper(p.estado), ' · ' order by p.fecha)
    into v_txt from privado.prevision_personal(35) p where p.estado <> 'bien';
  select valor #>> '{}' into v_ant from ajustes where clave = 'prevision_personal_ultimo';
  if coalesce(v_txt, '') is distinct from coalesce(v_ant, '') then
    insert into ajustes(clave, valor) values ('prevision_personal_ultimo', to_jsonb(coalesce(v_txt, '')))
    on conflict (clave) do update set valor = excluded.valor;
    insert into mensajes(de, para, texto, urgente)
    values ('sistema', 'claude', left('👥 PERSONAL DE LIMPIEZA · ' || case when v_txt is null then 'Ya no hay ningún día justo en los próximos 35 días.'
            else 'Días para vigilar: ' || v_txt || '. AVISAR A CHIO: en esos días, si falta alguien o entran más reservas, hace falta más gente. Detalle: select * from privado.prevision_personal(35);' end, 1500),
            v_txt like '%NO SE LLEGA%');
  end if;
  return coalesce(v_txt, 'todo bien');
end $f$;
revoke all on function privado.prevision_personal_avisar() from public, anon, authenticated;

select cron.schedule('prevision-personal-diaria', '30 7 * * *', $c$select privado.prevision_personal_avisar()$c$);

-- ─────────── 2. Camas por piso ───────────
-- Números corregidos donde no cuadraban con el texto de la ficha (tabla pegada por Chio el 06/12/2026).
-- Antes: Atlas ind 1 · Bellevue ind 2 · Blessed mat 0, ind 4 · Copo ind 2 · Dúplex de Valsaín ind 3 · Iris ind 3 · Sunny ind 3 · Queen ind 2.
-- Criterio: las dos camas de cada litera van contadas en «camas_individuales».
update apartamentos_ficha f set camas_matrimonio = v.m, camas_individuales = v.i, actualizado = now()
from (values ('Atlas', 1, 0), ('Bellevue', 0, 4), ('Blessed', 1, 2), ('Copo', 1, 4), ('Dúplex de Valsaín', 2, 5), ('Iris', 2, 5), ('Sunny', 1, 5), ('Queen', 0, 0)) v(id, m, i)
where f.id = v.id;

-- Excepciones a la regla de dificultad, para que coincida con la tabla de Chio
insert into ajustes(clave, valor) values ('camas_dificultad', '{"Mulhacén": "alta", "Santa Fe": "media", "Suite Avalanch": "baja"}'::jsonb)
on conflict (clave) do nothing;

-- alta: litera o 5 camas o más · media: altillo (Alpes, planta 2), sofá cama o 4 camas · baja: el resto
create or replace view privado.apartamentos_camas as
select a.id as apartamento, a.edificio, f.camas,
       coalesce(f.camas_matrimonio, 0) + coalesce(f.camas_individuales, 0) as n_camas,
       coalesce(f.literas, 0) as n_literas,
       coalesce(f.sofas_cama, 0) as n_sofa_cama,
       (a.edificio ~ '^Alpes' and a.planta = '2ª') as tiene_altillo,
       coalesce((select valor ->> a.id from ajustes where clave = 'camas_dificultad'),
         case when f.camas_matrimonio is null and f.camas_individuales is null then null
              when coalesce(f.literas, 0) >= 1 or coalesce(f.camas_matrimonio, 0) + coalesce(f.camas_individuales, 0) >= 5 then 'alta'
              when (a.edificio ~ '^Alpes' and a.planta = '2ª') or coalesce(f.sofas_cama, 0) >= 1
                   or coalesce(f.camas_matrimonio, 0) + coalesce(f.camas_individuales, 0) >= 4 then 'media'
              else 'baja' end) as dificultad_camas,
       coalesce(f.sofas_cama, 0) >= 1 as ropa_sofa_cama,
       privado.camas_pts(a.id) as puntos
from apartamentos a left join apartamentos_ficha f on f.id = a.id
where a.id <> 'KOMODIN';
revoke all on privado.apartamentos_camas from public, anon, authenticated;
