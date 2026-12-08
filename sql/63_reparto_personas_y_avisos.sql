-- 63 · Reparto de fin de jornada: cambiar las personas de un piso, avisar a cada uno y vigilar (08/12/2026)
--
-- Pedido de Chio (08/12, reglas R-08.12-REPARTO-FIN-DE-JORNADA y R-08.12-TERCERA-PERSONA-CAMAS):
--   1) Recepción ve la carga por pareja (pisos pendientes y hora estimada de fin).
--   2) Desde Recepción se pueden añadir o quitar personas de un piso, también una tercera («se une a ayudar»);
--      si es uno de los chicos, su papel es MONTAR LAS CAMAS.
--   3) La app de Limpieza avisa a cada uno cuando se le cambia un piso.
--   4) Aviso a Claude cuando toca repartir y, a las 18:00, de los pisos sin empezar.
--
-- Qué añade (no borra ni cambia columnas):
--   · ajustes: `camas_tercera_persona` (quién hace camas como tercera persona) y `reparto_vigia_activo` (interruptor).
--   · privado.ausentes_hoy(fecha)            → quién ha cerrado ya su jornada ese día.
--   · privado.carga_parejas(fecha, ausentes) → igual que en sql/62, pero: sin `ausentes` los calcula sola, y solo
--                                              cuenta limpiezas (salida, salida-entrada, obra), no encendidos/apagados.
--   · privado.tarea_personas(id, personas, camas, por) → cambia las personas de un piso y AVISA a cada afectado
--                                              (mensaje urgente en su app, con el piso marcado). Para Claude y Recepción.
--   · public.rec_carga(p_k)                  → lo que pinta Recepción.
--   · public.rec_tarea_personas(p_k, ...)    → el botón «Guardar» de Recepción (solo usuarios de recepción).
--   · privado.reparto_vigilar() + reloj `reparto-vigia` cada 10 min → notas a Claude (rec_notas).
--
-- Reglas de seguridad de `tarea_personas`:
--   · solo pisos de hoy en adelante y sin terminar; al menos una persona; solo gente activa de limpieza;
--   · si el piso ya está EMPEZADO no se puede quitar a nadie (solo añadir);
--   · los mensajes solo salen si el piso es de HOY; a quien ya cerró su jornada no se le escribe.
--
-- Apagar los avisos automáticos a Claude: update ajustes set valor = 'false' where clave = 'reparto_vigia_activo';
-- Deshacer todo:
--   select cron.unschedule('reparto-vigia');
--   drop function public.rec_tarea_personas(text, bigint, text[], text[]); drop function public.rec_carga(text);
--   drop function privado.reparto_vigilar(); drop function privado.tarea_personas(bigint, text[], text[], text);
--   (carga_parejas vuelve a la de sql/62 ejecutando ese archivo; ausentes_hoy se puede dejar.)

insert into ajustes (clave, valor) values
  ('camas_tercera_persona', '["jose_luis","charlie","seba","denzel"]'::jsonb),
  ('reparto_vigia_activo', 'true'::jsonb)
on conflict (clave) do nothing;

create or replace function privado.ausentes_hoy(p_fecha date default (now() at time zone 'Europe/Madrid')::date)
returns text[] language sql stable set search_path = public, privado, pg_temp as $fn$
  select coalesce(array_agg(j.persona order by j.persona), '{}'::text[])
  from jornadas j where j.fecha = p_fecha and j.fin is not null
$fn$;

create or replace function privado.carga_parejas(
  p_fecha date default (now() at time zone 'Europe/Madrid')::date,
  p_ausentes text[] default null)
