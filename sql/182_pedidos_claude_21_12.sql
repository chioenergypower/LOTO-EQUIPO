-- 182 · Pedidos de Claude recepción (19–21/12/2026), pedidos por Chio el 21/12: «haz los 12 puntos».
-- 1) Salida-entrada: al pulsar «Terminado» queda ACTIVADA sola (R-19.12-SALIDA-ENTRADA-ACTIVADO-AL-TERMINAR, notas 1387/1256).
--    Y deja de salir en la lista de activar de Recepción (salvo si alguien avisó de que estaba sucia).
-- 2) icnea-sync: nueva lectura icnea_sync_estado2 (con el piso) para releer AL MOMENTO una reserva que sale en otro piso (nota 1355).
-- 3) Hora de inicio según pisos LIBRES del equipo (R-20.12-PISOS-LIBRES-HORA-DE-INICIO, notas 1238/1153):
--    3 libres 8:00 · 2 libres 8:30 · 1 libre 9:30 · ninguno 10:30. Un piso es libre si nadie durmió en él la noche anterior.
--    Además se marca solo «🟢 LIBRE» en la nota de esas tareas (la app ya las pone primero).
-- 8) Reparto: José Luis siempre con Seba o Grishell (R-19.12-JOSE-LUIS-LLEGA-TARDE-COMPANERO-INICIA, nota 1125).
-- Deshacer: volver a crear las funciones de sql/127 (trg_activar_fin), sql/134 (rec_activar_lista), la hora de inicio y
-- plan_reparto anteriores (historial del repo), y  select cron.unschedule('marcar-libres');

-- 1) -----------------------------------------------------------------------------------------------
create or replace function privado.trg_activar_fin()
 returns trigger language plpgsql security definer set search_path to 'public', 'privado'
as $f$
declare v_s privado.pisos_sucios; v_nom text; v_hm text; v_sucio boolean;
begin
  if new.fin is not null and old.fin is null and new.tipo = 'activar' and new.origen is distinct from 'prueba' then
    v_nom := coalesce(nullif(privado._nombres(new.personas), ''), 'Limpieza');
    v_hm := to_char(new.fin at time zone 'Europe/Madrid', 'HH24:MI');
    select * into v_s from privado.pisos_sucios where tarea = new.id and limpio is null order by id desc limit 1;
    v_sucio := found;
    if v_sucio then update privado.pisos_sucios set limpio = new.fin where id = v_s.id; end if;
    if new.activado is null then new.activado := new.fin; new.activado_por := v_nom; end if;
    insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'claude', new.apartamento,
      '✅ ' || upper(new.apartamento) || ' ACTIVADO a las ' || v_hm || ' (' || v_nom || case when v_sucio then ', después de limpiarlo porque estaba sucio' else '' end ||
      '): ya puede entrar el cliente' || coalesce(' (llega a las ' || new.hora_entrada || ')', '') || '. Si está esperando o ha preguntado, díselo.', true, 'activado');
    if v_sucio then
      insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', new.apartamento,
        '✅ ' || upper(new.apartamento) || ' ya está limpio y activado (' || v_nom || ', ' || v_hm || '). Puede entrar el cliente.', false);
    end if;
  end if;
  -- 182: salida-entrada → activada sola al terminar (la deja lista el equipo de limpieza)
  if new.fin is not null and old.fin is null and new.tipo = 'salida-entrada' and new.origen is distinct from 'prueba' then
    if new.activado is null then new.activado := new.fin; new.activado_por := 'limpieza (al terminar)'; end if;
    update privado.pisos_sucios set limpio = new.fin where tarea = new.id and limpio is null;
  end if;
  return new;
end $f$;

update tareas_limpieza set activado = fin, activado_por = 'limpieza (al terminar)'
 where tipo = 'salida-entrada' and fin is not null and activado is null and fecha >= current_date - 3;

do $d$
declare v text := pg_get_functiondef('public.rec_activar_lista(text,date)'::regprocedure);
        a text := 'from tareas_limpieza t where t.fecha = f and t.tipo in (''activar'',''entrada'',''salida-entrada'')';
        b text := 'from tareas_limpieza t where t.fecha = f and (t.tipo in (''activar'',''entrada'') or (t.tipo = ''salida-entrada'' and exists (select 1 from privado.pisos_sucios s where s.tarea = t.id and s.limpio is null)))';
begin
  if position(a in v) = 0 then raise exception 'rec_activar_lista: no encuentro el filtro'; end if;
  execute replace(v, a, b);
end $d$;

-- 2) -----------------------------------------------------------------------------------------------
create or replace function public.icnea_sync_estado2()
 returns table(clave text, entrada date, salida date, detalle_leido timestamptz, icnea_alojamiento bigint)
 language sql stable security definer set search_path to ''
as $f$
  select r.clave, r.entrada, r.salida, r.detalle_leido, r.icnea_alojamiento::bigint
  from privado.icnea_reservas r
  where (r.entrada >= current_date - 46 or r.salida >= current_date - 2) and r.desaparecida is null;
$f$;
revoke all on function public.icnea_sync_estado2() from public, anon, authenticated;
do $g$ begin
  -- mismos permisos que la lectura de antes (la llama la función icnea-sync con su llave de servicio)
  execute 'grant execute on function public.icnea_sync_estado2() to service_role';
end $g$;

-- 3) -----------------------------------------------------------------------------------------------
create or replace function privado._piso_libre(p_apto text, p_f date)
 returns boolean language sql stable security definer set search_path to 'public', 'privado'
as $f$
  -- libre = nadie durmió en el piso la noche anterior (el cliente se fue antes o la noche estaba cerrada)
  select not exists (select 1 from estancias e where e.apartamento = p_apto and e.llegada <= p_f - 1 and e.salida >= p_f)
     and exists (select 1 from estancias e where e.apartamento = p_apto and e.salida between p_f - 7 and p_f - 1);
