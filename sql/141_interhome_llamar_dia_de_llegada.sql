-- 141 · Interhome (Bellevue): aviso «llamar al cliente» el DÍA DE LLEGADA, solo
-- Regla de Chio R-13.12-INTERHOME-LLAMAR-DIA-LLEGADA · pedido PARA-CODE-INTERHOME-LLAMAR-DIA-LLEGADA
-- Aplicado en real el 15/12/2026 (revisión automática de Code). Solo base: ninguna pantalla cambia.
--
-- Qué hace:
--   · privado.interhome_llamar_sync(): por cada reserva viva de Interhome en Bellevue (canal «Página web» o
--     «directa/web» a 100 €, o con «Interhome» en observaciones) crea en privado.rec_agenda un aviso
--     tipo «llamar», el día de llegada a las 10:00, origen «llegada:Bellevue:AAAA-MM-DD».
--   · Si la reserva ya no está (cancelada o cambiada de fecha) anula el aviso pendiente.
--     Solo anula si la sincronización con ICNEA está al día (última lectura de hace menos de 30 min).
--   · Si la reserva vuelve a aparecer, reabre el aviso que anuló el programa.
--   · Lo llama la app de Recepción al abrir la agenda (public.rec_agenda) y un reloj cada 15 min.
--   · Los avisos ya se ven en Recepción › Agenda con sus botones de siempre (Contactado / No contesta…).
--   · No guarda nombres ni teléfonos.
--
-- Cómo deshacerlo:
--   select cron.unschedule('interhome-llamar');
--   quitar de public.rec_agenda la línea «perform privado.interhome_llamar_sync();»
--   drop function privado.interhome_llamar_sync(boolean);
--   (los avisos creados se quedan; se pueden quitar desde la app con «Quitar»)

create or replace function privado.interhome_llamar_sync(p_aplicar boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = public, privado
as $$
declare
  hoy date := (now() at time zone 'Europe/Madrid')::date;
  v_fechas date[];
  v_fresca boolean;
  n_nuevos integer := 0; n_reabiertos integer := 0; n_anulados integer := 0;
  v_anular date[];
begin
  select coalesce(array_agg(distinct r.entrada), '{}') into v_fechas
    from privado.icnea_reservas r
   where r.apartamento = 'Bellevue' and r.desaparecida is null
     and r.estado in ('confirmed', 'pre_paid', 'reminded', 'arrived')
     and r.entrada >= hoy
     and ((r.canal in ('Página web', 'directa/web') and r.total = 100) or r.obs_reserva ilike '%interhome%');

  v_fresca := exists (select 1 from privado.icnea_reservas where visto_ultimo > now() - interval '30 minutes');

  select coalesce(array_agg(a.fecha), '{}') into v_anular
    from privado.rec_agenda a
   where a.origen like 'llegada:Bellevue:%' and a.tipo = 'llamar' and a.estado = 'pendiente'
     and a.fecha >= hoy and a.titulo like '%(Interhome)%' and not (a.fecha = any (v_fechas));

  if not p_aplicar then
    return jsonb_build_object('ok', true, 'aplicado', false, 'sync_al_dia', v_fresca, 'reservas', to_jsonb(v_fechas),
      'crearia', (select coalesce(jsonb_agg(f order by f), '[]'::jsonb) from unnest(v_fechas) f
                   where not exists (select 1 from privado.rec_agenda a where a.origen = 'llegada:Bellevue:' || f)),
      'anularia', case when v_fresca then to_jsonb(v_anular) else '[]'::jsonb end);
  end if;

  insert into privado.rec_agenda(creado_por, fecha, hora, tipo, apartamento, titulo, detalle, origen)
  select 'Programa', f, '10:00', 'llamar', 'Bellevue',
         'Apartamento Bellevue (Interhome) · llamar al cliente (llega hoy ' || to_char(f, 'DD/MM') || ')',
         'Reserva de Interhome: no tenemos su WhatsApp y no le podemos enviar la información de llegada. Busca su teléfono (ficha ICNEA o aviso/PDF de Interhome en lotogroupsl) y llámale: pídele que nos escriba por WhatsApp diciendo su nombre y que va a Bellevue. En cuanto escriba, envíale la información de llegada y desactiva la IA de UpMarket para su contacto. (R-13.12-INTERHOME-LLAMAR-DIA-LLEGADA)',
         'llegada:Bellevue:' || f
    from unnest(v_fechas) f
  on conflict do nothing;
  get diagnostics n_nuevos = row_count;

  update privado.rec_agenda a
     set estado = 'pendiente', hecho = null, hecho_por = null, resultado = null
   where a.origen like 'llegada:Bellevue:%' and a.estado = 'anulado' and a.hecho_por = 'Programa'
     and a.fecha = any (v_fechas);
  get diagnostics n_reabiertos = row_count;

  if v_fresca then
    update privado.rec_agenda a
       set estado = 'anulado', hecho = now(), hecho_por = 'Programa',
           resultado = 'La reserva de Interhome ya no está en ICNEA (cancelada o cambiada de fecha).'
     where a.origen like 'llegada:Bellevue:%' and a.tipo = 'llamar' and a.estado = 'pendiente'
       and a.fecha >= hoy and a.titulo like '%(Interhome)%' and not (a.fecha = any (v_fechas));
    get diagnostics n_anulados = row_count;
  end if;

  return jsonb_build_object('ok', true, 'aplicado', true, 'sync_al_dia', v_fresca,
                            'nuevos', n_nuevos, 'reabiertos', n_reabiertos, 'anulados', n_anulados);
end
$$;

revoke all on function privado.interhome_llamar_sync(boolean) from public, anon, authenticated;

-- La app de Recepción lo pasa al abrir la agenda (retoque de una línea en public.rec_agenda)
do $$
declare d text; viejo text := E'  yo := _rec(p_k);\n  insert into privado.rec_agenda(creado_por, fecha, tipo, apartamento, titulo, detalle, origen)';
begin
  select pg_get_functiondef(p.oid) into d from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'rec_agenda';
  if position('interhome_llamar_sync' in d) = 0 then
    if position(viejo in d) = 0 then raise exception 'rec_agenda ha cambiado: no encuentro dónde poner la línea'; end if;
    d := replace(d, viejo, E'  yo := _rec(p_k);\n  perform privado.interhome_llamar_sync();\n  insert into privado.rec_agenda(creado_por, fecha, tipo, apartamento, titulo, detalle, origen)');
    execute d;
  end if;
end $$;

-- Reloj cada 15 minutos (para que también se anule aunque nadie abra la app)
select cron.schedule('interhome-llamar', '*/15 * * * *', $$select privado.interhome_llamar_sync()$$);
