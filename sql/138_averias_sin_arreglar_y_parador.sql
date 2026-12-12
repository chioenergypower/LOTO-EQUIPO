-- sql/138 · Averías que no se pueden arreglar (decide el propietario) + lista diaria para el mensaje del Parador
-- Pedido PARA-CODE-AVERIAS-PROPIETARIO-Y-PARADOR (Chio 12/12/2026 11:12-11:18; reglas R-12.12-AVERIA-INFORME-PROPIETARIO
-- y R-12.12-PARADOR-PISTAS-A-CLIENTES). Caso real: GUARIDA parte 142 (radiador de la litera) quedó «terminado» sin arreglar.
--
-- 1) Tabla NUEVA privado.partes_averia (no se toca la tabla partes): una fila por parte que el técnico cierra
--    diciendo «NO queda arreglado». Guarda el aparato (marca/modelo), qué pasa, si hay que comprar, el informe al
--    propietario y su decisión (compra_el | buscamos_nosotros).
-- 2) public.parte_sin_arreglar(p_k, p_id, p_aparato, p_motivo): desde la app de mantenimiento (José Matador) o la de
--    limpieza (José Luis). Para el reloj, cierra la visita (el tiempo se cobra como siempre), crea la fila de avería,
--    avisa a Recepción (urgente), a Claude recepción (nota importante: mandar el informe al propietario) y a Chio al móvil.
-- 3) Para Claude recepción (solo service_role): privado.averias_abiertas(), privado.averia_informe_enviado(parte),
--    privado.averia_decision(parte, decision, nota), privado.averia_cerrar(parte, nota).
-- 4) privado.parador_para_alojados(): el parte de la estación de HOY (bot_conocimiento «Estación / …» actualizado hoy)
--    y los pisos con clientes alojados hoy (piso, entrada, salida, si sale hoy, idioma). Sin nombres. El mensaje lo
--    manda Claude recepción por UpMarket; si es_de_hoy = false NO se manda nada.
-- Cómo deshacer: drop function public.parte_sin_arreglar(text,bigint,text,text); drop function privado.averias_abiertas();
--   drop function privado.averia_informe_enviado(bigint); drop function privado.averia_decision(bigint,text,text);
--   drop function privado.averia_cerrar(bigint,text); drop function privado.parador_para_alojados(); (la tabla se puede dejar).

create table if not exists privado.partes_averia (
  parte_id bigint primary key references public.partes(id),
  apartamento text not null,
  aparato text,
  motivo text,
  requiere_compra boolean not null default true,
  fotos int not null default 0,
  estado text not null default 'falta_informe' check (estado in ('falta_informe','esperando_propietario','compra_el','buscamos_nosotros','cerrada')),
  informe_enviado timestamptz,
  decision text check (decision in ('compra_el','buscamos_nosotros')),
  decision_nota text,
  decision_en timestamptz,
  cerrada timestamptz,
  creado timestamptz not null default now(),
  creado_por text
);
alter table privado.partes_averia enable row level security;
revoke all on privado.partes_averia from public, anon, authenticated;
comment on table privado.partes_averia is 'sql/138: partes cerrados SIN arreglar; el propietario decide (R-12.12-AVERIA-INFORME-PROPIETARIO).';

-- partes_avisos admite el tipo nuevo «sin_arreglar» (se amplía la lista; no se quita ninguno).
do $$ declare c text; begin
  select conname into c from pg_constraint where conrelid = 'privado.partes_avisos'::regclass and contype = 'c' and pg_get_constraintdef(oid) ilike '%tipo%';
  if c is not null then execute format('alter table privado.partes_avisos drop constraint %I', c); end if;
end $$;
alter table privado.partes_avisos add constraint partes_avisos_tipo_check
  check (tipo = any (array['aviso','voy','no_puedo','sin_respuesta','compra','arreglado','sin_arreglar']));

create or replace function public.parte_sin_arreglar(p_k text, p_id bigint, p_aparato text, p_motivo text)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare yo equipo; p partes; piso text; d text; nf int; prop boolean;
        ap text := nullif(left(trim(coalesce(p_aparato, '')), 200), '');
        mo text := nullif(left(trim(coalesce(p_motivo, '')), 600), '');
        arr jsonb;