$f$;

create or replace function privado.marcar_libres(p_f date default public._hoy() + 1)
 returns int language plpgsql security definer set search_path to 'public', 'privado'
as $f$
declare n int := 0; x record;
begin
  for x in select t.id from tareas_limpieza t
            where t.fecha = p_f and t.tipo in ('salida', 'salida-entrada') and t.inicio is null and t.fin is null
              and t.origen is distinct from 'prueba' and coalesce(t.nota, '') !~* 'LIBRE'
              and privado._piso_libre(t.apartamento, p_f) loop
    update tareas_limpieza set nota = '🟢 LIBRE — vacío desde la noche anterior: se puede limpiar a primera hora.' || coalesce(' · ' || nota, '')
     where id = x.id;
    n := n + 1;
  end loop;
  -- si entra una reserva para la noche anterior, se quita la marca puesta sola
  update tareas_limpieza t set nota = nullif(regexp_replace(t.nota, '^🟢 LIBRE — vacío desde la noche anterior: se puede limpiar a primera hora\.( · )?', ''), '')
   where t.fecha = p_f and t.inicio is null and t.nota like '🟢 LIBRE — vacío desde la noche anterior%'
     and not privado._piso_libre(t.apartamento, p_f);
  return n;
end $f$;

create or replace function privado.hora_inicio_persona(p_persona text, p_fecha date)
 returns jsonb language sql stable security definer set search_path to 'public', 'privado'
as $f$
  with t as (
    select x.apartamento, a.edificio, coalesce(x.hora_entrada, '17:00') as entra,
           case x.tipo when 'salida-entrada' then 0 when 'salida' then 1 else 2 end as rango,
           (x.tipo = 'obra' or coalesce(x.nota, '') ~* 'LIBRE' or privado._piso_libre(x.apartamento, p_fecha)) as es_libre,
           coalesce(privado._hhmm(x.hora_salida), time '11:00') as sale
    from tareas_limpieza x left join apartamentos a on a.id = x.apartamento
    where x.fecha = p_fecha and p_persona = any(x.personas) and x.tipo in ('salida', 'salida-entrada', 'obra')
      and x.origen is distinct from 'prueba'
  ), c as (
    select count(*) n, count(*) filter (where es_libre) nl,
           min(sale) filter (where not es_libre) primero,
           (array_agg(apartamento order by es_libre desc, rango, entra, sale, edificio, apartamento))[1] piso,
           privado._aj('limpieza_hora_normal', '10:00')::time normal,
           make_interval(mins => privado._aj('limpieza_antes_min', '30')::int) antes
    from t
  )
  -- R-20.12-PISOS-LIBRES-HORA-DE-INICIO: 3 libres 8:00, 2 libres 8:30, 1 libre 9:30, ninguno 10:30 (media hora antes de la salida)
  select case when n = 0 or p_persona = any(privado.ausentes_dia(p_fecha)) or privado._aj('hora_inicio_activo', 'true') <> 'true' then null else jsonb_build_object(
    'fecha', p_fecha,
    'hora', to_char(case when nl >= 3 then privado._aj('inicio_3_libres', '08:00')::time
                         when nl = 2 then privado._aj('inicio_2_libres', '08:30')::time
                         when nl = 1 then privado._aj('inicio_1_libre', '09:30')::time
                         else coalesce(primero - antes, normal) end, 'HH24:MI'),
    'piso', piso, 'ya_libre', nl > 0, 'libres', nl,
    'libre', case when nl > 0 then null else to_char(primero, 'HH24:MI') end) end
  from c
$f$;

select cron.schedule('marcar-libres', '7 * * * *',
  $c$select privado.marcar_libres(public._hoy()); select privado.marcar_libres(public._hoy() + 1);$c$);

-- 8) -----------------------------------------------------------------------------------------------
create or replace function privado._jl_con_quien(p jsonb, av text[])
 returns jsonb language plpgsql immutable
as $f$
declare gi int; gj int; i int; c text; m text; a text[]; b text[]; ok text[] := array['seba', 'grishell'];
begin
  for i in 0 .. jsonb_array_length(p) - 1 loop
    if (p -> i) ? 'jose_luis' then gi := i; end if;
  end loop;
  if gi is null then return p; end if;
  a := array(select jsonb_array_elements_text(p -> gi));
  if a && ok then return p; end if;
  -- buscar Seba o Grishell en otro grupo y cambiarlo por el compañero de José Luis
  for i in 0 .. jsonb_array_length(p) - 1 loop
    if i <> gi then
      b := array(select jsonb_array_elements_text(p -> i));
      select x into c from unnest(b) x where x = any(ok) limit 1;
      if c is not null then gj := i; exit; end if;
    end if;
  end loop;
  if gj is null then return p; end if;
  select x into m from unnest(a) x where x <> 'jose_luis' limit 1;
  if m is null then return p; end if;
  a := array_replace(a, m, c); b := array_replace(b, c, m);
  return jsonb_set(jsonb_set(p, array[gi::text], to_jsonb(a)), array[gj::text], to_jsonb(b));
end $f$;

do $d$
declare v text := pg_get_functiondef('privado.plan_reparto(date,date)'::regprocedure);
        a text := '    v_np := jsonb_array_length(v_pairs);';
begin
  if position(a in v) = 0 then raise exception 'plan_reparto: no encuentro el ancla'; end if;
  execute replace(v, a, '    v_pairs := privado._jl_con_quien(v_pairs, v_av);  -- 182: José Luis siempre con Seba o Grishell' || chr(10) || a);
end $d$;
