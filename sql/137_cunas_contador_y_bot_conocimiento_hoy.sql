-- 137 · Contador de cunas (regla R-11.12-CUNAS-PETICION-PREVIA: solo hay 3) y lista de lo que el bot aprendió hoy
-- (pedidos de Claude recepción del 11/12 y del 12/12 17:56, PARA-CODE-APRENDER-RESPUESTAS-HUMANAS).
-- Solo base: ninguna pantalla cambia. Lo usa Claude recepción.
--
--   select privado.cunas_apuntar('Ganesh', '2026-12-11', '2026-12-13', 'pedida por Booking');
--        → la apunta si queda cuna libre TODAS las noches; si no, NO la apunta y dice qué pisos las tienen.
--   select privado.cunas_en_uso();                       → hoy
--   select privado.cunas_en_uso('2026-12-19', '2026-12-22');  → el peor día de esas fechas
--   select privado.cunas_quitar(<id>);                   → se anuló o se retiró antes
--   select * from privado.bot_conocimiento_hoy;          → filas de bot_conocimiento nuevas o cambiadas hoy
--
-- El número de cunas está en ajustes.cunas_total (3). Una cuna cuenta las noches de «desde» a «hasta» (el día de salida ya no).
--
-- DESHACER:
--   drop view privado.bot_conocimiento_hoy;
--   drop function privado.cunas_quitar(bigint); drop function privado.cunas_apuntar(text, date, date, text, text);
--   drop function privado.cunas_en_uso(date, date); drop table privado.cunas; delete from ajustes where clave = 'cunas_total';

create table if not exists privado.cunas (
  id bigint generated always as identity primary key,
  apartamento text not null,
  desde date not null,
  hasta date not null,
  nota text,
  creado timestamptz not null default now(),
  creado_por text not null default 'Claude',
  quitada timestamptz,
  check (hasta >= desde)
);
alter table privado.cunas enable row level security;
revoke all on privado.cunas from public, anon, authenticated;

insert into ajustes(clave, valor) values ('cunas_total', '3'::jsonb) on conflict (clave) do nothing;

create or replace function privado.cunas_en_uso(p_desde date default null, p_hasta date default null)
returns jsonb language plpgsql stable set search_path to 'public' as $$
declare
  v_d date := coalesce(p_desde, (now() at time zone 'Europe/Madrid')::date);
  v_h date := coalesce(p_hasta, v_d);
  v_total int := coalesce((select (valor#>>'{}')::int from ajustes where clave = 'cunas_total'), 3);
  v_max int; v_dia date; v_lista jsonb;
begin
  if v_h < v_d then v_h := v_d; end if;
  -- noches de v_d a v_h (si son el mismo día, ese día)
  select g.dia::date, count(c.id) into v_dia, v_max
    from generate_series(v_d, greatest(v_d, v_h - 1), interval '1 day') g(dia)
    left join privado.cunas c on c.quitada is null and c.desde <= g.dia::date
         and (g.dia::date < c.hasta or (c.desde = c.hasta and c.desde = g.dia::date))
   group by 1 order by 2 desc, 1 limit 1;
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'piso', c.apartamento, 'desde', c.desde, 'hasta', c.hasta, 'nota', c.nota) order by c.desde, c.apartamento), '[]'::jsonb)
    into v_lista
    from privado.cunas c
   where c.quitada is null and c.desde <= greatest(v_d, v_h - 1) and (c.hasta > v_d or (c.desde = c.hasta and c.desde >= v_d));
  return jsonb_build_object('total', v_total, 'en_uso', coalesce(v_max, 0), 'libres', v_total - coalesce(v_max, 0),
                            'peor_dia', v_dia, 'desde', v_d, 'hasta', v_h, 'cunas', v_lista);
end $$;

create or replace function privado.cunas_apuntar(p_apartamento text, p_desde date, p_hasta date, p_nota text default null, p_por text default 'Claude')
returns jsonb language plpgsql set search_path to 'public' as $$
declare v jsonb; v_id bigint; v_ya bigint;
begin
  if p_apartamento is null or p_desde is null or p_hasta is null or p_hasta < p_desde then
    return jsonb_build_object('ok', false, 'motivo', 'Faltan el piso o las fechas, o la salida es antes que la entrada.');
  end if;
  select id into v_ya from privado.cunas
   where quitada is null and lower(apartamento) = lower(p_apartamento) and desde = p_desde and hasta = p_hasta limit 1;
  if v_ya is not null then
    return jsonb_build_object('ok', true, 'id', v_ya, 'repetida', true) || privado.cunas_en_uso(p_desde, p_hasta);
  end if;
  v := privado.cunas_en_uso(p_desde, p_hasta);
  if (v->>'libres')::int <= 0 then
    return jsonb_build_object('ok', false, 'motivo', 'NO QUEDA CUNA LIBRE: las ' || (v->>'total') || ' están puestas el ' || to_char((v->>'peor_dia')::date, 'DD/MM') || '. No se ha apuntado.') || v;
  end if;
  insert into privado.cunas(apartamento, desde, hasta, nota, creado_por)
  values (p_apartamento, p_desde, p_hasta, p_nota, coalesce(p_por, 'Claude')) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id) || privado.cunas_en_uso(p_desde, p_hasta);
end $$;

create or replace function privado.cunas_quitar(p_id bigint)
returns jsonb language plpgsql set search_path to 'public' as $$
declare n int;
begin
  update privado.cunas set quitada = now() where id = p_id and quitada is null;
  get diagnostics n = row_count;
  return jsonb_build_object('ok', n = 1) || privado.cunas_en_uso();
end $$;

revoke all on function privado.cunas_en_uso(date, date) from public, anon, authenticated;
revoke all on function privado.cunas_apuntar(text, date, date, text, text) from public, anon, authenticated;
revoke all on function privado.cunas_quitar(bigint) from public, anon, authenticated;

create or replace view privado.bot_conocimiento_hoy as
  select id, tema, pregunta_tipo, respuesta_buena, apartamento, temporada, origen, notas,
         actualizado at time zone 'Europe/Madrid' as actualizado_madrid
    from public.bot_conocimiento
   where (actualizado at time zone 'Europe/Madrid')::date = (now() at time zone 'Europe/Madrid')::date
   order by actualizado desc;
revoke all on privado.bot_conocimiento_hoy from public, anon, authenticated;