begin
  yo := _quien(p_k); perform _puede_mant(yo);
  if mo is null then raise exception 'falta_texto'; end if;
  select * into p from partes where id = p_id and estado <> 'terminado' for update;
  if not found then raise exception 'parte_no_existe'; end if;
  piso := upper(coalesce(nullif(p.apartamento, ''), 'SIN PISO'));
  d := left(trim(p.descripcion), 120);
  arr := case when jsonb_typeof(p.notas) = 'array' then p.notas else '[]'::jsonb end;
  perform _parte_parar(p_id);
  update partes q set estado = 'terminado', cerrado = now(), asignado = coalesce(q.asignado, yo.id),
         tarifa = coalesce(q.tarifa, _tarifa_parte(coalesce(q.asignado, yo.id))),
         cargo_propietario = coalesce((select a.cobrar_mantenimiento from apartamentos a where a.id = q.apartamento), true),
         notas = arr || jsonb_build_object('ts', now(), 'por', yo.nombre, 'texto',
                   '❌ NO queda arreglado: ' || mo || coalesce(' · Aparato: ' || ap, ''))
   where q.id = p_id;
  perform _parte_recalc(p_id);
  select count(*) into nf from partes_fotos where parte_id = p_id;
  select not coalesce(a.propio, false) into prop from apartamentos a where a.id = p.apartamento;
  insert into privado.partes_averia(parte_id, apartamento, aparato, motivo, fotos, creado_por,
                                    estado)
  values (p_id, coalesce(p.apartamento, ''), ap, mo, nf, yo.id,
          case when coalesce(prop, false) then 'falta_informe' else 'buscamos_nosotros' end)
  on conflict (parte_id) do update set aparato = excluded.aparato, motivo = excluded.motivo, fotos = excluded.fotos;
  insert into privado.partes_avisos(parte_id, tipo, persona, detalle)
  values (p_id, 'sin_arreglar', yo.id, jsonb_build_object('aparato', ap, 'motivo', mo));
  insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', p.apartamento,
    piso || ': ❌ ' || yo.nombre || ' ha ido al parte ' || p_id || ' (' || d || ') y NO queda arreglado: ' || mo
    || coalesce(' · Aparato: ' || ap, '') || case when nf = 0 then ' · Sin foto: pedídsela.' else '' end
    || ' · Si hay cliente, solución provisional (p. ej. radiador portátil).', true);
  insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('Code', 'Claude', p.apartamento,
    '🔧 AVERÍA SIN ARREGLAR · ' || piso || ' · parte ' || p_id || ' (' || d || '): ' || mo || coalesce(' · Aparato: ' || ap, '')
    || ' · Fotos: ' || nf || '. '
    || case when coalesce(prop, false)
         then 'Piso de PROPIETARIO → mándale el informe (R-12.12-AVERIA-INFORME-PROPIETARIO: qué pasó, qué vio el técnico, aparato y foto, opciones «lo compra él» o «buscamos nosotros»). Luego: select privado.averia_informe_enviado(' || p_id || '); y cuando conteste: select privado.averia_decision(' || p_id || ', ''compra_el'' o ''buscamos_nosotros'', ''nota'');'
         else 'Piso de LOTO → lo compra Chio (no hay propietario que decida).' end, true, 'nota');
  perform privado.avisar('chio', '🔧 ' || piso || ': el parte ' || p_id || ' NO queda arreglado (' || mo || ').'
    || case when coalesce(prop, false) then ' Se le manda el informe al propietario para que decida.' else ' Hay que comprar o cambiar el aparato.' end, false);
  return jsonb_build_object('ok', true, 'fotos', nf, 'propietario', coalesce(prop, false));
end $function$;
revoke all on function public.parte_sin_arreglar(text, bigint, text, text) from public;
grant execute on function public.parte_sin_arreglar(text, bigint, text, text) to anon, authenticated;

create or replace function privado.averias_abiertas()
returns table(parte_id bigint, apartamento text, estado text, aparato text, motivo text, fotos int, creado timestamptz,
              informe_enviado timestamptz, decision text, propietario text, email_propietario boolean)
language sql security definer set search_path to 'public', 'privado' as $function$
  select a.parte_id, a.apartamento, a.estado, a.aparato, a.motivo,
         (select count(*)::int from partes_fotos f where f.parte_id = a.parte_id), a.creado, a.informe_enviado, a.decision,
         pp.id, pp.email is not null
    from privado.partes_averia a
    left join lateral (select x.id, x.email from privado.prop_propietarios x where a.apartamento = any(x.pisos) limit 1) pp on true
   where a.estado <> 'cerrada' order by a.creado;
$function$;

create or replace function privado.averia_informe_enviado(p_parte bigint)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $function$
begin
  update privado.partes_averia set informe_enviado = now(), estado = 'esperando_propietario'
   where parte_id = p_parte and estado = 'falta_informe';
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no está en «falta_informe»'); end if;
  return jsonb_build_object('ok', true);
end $function$;

