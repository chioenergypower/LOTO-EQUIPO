-- 108 · Chio 10/12/2026: el propietario cierra y vuelve a abrir fechas desde el calendario de SU app, y queda hecho en ICNEA al momento
--   («que pueden bloquear, desbloquear, cerrar reservas y abrirlas también en su calendario»).
-- · prop_pedir («Me alojo yo» o «Cerrar el piso») → privado.prop_pedido_icnea cierra esas NOCHES en ICNEA (icnea_claude 'cerrar_noches',
--   función icnea-cerrar-fechas, que comprueba antes y después). Si sale bien, la petición queda «hecho»; si no, queda «pendiente» y
--   Claude recepción la hace a mano (como antes).
-- · prop_pedido_cancelar de una petición ya cerrada (antes de empezar) → abre esas mismas noches en ICNEA.
-- · Recepción sigue con lo suyo: el coste, los datos del cliente del propietario, la limpieza.
-- Nada se borra.

alter table privado.prop_pedidos add column if not exists icnea_cerrado timestamptz;
alter table privado.prop_pedidos add column if not exists icnea_abierto timestamptz;
alter table privado.prop_pedidos add column if not exists icnea_error text;

create or replace function privado.prop_pedido_icnea(p_id bigint, p_abrir boolean default false, p_ensayo boolean default false) returns jsonb
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare x privado.prop_pedidos; r jsonb; ok boolean;
begin
  select * into x from privado.prop_pedidos where id = p_id;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  r := privado.icnea_claude(case when p_abrir then 'abrir_noches' else 'cerrar_noches' end,
         jsonb_build_object('apartamento', x.piso, 'desde', x.entrada, 'hasta', x.salida - 1, 'ensayo', p_ensayo));
  ok := coalesce((r->>'ok')::boolean, false);
  if not p_ensayo then
    if ok and not p_abrir then update privado.prop_pedidos set icnea_cerrado = now(), icnea_error = null where id = p_id;
    elsif ok and p_abrir then update privado.prop_pedidos set icnea_abierto = now(), icnea_error = null where id = p_id;
    else update privado.prop_pedidos set icnea_error = left(coalesce(r->>'motivo', r->>'error', 'error'), 300) where id = p_id; end if;
  end if;
  return jsonb_build_object('ok', ok, 'icnea', r);
end $f$;
revoke all on function privado.prop_pedido_icnea(bigint, boolean, boolean) from public, anon, authenticated;

-- prop_pedir: cierra en ICNEA al momento y lo dice en la nota a recepción
do $do$ declare d text; begin
  d := pg_get_functiondef('public.prop_pedir(text,jsonb)'::regprocedure);
  d := replace(d, $x$  return jsonb_build_object('ok', true, 'id', v_id, 'coste', v_coste);$x$,
$x$  -- sql/108: se cierra ya en ICNEA
  if coalesce((privado.prop_pedido_icnea(v_id))->>'ok', 'false')::boolean then
    update privado.prop_pedidos set estado = 'hecho', resuelto = now(), respuesta = 'Fechas cerradas en el calendario de reservas.' where id = v_id;
    insert into rec_notas (de, para, apartamento, texto, importante, tipo)
    values ('Code', 'Claude', v_piso, '✅ La petición n.º ' || v_id || ' del propietario de ' || v_piso || ' YA ESTÁ CERRADA EN ICNEA (automático, sql/108): no la cierres tú. '
            || 'Solo lo tuyo: coste, datos del cliente si es un cliente suyo, limpieza y llegada. No hace falta prop_pedido_resolver.', false, 'nota');
    return jsonb_build_object('ok', true, 'id', v_id, 'coste', v_coste, 'cerrado', true);
  end if;
  return jsonb_build_object('ok', true, 'id', v_id, 'coste', v_coste, 'cerrado', false);$x$);
  if d !~ 'sql/108' then raise exception 'prop_pedir sin cambiar'; end if;
  execute d;
end $do$;

-- prop_pedido_cancelar: si ya estaba cerrada en ICNEA, la abre
do $do$ declare d text; begin
  d := pg_get_functiondef('public.prop_pedido_cancelar(text,bigint)'::regprocedure);
  d := replace(d, $x$  update privado.prop_pedidos set estado = 'cancelado', resuelto = now() where id = x.id;$x$,
$x$  update privado.prop_pedidos set estado = 'cancelado', resuelto = now() where id = x.id;
  if x.estado = 'hecho' and x.icnea_cerrado is not null and x.icnea_abierto is null then   -- sql/108: se abre ya en ICNEA
    if coalesce((privado.prop_pedido_icnea(x.id, true))->>'ok', 'false')::boolean then
      insert into rec_notas (de, para, apartamento, texto, importante, tipo)
      values ('Code', 'Claude', x.piso, '✅ El propietario de ' || x.piso || ' ha cancelado su petición n.º ' || x.id || ' (del ' || to_char(x.entrada, 'DD/MM') || ' al '
              || to_char(x.salida, 'DD/MM') || ') y esas noches YA ESTÁN ABIERTAS en ICNEA (automático). No hagas nada en ICNEA.', false, 'nota');
      return jsonb_build_object('ok', true, 'abierto', true);
    end if;
  end if;$x$);
  if d !~ 'sql/108' then raise exception 'prop_pedido_cancelar sin cambiar'; end if;
  execute d;
end $do$;