returns jsonb
language sql stable
set search_path = public, privado, pg_temp
as $fn$
with lim as (
  select ((p_fecha + time '17:00') at time zone 'Europe/Madrid') as l17,
         ((p_fecha + time '18:00') at time zone 'Europe/Madrid') as l18,
         coalesce(p_ausentes, privado.ausentes_hoy(p_fecha)) as aus
), base as (
  select tl.id, tl.apartamento, tl.inicio, tl.fin,
         (tl.tipo ilike '%entrada%' or tl.hora_entrada is not null) as entra_hoy,
         array(select x from unnest(tl.personas) x
               where x <> all(coalesce(p_ausentes, privado.ausentes_hoy(p_fecha))) order by x) as eq
  from tareas_limpieza tl
  where tl.fecha = p_fecha and coalesce(array_length(tl.personas, 1), 0) > 0
    and tl.tipo in ('salida', 'salida-entrada', 'obra') and tl.origen is distinct from 'prueba'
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
  'ausentes', to_jsonb((select aus from lim)),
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
revoke all on function privado.ausentes_hoy(date) from public, anon, authenticated;

-- «Julieta», «Julieta y Grishell», «Julieta, Grishell y Seba» (en el orden que se le da)
create or replace function privado._nombres(p_ids text[])
returns text language sql stable set search_path = public, privado, pg_temp as $fn$
  with n as (
    select e.nombre, row_number() over (order by array_position(p_ids, e.id)) as i, count(*) over () as c
    from equipo e where e.id = any(coalesce(p_ids, '{}'::text[]))
  )
  select string_agg(case when i = 1 then '' when i = c then ' y ' else ', ' end || nombre, '' order by i) from n
$fn$;
revoke all on function privado._nombres(text[]) from public, anon, authenticated;

create or replace function privado.tarea_personas(
  p_id bigint, p_personas text[], p_camas text[] default null, p_por text default 'Claude')
returns jsonb
language plpgsql security definer
set search_path = public, privado, pg_temp
as $fn$
declare
  t tareas_limpieza; h date := (now() at time zone 'Europe/Madrid')::date;
  v_in text[]; v_cin text[]; v_old text[]; v_oldc text[]; v_new text[]; v_cam text[];
  v_malos text[]; v_cerr text[]; v_todos text[]; v_avis text[] := '{}';
  v_apt text; v_entra boolean; d text; v_otros text; v_txt text; v_urg boolean; v_cambio text; v_por text := coalesce(nullif(trim(p_por), ''), 'Claude');
begin
  select * into t from tareas_limpieza where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  if t.fecha < h then return jsonb_build_object('ok', false, 'motivo', 'pasada'); end if;
  if t.fin is not null then return jsonb_build_object('ok', false, 'motivo', 'terminada'); end if;
  v_old := coalesce(t.personas, '{}'); v_oldc := coalesce(t.solo_camas, '{}');
  v_apt := upper(t.apartamento); v_entra := (t.tipo ilike '%entrada%' or t.hora_entrada is not null);

  select coalesce(array_agg(x order by o), '{}') into v_in from (
    select lower(trim(u)) as x, min(o) as o from unnest(coalesce(p_personas, '{}'::text[])) with ordinality as q(u, o)
    where trim(coalesce(u, '')) <> '' group by 1) s;
  -- los que ya estaban, en su orden; los nuevos, detrás
  v_new := array(select x from unnest(v_old) x where x = any(v_in))
        || array(select x from unnest(v_in) with ordinality as q(x, o) where x <> all(v_old) order by o);
  if p_camas is null then
    v_cam := array(select x from unnest(v_oldc) x where x <> all(v_new));
  else
    select coalesce(array_agg(x order by o), '{}') into v_cin from (
      select lower(trim(u)) as x, min(o) as o from unnest(p_camas) with ordinality as q(u, o)
      where trim(coalesce(u, '')) <> '' group by 1) s;
    v_cam := array(select x from unnest(v_oldc) x where x = any(v_cin) and x <> all(v_new))
          || array(select x from unnest(v_cin) with ordinality as q(x, o) where x <> all(v_oldc) and x <> all(v_new) order by o);
  end if;

  if cardinality(v_new) = 0 then return jsonb_build_object('ok', false, 'motivo', 'sin_personas'); end if;
  select array_agg(x) into v_malos from unnest(v_new || v_cam) x
  where x <> all(v_old || v_oldc) and not exists (select 1 from equipo e where e.id = x and e.activo and e.rol = 'limpieza');
  if v_malos is not null then return jsonb_build_object('ok', false, 'motivo', 'persona_no_valida', 'personas', to_jsonb(v_malos)); end if;
  if t.inicio is not null and exists (select 1 from unnest(v_old) x where x <> all(v_new)) then
    return jsonb_build_object('ok', false, 'motivo', 'empezada_no_quitar');
  end if;
  if v_new = v_old and v_cam = v_oldc then
    return jsonb_build_object('ok', true, 'cambios', false, 'apartamento', t.apartamento);
  end if;

  update tareas_limpieza set personas = v_new,
         solo_camas = case when cardinality(v_cam) = 0 and t.solo_camas is null then null else v_cam end
  where id = p_id;

  if t.fecha = h and t.origen is distinct from 'prueba' then
    v_cerr := privado.ausentes_hoy(h);
    v_cambio := concat_ws('; ',
      (select 'se une ' || privado._nombres(array_agg(x)) from unnest(v_new) x where x <> all(v_old)),
      (select 'se une ' || privado._nombres(array_agg(x)) || ' para montar las camas' from unnest(v_cam) x where x <> all(v_oldc)),
      (select 'ya no va ' || privado._nombres(array_agg(x)) from unnest(v_old || v_oldc) x where x <> all(v_new || v_cam)));
    select array_agg(distinct x) into v_todos from unnest(v_old || v_oldc || v_new || v_cam) x;
    foreach d in array v_todos loop
      continue when d = any(v_cerr);
      v_otros := privado._nombres(array(select x from unnest(v_new) x where x <> d));
      v_urg := true;
      if d = any(v_new) and d <> all(v_old) then
        v_txt := case when d = any(v_oldc)
          then '🧹 ' || v_apt || ': ahora lo limpias tú también, no solo las camas.'
          else '➕ Piso nuevo para ti hoy: ' || v_apt || coalesce('. Lo haces con ' || v_otros, '')
               || case when v_entra then '. Entra cliente hoy' else '' end || '. Ya lo tienes en tu lista.' end;
      elsif d = any(v_cam) and d <> all(v_oldc) then
        v_txt := '🛏️ Te unes a ayudar en ' || v_apt || coalesce(' con ' || v_otros, '')
                 || '. Tu papel: MONTAR LAS CAMAS. Ya lo tienes en tu lista.';
      elsif d <> all(v_new) and d <> all(v_cam) then
        v_txt := '👍 ' || v_apt || ' ya no lo tienes tú: se encarga' || case when cardinality(v_new) > 1 then 'n ' else ' ' end
                 || privado._nombres(v_new) || '. Así colaboramos todos y acabas antes.';
      else
        v_txt := '🤝 Cambio en ' || v_apt || ': ' || v_cambio || '.'; v_urg := false;
      end if;
      insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', d, t.apartamento, v_txt, v_urg);
      v_avis := v_avis || d;
    end loop;
    insert into mensajes(de, para, apartamento, texto) values ('sistema', 'recepcion', t.apartamento,
      '👥 ' || v_apt || ': ahora ' || privado._nombres(v_new)
      || coalesce(' + ' || privado._nombres(v_cam) || ' (camas)', '') || ' · lo cambia ' || v_por || '.');
    if v_por not ilike 'claude%' then
      insert into rec_notas(de, para, apartamento, texto, importante, tipo) values (v_por, 'Claude', t.apartamento,
        '👥 Cambio de personas en ' || v_apt || ': ' || v_cambio || '. Ahora: ' || privado._nombres(v_new)
        || coalesce(' + ' || privado._nombres(v_cam) || ' (camas)', '') || '. Cada uno tiene ya el aviso en su app.', false, 'cambio');
    end if;
  end if;

  return jsonb_build_object('ok', true, 'cambios', true, 'apartamento', t.apartamento,
    'personas', to_jsonb(v_new), 'camas', to_jsonb(v_cam), 'avisados', to_jsonb(v_avis));
end $fn$;
revoke all on function privado.tarea_personas(bigint, text[], text[], text) from public, anon, authenticated;

create or replace function public.rec_carga(p_k text)
returns jsonb language plpgsql security definer set search_path = public, privado as $fn$
declare yo equipo; h date := _hoy(); v_aus text[];
begin
  yo := _rec(p_k);
  v_aus := privado.ausentes_hoy(h);
  return privado.carga_parejas(h, v_aus) || jsonb_build_object(
    'gente', (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'nombre', e.nombre,
                'camas', coalesce((select a.valor ? e.id from ajustes a where a.clave = 'camas_tercera_persona'), false),
                'se_fue', e.id = any(v_aus)) order by e.nombre), '[]')
              from equipo e where e.activo and e.rol = 'limpieza'),
    'tareas', (select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'apartamento', t.apartamento, 'tipo', t.tipo,
                'empezada', t.inicio is not null, 'entra_hoy', (t.tipo ilike '%entrada%' or t.hora_entrada is not null),
                'personas', to_jsonb(coalesce(t.personas, '{}')), 'camas', to_jsonb(coalesce(t.solo_camas, '{}')))
                order by t.apartamento), '[]')
               from tareas_limpieza t
               where t.fecha = h and t.fin is null and t.tipo in ('salida', 'salida-entrada', 'obra')
                 and t.origen is distinct from 'prueba'));