create or replace function privado.averia_decision(p_parte bigint, p_decision text, p_nota text default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare a privado.partes_averia;
begin
  if p_decision not in ('compra_el', 'buscamos_nosotros') then return jsonb_build_object('ok', false, 'motivo', 'decision: compra_el o buscamos_nosotros'); end if;
  update privado.partes_averia set decision = p_decision, decision_nota = nullif(left(trim(coalesce(p_nota, '')), 600), ''),
         decision_en = now(), estado = p_decision
   where parte_id = p_parte and estado <> 'cerrada' returning * into a;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no existe o ya cerrada'); end if;
  perform privado.avisar('chio', '🔧 ' || upper(a.apartamento) || ' (parte ' || p_parte || '): el propietario '
    || case when p_decision = 'compra_el' then 'lo COMPRA ÉL.' else 'quiere que lo BUSQUEMOS NOSOTROS.' end
    || coalesce(' ' || a.decision_nota, ''), false);
  insert into mensajes(de, para, apartamento, texto) values ('sistema', 'recepcion', a.apartamento,
    upper(a.apartamento) || ': 🔧 decisión del propietario sobre el parte ' || p_parte || ': '
    || case when p_decision = 'compra_el' then 'lo compra él.' else 'lo buscamos nosotros.' end || coalesce(' ' || a.decision_nota, ''));
  return jsonb_build_object('ok', true);
end $function$;

create or replace function privado.averia_cerrar(p_parte bigint, p_nota text default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $function$
begin
  update privado.partes_averia set estado = 'cerrada', cerrada = now(),
         decision_nota = coalesce(decision_nota || ' · ', '') || coalesce(nullif(left(trim(coalesce(p_nota, '')), 300), ''), 'cerrada')
   where parte_id = p_parte and estado <> 'cerrada';
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no existe o ya cerrada'); end if;
  return jsonb_build_object('ok', true);
end $function$;

create or replace function privado.parador_para_alojados()
returns jsonb language sql security definer set search_path to 'public', 'privado' as $function$
  with h as (select (now() at time zone 'Europe/Madrid')::date d),
  parte as (select b.id, b.tema, b.respuesta_buena, (b.actualizado at time zone 'Europe/Madrid') act
              from bot_conocimiento b, h
             where b.tema ilike 'Estaci%' and (b.actualizado at time zone 'Europe/Madrid')::date = h.d),
  aloj as (select e.apartamento, e.llegada, e.salida, e.salida = h.d sale_hoy, coalesce(e.origen, '') origen,
                  (select r.idioma from privado.icnea_reservas r where r.apartamento = e.apartamento and r.entrada = e.llegada
                     and r.desaparecida is null order by r.visto_ultimo desc nulls last limit 1) idioma
             from estancias e, h where e.llegada <= h.d and e.salida >= h.d and e.apartamento <> 'Casa Chio')
  select jsonb_build_object(
    'fecha', (select d from h),
    'es_de_hoy', exists (select 1 from parte),
    'aviso', case when exists (select 1 from parte) then 'Mandar a cada piso por su canal, en su idioma, sin saltos de línea, citando «según el parte oficial de Sierra Nevada de hoy». Los que salen hoy: solo si aún no se han ido.'
                  else 'NO MANDAR: el parte de la estación (bot_conocimiento «Estación / …») no se ha actualizado hoy. Léelo primero en sierranevada.es.' end,
    'parte', coalesce((select jsonb_agg(jsonb_build_object('tema', tema, 'texto', respuesta_buena, 'hora', to_char(act, 'HH24:MI')) order by id) from parte), '[]'::jsonb),
    'alojados', coalesce((select jsonb_agg(jsonb_build_object('piso', apartamento, 'entrada', llegada, 'salida', salida, 'sale_hoy', sale_hoy,
                                                               'idioma', coalesce(idioma, '?'), 'origen', origen) order by sale_hoy, apartamento) from aloj), '[]'::jsonb));
$function$;

revoke all on function privado.averias_abiertas(), privado.averia_informe_enviado(bigint), privado.averia_decision(bigint, text, text),
                       privado.averia_cerrar(bigint, text), privado.parador_para_alojados() from public, anon, authenticated;

-- Caso real que lo originó: GUARIDA parte 142 (ya cerrado como «terminado» el 12/12 sin arreglar). Falta el informe al propietario.
insert into privado.partes_averia(parte_id, apartamento, aparato, motivo, fotos, estado, creado_por)
select 142, 'Guarida', 'Radiador HAVERLAND ES4D (230 V, 500 W), habitación de la litera', 'No calienta y el panel de control tampoco funciona: hay que cambiarlo por otro (José Luis 12/12).', 
       (select count(*) from public.partes_fotos where parte_id = 142), 'falta_informe', 'Code (sql/138)'
where exists (select 1 from public.partes where id = 142)
on conflict (parte_id) do nothing;
