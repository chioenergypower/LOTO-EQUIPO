-- 202 · Repaso de las 21:00 del 29/12 (planner del 30) y del 30/12 (planner del 31)
-- Pedido de Chio 23/12: todo sigue abierto en ICNEA; el cliente se queda en el piso que reservó
-- (la vigía de sql/201 ya pasa la limpieza sola al día de su llegada). A las 21:00 de la víspera
-- se deja organizado el planner del día siguiente; si hace falta, se cierra algún piso.
-- Realojar en otro piso limpio SOLO si algo se escapa. Code tiene OK para organizar la limpieza.

create or replace function privado.repaso_noche_cierre(p_dia date default null, p_aplicar boolean default true)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $$
declare d date := coalesce(p_dia, _hoy() + 1); txt text; vend text; lleg text; libres text; plan text; n int;
begin
  -- pisos cerrados (auto158) en la noche d-1 o d con reserva que duerme esa noche
  select string_agg(upper(b.apartamento) || ' (entra ' || to_char(r.entrada,'DD/MM') || ', ' || coalesce(r.canal,'') || ')', ', ' order by b.apartamento)
    into vend
  from bloqueos b join privado.icnea_reservas r on r.apartamento = b.apartamento and r.desaparecida is null
       and r.estado in ('confirmed','pre_paid','reminded','arrived','requested') and r.entrada <= b.desde and r.salida > b.desde
  where b.tipo = 'cierre' and b.desde = b.hasta and b.desde in (d - 1, d) and b.motivo like any (array['auto158%','✅ VENDIDA%']);

  -- llegadas el día d en esos pisos
  select string_agg(upper(b.apartamento), ', ' order by b.apartamento) into lleg
  from bloqueos b where b.tipo = 'cierre' and b.desde = b.hasta and b.desde in (d - 1, d)
    and b.motivo like any (array['auto158%','✅ VENDIDA%'])
    and exists (select 1 from privado.icnea_reservas r where r.apartamento = b.apartamento and r.desaparecida is null
                and r.estado in ('confirmed','pre_paid','reminded') and r.entrada = d);

  -- planner del día d por pareja
  select string_agg(p, ' · ' order by p) into plan from (
    select coalesce(array_to_string(personas, '+'), 'SIN PAREJA') || ': ' || count(*) || ' (' ||
           string_agg(apartamento || case when tipo <> 'salida' then ' ' || tipo else '' end, ', ' order by apartamento) || ')' p
    from tareas_limpieza where fecha = d group by personas) x;
  select count(*) into n from tareas_limpieza where fecha = d;

  txt := '🗓️ REPASO 21:00 · planner del ' || to_char(d,'DD/MM') || ' (' || n || ' limpiezas). '
      || 'Noches cerradas vendidas: ' || coalesce(vend, 'ninguna') || '. '
      || 'Llegadas ese día en esos pisos: ' || coalesce(lleg, 'ninguna') || '. '
      || 'Reparto: ' || coalesce(plan, 'vacío') || '.';

  if p_aplicar then
    insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'Claude', null,
      txt || ' Tú: compara con ICNEA (reservas de última hora), que cada cliente quede en SU piso con la limpieza ese día, '
          || 'equilibra parejas, y si un piso no da tiempo propón cerrarlo a Chio. Realojar en otro piso limpio solo si algo se escapó. '
          || 'Manda a Chio el planner final.', true, 'aviso');
    perform privado.avisar('chio', txt, false);
  end if;
  return jsonb_build_object('dia', d, 'texto', txt);
end $$;
revoke all on function privado.repaso_noche_cierre(date, boolean) from public, anon, authenticated;

-- 21:00 Madrid = 20:00 UTC, los días 29 y 30 de diciembre
select cron.schedule('repaso-21h-noches-cierre', '0 20 29,30 12 *', 'select privado.repaso_noche_cierre(null, true)');