end $fn$;

create or replace function public.rec_tarea_personas(p_k text, p_id bigint, p_personas text[], p_camas text[] default null)
returns jsonb language plpgsql security definer set search_path = public, privado as $fn$
declare yo equipo;
begin
  yo := _rec(p_k);
  return privado.tarea_personas(p_id, p_personas, coalesce(p_camas, '{}'::text[]), yo.nombre);
end $fn$;

create or replace function privado.reparto_vigilar()
returns jsonb language plpgsql security definer set search_path = public, privado, pg_temp as $fn$
declare
  h date := (now() at time zone 'Europe/Madrid')::date; hm time := (now() at time zone 'Europe/Madrid')::time;
  c jsonb; v_firma text; v_ult jsonb; v_pronto text; v_carg text; v_lista text; v_res jsonb := '{}'::jsonb;
begin
  if privado._aj('reparto_vigia_activo', 'true') <> 'true' then return jsonb_build_object('activo', false); end if;
  if hm < time '11:00' or hm > time '19:30' then return jsonb_build_object('fuera_de_hora', true); end if;
  c := privado.carga_parejas(h);

  -- a) Toca repartir: alguien acaba pronto y otro equipo va cargado y pasaría de las 17:00
  if (c->>'repartir')::boolean then
    select string_agg(privado._nombres(array(select jsonb_array_elements_text(e->'personas')))
             || ' (les queda ' || (e->>'pendientes') || ', fin ≈' || (e->>'fin_estimado') || ')', '; ')
      into v_pronto from jsonb_array_elements(c->'equipos') e where (e->>'acaba_pronto')::boolean;
    v_pronto := concat_ws('; ', v_pronto,
      (select privado._nombres(array(select jsonb_array_elements_text(c->'terminados'))) || ' (ya han terminado)'
       where jsonb_array_length(c->'terminados') > 0));
    select string_agg(privado._nombres(array(select jsonb_array_elements_text(e->'personas')))
             || ' (' || (e->>'pendientes') || ' pendientes, fin ≈' || (e->>'fin_estimado')
             || '; último piso: ' || upper(e->'pisos'->-1->>'apartamento') || ', tarea ' || (e->'pisos'->-1->>'id')
             || coalesce(', próx. entrada ' || to_char((e->'pisos'->-1->>'proxima_entrada')::date, 'DD/MM'), '') || ')', '; ')
      into v_carg from jsonb_array_elements(c->'equipos') e where (e->>'cargada')::boolean;
    v_firma := h::text || '|' || coalesce(v_pronto, '') || '|' || (select string_agg(e->>'personas', '+') from jsonb_array_elements(c->'equipos') e where (e->>'cargada')::boolean);
    v_firma := regexp_replace(v_firma, 'fin ≈[0-9:]+', '', 'g');
    select valor into v_ult from ajustes where clave = 'reparto_aviso';
    if v_ult is null or v_ult->>'firma' is distinct from v_firma or (v_ult->>'ts')::timestamptz < now() - interval '90 minutes' then
      insert into rec_notas(de, para, texto, importante, tipo) values ('sistema', 'Claude',
        '⚖️ REPARTO (regla 08/12) · Acaban pronto: ' || v_pronto || '. Va cargado: ' || v_carg
        || '. Pregunta SOLO a quien acaba si hace un piso más. Si dice que sí: select privado.tarea_personas(<tarea>, array[''id1'',''id2'']); (cambia el piso y avisa a cada uno en su app).', true, 'aviso');
      insert into ajustes(clave, valor) values ('reparto_aviso', jsonb_build_object('firma', v_firma, 'ts', now()))
      on conflict (clave) do update set valor = excluded.valor;
      v_res := v_res || jsonb_build_object('aviso_reparto', true);
    end if;
  end if;

  -- b) A las 18:00, una sola vez: pisos de limpieza sin empezar
  if hm >= time '18:00' and coalesce((select valor->>'fecha' from ajustes where clave = 'reparto_18'), '') <> h::text then
    select string_agg(upper(p->>'apartamento')
             || case when (p->>'entra_hoy')::boolean then ' (ENTRA HOY)'
                     else coalesce(' (próx. entrada ' || to_char((p->>'proxima_entrada')::date, 'DD/MM') || ')', ' (sin entrada a la vista)') end
             || ' · ' || privado._nombres(array(select jsonb_array_elements_text(e->'personas'))), '; '
             order by (p->>'entra_hoy')::boolean desc, p->>'proxima_entrada')
      into v_lista
    from jsonb_array_elements(c->'equipos') e cross join lateral jsonb_array_elements(e->'pisos') p
    where not (p->>'en_curso')::boolean;
    if v_lista is not null then
      insert into rec_notas(de, para, texto, importante, tipo) values ('sistema', 'Claude',
        '🌙 18:00 · Pisos de limpieza SIN EMPEZAR: ' || v_lista
        || '. Regla: desde las 19:00 no se limpia; los que no tienen entrada hoy pasan a otro día.', true, 'aviso');
    end if;
    insert into ajustes(clave, valor) values ('reparto_18', jsonb_build_object('fecha', h, 'pisos', v_lista))
    on conflict (clave) do update set valor = excluded.valor;
    v_res := v_res || jsonb_build_object('aviso_18', v_lista is not null);
  end if;
  return v_res || jsonb_build_object('repartir', c->'repartir');
end $fn$;
revoke all on function privado.reparto_vigilar() from public, anon, authenticated;

select cron.unschedule('reparto-vigia') where exists (select 1 from cron.job where jobname = 'reparto-vigia');
select cron.schedule('reparto-vigia', '*/10 * * * *', 'select privado.reparto_vigilar()');
