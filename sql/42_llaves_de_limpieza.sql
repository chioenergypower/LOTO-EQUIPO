-- 42 · Llaves de limpieza: al acabar el día se marcan una a una al dejarlas en el cuarto de limpieza · 07/12/2026 (pedido de Chio, por voz)
-- ESTRUCTURA: una tabla nueva, public.llaves_limpieza (una fila por día y piso; vacía hasta que alguien marca).
-- No toca tareas_limpieza ni nada de lo que había.
--   dejada / dejada_por = cuándo y quién la deja en su sitio
--   la_tiene / dicho_por / dicho = «la tiene mi compañero» (id de la persona) o «no_se»; quién lo dijo y cuándo

create table if not exists public.llaves_limpieza (
  fecha date not null,
  apartamento text not null references public.apartamentos(id),
  dejada timestamptz,
  dejada_por text,
  la_tiene text,
  dicho_por text,
  dicho timestamptz,
  primary key (fecha, apartamento)
);
comment on table public.llaves_limpieza is 'Llaves de limpieza de cada día: quién la deja en el cuarto de limpieza y cuándo; o quién dicen que la tiene';
alter table public.llaves_limpieza enable row level security;
revoke all on public.llaves_limpieza from anon, authenticated;

-- mi_dia: «llaves» = las llaves de los pisos que he tenido hoy, más las que un compañero dice que tengo yo.
do $t$
declare d text; v1 text;
begin
  select pg_get_functiondef('public.mi_dia(text)'::regprocedure) into d;
  v1 := $a$    'camas_ahora', coalesce($a$;
  assert position(v1 in d) > 0, 'v1'; assert position($a$'llaves', coalesce($a$ in d) = 0, 'ya estaba';
  d := replace(d, v1, $a$    'llaves', coalesce((select jsonb_agg(jsonb_build_object('apartamento', k.apartamento, 'mia', k.mia, 'dejada', l.dejada,
          'por', (select e.nombre from equipo e where e.id = l.dejada_por), 'la_tiene', l.la_tiene,
          'la_tiene_nombre', (select e.nombre from equipo e where e.id = l.la_tiene),
          'dicho_por', (select e.nombre from equipo e where e.id = l.dicho_por)) order by k.apartamento)
        from (select u.apartamento, bool_or(u.mia) mia from (
                select t.apartamento, true mia from tareas_limpieza t where t.fecha = h and (yo.id = any(t.personas) or yo.id = any(t.solo_camas))
                union all
                select l2.apartamento, false from llaves_limpieza l2 where l2.fecha = h and l2.la_tiene = yo.id and l2.dejada is null) u group by u.apartamento) k
        left join llaves_limpieza l on l.fecha = h and l.apartamento = k.apartamento), '[]'),
    'camas_ahora', coalesce($a$);
  execute d;
end $t$;

-- Marcar llaves como dejadas en su sitio. Solo las de mis pisos de hoy o las que dicen que tengo yo.
create or replace function public.llaves_dejar(p_k text, p_apts text[]) returns int
language plpgsql security definer set search_path to 'public' as $f$
declare yo equipo; h date := _hoy(); a text; n int := 0; v_perdida boolean;
begin
  yo := _quien(p_k);
  foreach a in array coalesce(p_apts, '{}') loop
    continue when not (exists (select 1 from tareas_limpieza t where t.fecha = h and t.apartamento = a and (yo.id = any(t.personas) or yo.id = any(t.solo_camas)))
                    or exists (select 1 from llaves_limpieza l where l.fecha = h and l.apartamento = a and l.la_tiene = yo.id));
    v_perdida := exists (select 1 from llaves_limpieza l where l.fecha = h and l.apartamento = a and l.dejada is null and l.la_tiene = 'no_se');
    insert into llaves_limpieza(fecha, apartamento, dejada, dejada_por) values (h, a, now(), yo.id)
      on conflict (fecha, apartamento) do update set dejada = now(), dejada_por = yo.id where llaves_limpieza.dejada is null;
    if found then n := n + 1;
      if v_perdida then insert into mensajes(de, para, texto) values ('sistema', 'claude', '🔑 YA APARECIÓ la llave de limpieza de ' || a || ': la ha dejado ' || yo.nombre || ' en el cuarto de limpieza. Ya no hace falta preguntar.'); end if;
    end if;
  end loop;
  return n;
end $f$;

-- «No la tengo yo»: decir quién la tiene (un compañero) o «no_se». Al compañero le sale en su app; si nadie lo sabe, Claude pregunta a todo el equipo.
create or replace function public.llaves_la_tiene(p_k text, p_apts text[], p_quien text) returns int
language plpgsql security definer set search_path to 'public' as $f$
declare yo equipo; h date := _hoy(); a text; v_q text := lower(trim(coalesce(p_quien, ''))); hechas text[] := '{}'; v_nom text;
begin
  yo := _quien(p_k);
  if v_q <> 'no_se' then
    select nombre into v_nom from equipo where id = v_q and activo and rol not ilike 'recep%' and id <> yo.id;
    if not found then raise exception 'persona_no_valida'; end if;
  end if;
  foreach a in array coalesce(p_apts, '{}') loop
    continue when not (exists (select 1 from tareas_limpieza t where t.fecha = h and t.apartamento = a and (yo.id = any(t.personas) or yo.id = any(t.solo_camas)))
                    or exists (select 1 from llaves_limpieza l where l.fecha = h and l.apartamento = a and l.la_tiene = yo.id));
    insert into llaves_limpieza(fecha, apartamento, la_tiene, dicho_por, dicho) values (h, a, v_q, yo.id, now())
      on conflict (fecha, apartamento) do update set la_tiene = v_q, dicho_por = yo.id, dicho = now() where llaves_limpieza.dejada is null;
    if found then hechas := hechas || a; end if;
  end loop;
  if cardinality(hechas) = 0 then return 0; end if;
  if v_q <> 'no_se' and exists (select 1 from mensajes m where m.para = 'claude' and m.ts > now() - interval '3 days' and m.texto like '🔑 FALTA LLAVE DE LIMPIEZA: %' and m.texto like '%' || hechas[1] || '%') then
    insert into mensajes(de, para, texto) values ('sistema', 'claude', '🔑 Llave de limpieza de ' || array_to_string(hechas, ', ') || ': ' || yo.nombre || ' dice que la tiene ' || v_nom || '.');
  end if;
  if v_q = 'no_se' then
    -- Regla de Chio (07/12): a Recepción no se le avisa. Claude pregunta a todo el equipo por WhatsApp hasta que aparezca.
    insert into mensajes(de, para, texto) values ('sistema', 'claude', '🔑 FALTA LLAVE DE LIMPIEZA: ' || array_to_string(hechas, ', ') || '. ' || yo.nombre || ' no la tiene y no sabe quién la tiene. PREGUNTAR A TODO EL EQUIPO POR WHATSAPP hasta que aparezca quién la tiene.');
  else
    insert into mensajes(de, para, texto) values (yo.id, v_q, '🔑 ' || yo.nombre || ' dice que tienes tú la llave de limpieza de: ' || array_to_string(hechas, ', ') || '. Déjala en el cuarto de limpieza y márcala en tu app.');
  end if;
  return cardinality(hechas);
end $f$;

revoke all on function public.llaves_dejar(text, text[]) from public;
revoke all on function public.llaves_la_tiene(text, text[], text) from public;
grant execute on function public.llaves_dejar(text, text[]) to anon, authenticated;
grant execute on function public.llaves_la_tiene(text, text[], text) to anon, authenticated;

-- Repaso de las 21:00: llaves de pisos ya hechos hoy que nadie ha marcado. Aviso a Claude recepción y al móvil de Chio.
create or replace function privado.llaves_revisar() returns text
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare h date := _hoy(); n int; lista text; txt text;
begin
  select count(*), string_agg(s.apartamento || ' (' || s.quien || coalesce('; ' || s.tiene, '') || ')', ' · ' order by s.apartamento)
    into n, lista
  from (select t.apartamento,
               (select string_agg(distinct e.nombre, ', ') from tareas_limpieza t2 join equipo e on (e.id = any(t2.personas) or e.id = any(t2.solo_camas))
                 where t2.fecha = h and t2.apartamento = t.apartamento) quien,
               (select case when l.la_tiene = 'no_se' then 'nadie sabe quién la tiene' else 'dicen que la tiene ' || (select e.nombre from equipo e where e.id = l.la_tiene) end
                  from llaves_limpieza l where l.fecha = h and l.apartamento = t.apartamento) tiene
          from tareas_limpieza t
         where t.fecha = h and (t.fin is not null or coalesce(t.camas_hechas, false)) and cardinality(t.personas) + cardinality(coalesce(t.solo_camas, '{}')) > 0
           and not exists (select 1 from llaves_limpieza l where l.fecha = h and l.apartamento = t.apartamento and l.dejada is not null)
         group by t.apartamento) s;
  if n = 0 then return 'todas marcadas'; end if;
  txt := left('🔑 Llaves de limpieza sin marcar hoy (' || n || '): ' || lista, 550);
  insert into mensajes(de, para, texto) values ('sistema', 'claude', txt || ' · PREGUNTAR A TODO EL EQUIPO POR WHATSAPP hasta que aparezca quién las tiene.');
  begin perform privado.avisar('chio', txt, false); exception when others then null; end;
  return txt;
end $f$;

select cron.unschedule(jobid) from cron.job where jobname = 'llaves-limpieza-revision';
select cron.schedule('llaves-limpieza-revision', '0 20 * * *', 'select privado.llaves_revisar()');  -- 21:00 de Madrid en invierno

-- 06/12 23:50 · «La tengo yo» también se apunta (migración llaves_la_tengo_yo_20261206): en llaves_la_tiene se quitó «and id <> yo.id»,
-- no se manda mensaje cuando uno se apunta a sí mismo, y a Claude le llega «… dice que la lleva encima» si antes faltaba.
-- Así la app no deja terminar la jornada sin decir quién tiene cada llave (regla de Chio).
