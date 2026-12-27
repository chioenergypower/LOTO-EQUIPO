-- 218 · Panel de Chio (27/12)
--  1) «🗑 Archivar» en los mensajes de propietarios (con «Deshacer»). Columna nueva `archivado`:
--     no se usa `oculto` porque ese es el del propio propietario (prop_avisos_quitar_tachados).
--  2) Las alarmas de precios ICNEA (sql/216) también salen en el panel (Agenda), no solo en el móvil.

alter table privado.prop_mensajes add column if not exists archivado timestamptz;

create or replace function public.chio_prop_msg_archivar(p_k text, p_id bigint, p_si boolean default true)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
begin
  perform _chio(p_k);
  update privado.prop_mensajes set archivado = case when p_si then now() else null end
   where id = p_id and de = 'propietario';
  if not found then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.chio_prop_msg_archivar(text, bigint, boolean) from public;
grant execute on function public.chio_prop_msg_archivar(text, bigint, boolean) to anon, authenticated;

-- chio_propietarios: cada mensaje lleva «archivado»
do $$
declare f text := pg_get_functiondef('public.chio_propietarios(text)'::regprocedure);
begin
  if position('''archivado''' in f) = 0 then
    f := replace(f, '''respondido'', m.respondido)', '''respondido'', m.respondido, ''archivado'', m.archivado)');
    if position('''archivado''' in f) = 0 then raise exception 'chio_propietarios: no encuentro dónde poner archivado'; end if;
    execute f;
  end if;
end $$;

-- alarmas de precios también al panel (Agenda de Chio)
do $$
declare f text := pg_get_functiondef('privado.icnea_precios_revisar()'::regprocedure);
begin
  if position('origen = ''precios''' in f) = 0 and position('''precios'', ''Precios ICNEA' in f) = 0 then
    f := replace(f, '    update privado.icnea_precios_alarmas set avisada = now() where avisada is null and resuelta is null;',
      '    insert into privado.chio_pendientes (tipo, origen, titulo, detalle) values (''aviso'', ''precios'', ''Precios ICNEA: alarmas nuevas'', left(txt, 2000));
    update privado.icnea_precios_alarmas set avisada = now() where avisada is null and resuelta is null;');
    if position('''precios'', ''Precios ICNEA' in f) = 0 then raise exception 'revisar: no encuentro dónde poner el aviso'; end if;
    execute f;
  end if;
end $$;

-- el primer aviso de hoy (solo fue al móvil) también al panel
insert into privado.chio_pendientes (tipo, origen, titulo, detalle)
select 'aviso', 'precios', 'Precios ICNEA: alarmas nuevas', string_agg(l, ' · ')
  from (select case tipo when 'vendida_barata' then '💸 Vendida muy barata' when 'min1_fuerte' then '1️⃣ Mínimo 1 noche' else tipo end
               || ': ' || string_agg(apartamento || ' ' || to_char(dia, 'DD/MM') || ' (' || detalle || ')', ', ' order by dia, apartamento) l
          from privado.icnea_precios_alarmas where resuelta is null group by tipo) s
having count(*) > 0 and not exists (select 1 from privado.chio_pendientes where origen = 'precios');
