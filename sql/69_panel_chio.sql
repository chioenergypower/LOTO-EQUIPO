-- 69 · Panel de Chio («mi panel»): todo lo importante de la empresa en un sitio (08/12/2026)
--
-- Pedido de Chio 08/12: una app solo para ella, limpia y con pocas letras: el trabajo del día (entradas, salidas,
-- quién limpia), los días en rojo (mucha carga o decisión suya), Recepción en corto, mantenimiento (urgente y todo
-- lo pendiente), reservas de ICNEA, administración por piso y por mes, pagos pendientes, correos que necesitan su
-- mano y su agenda, desde donde también le manda tareas a Claude. Además: SOLO ELLA puede cambiar quién hace un piso.
--
-- CAMBIO DE ESTRUCTURA (solo añade; no se borra ni se cambia nada):
--   · privado.chio_agenda      → su agenda personal.
--   · privado.chio_pendientes  → lo que Claude (o Code) le deja a Chio: pagos, cobros, decisiones, avisos, correos.
--   · ajustes.externos_limpieza → regla de Chio: limpieza de pisos externos (Pablo, Emilio, Belén, Pedro) a 140 € si
--     vienen huéspedes y 120 € si viene el propietario; sin factura; se cobra por WhatsApp cada mes, a la cuenta de BBVA.
-- Funciones nuevas (solo contestan a la llave de Chio; a cualquier otro le dan «solo_chio»):
--   · public.chio_panel(p_k)                 → todo lo del día en un JSON corto (solo lee).
--   · public.chio_admin(p_k, p_apartamento)  → administración: sin piso = resumen y externos; con piso = por meses (solo lee).
--   · public.chio_hacer(p_k, p_que, p)       → lo poco que escribe: su agenda, decirle algo a Claude, contestar un
--     pendiente, dar por visto un correo o pasárselo a Claude.
--   · privado.para_chio(tipo, titulo, …)     → PARA CLAUDE: dejarle algo a Chio en su panel (si es urgente, además al móvil).
--   · privado.para_chio_cerrar(id, nota)     → PARA CLAUDE: quitarlo cuando ya está resuelto.
-- Cambia: public.rec_tarea_personas → solo Chio (antes cualquiera de Recepción).
-- Los importes de administración son los que da ICNEA (lo cobrado al cliente, comisión del canal, limpieza); NO es la
-- liquidación al propietario, que sigue sin programar.
-- Deshacer: drop function public.chio_panel(text), public.chio_admin(text,text), public.chio_hacer(text,text,jsonb),
--   privado.para_chio(text,text,text,boolean,numeric,date,text,text), privado.para_chio_cerrar(bigint,text), public._chio(text);
--   y en rec_tarea_personas volver a poner «yo := _rec(p_k)». Las dos tablas pueden quedarse (no molestan).

create table if not exists privado.chio_agenda (
  id bigserial primary key,
  creado timestamptz not null default now(),
  fecha date,
  hora text,
  texto text not null,
  hecho timestamptz
);
create table if not exists privado.chio_pendientes (
  id bigserial primary key,
  creado timestamptz not null default now(),
  tipo text not null check (tipo in ('pago', 'cobro', 'decision', 'aviso', 'info', 'email')),
  titulo text not null,
  detalle text,
  piso text,
  importe numeric,
  vence date,
  urgente boolean not null default false,
  origen text,
  hecho timestamptz,
  respuesta text
);
alter table privado.chio_agenda enable row level security;
alter table privado.chio_pendientes enable row level security;

insert into public.ajustes (clave, valor)
values ('externos_limpieza', '{"huesped": 140, "propietario": 120, "pisos": ["Pablo", "Emilio", "Belén", "Pedro"], "factura": false, "cobro": "WhatsApp cada mes · transferencia a BBVA"}'::jsonb)
on conflict (clave) do nothing;

create or replace function public._chio(p_k text)
returns equipo
language plpgsql security definer
set search_path to 'public'
as $fn$
declare r equipo;
begin
  r := _quien(p_k);
  if r.id <> 'chio' then raise exception 'solo_chio' using errcode = 'P0001'; end if;
  return r;
end $fn$;
revoke all on function public._chio(text) from public, anon, authenticated;

-- Solo Chio cambia quién hace un piso (Chio 08/12). Claude lo hace con privado.tarea_personas.
create or replace function public.rec_tarea_personas(p_k text, p_id bigint, p_personas text[], p_camas text[] default null::text[])
returns jsonb
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare yo equipo;
begin
  yo := _chio(p_k);
  return privado.tarea_personas(p_id, p_personas, coalesce(p_camas, '{}'::text[]), yo.nombre);
end $fn$;

-- PARA CLAUDE: dejarle algo a Chio en su panel.
--   select privado.para_chio('pago', 'Factura Lavandy noviembre', 'Llegó el 05/12, sin pagar', false, 312.40, date '2026-12-15');
--   select privado.para_chio('decision', 'El sábado 13 faltan 2 personas', '15 limpiezas y solo 4 personas', true);
--   tipos: pago · cobro · decision · aviso · info · email.   Urgente = además le suena en el móvil.
create or replace function privado.para_chio(p_tipo text, p_titulo text, p_detalle text default null, p_urgente boolean default false,
  p_importe numeric default null, p_vence date default null, p_piso text default null, p_origen text default 'Claude')
returns bigint
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare v bigint; t text := left(btrim(coalesce(p_titulo, '')), 120);
begin
  if t = '' then raise exception 'falta_titulo'; end if;
  select id into v from privado.chio_pendientes where hecho is null and tipo = p_tipo and titulo = t order by id limit 1;
  if v is not null then
    update privado.chio_pendientes
       set detalle = coalesce(nullif(btrim(coalesce(p_detalle, '')), ''), detalle), importe = coalesce(p_importe, importe),
           vence = coalesce(p_vence, vence), piso = coalesce(p_piso, piso), urgente = urgente or coalesce(p_urgente, false)
     where id = v;
    return v;
  end if;
  insert into privado.chio_pendientes (tipo, titulo, detalle, piso, importe, vence, urgente, origen)
  values (p_tipo, t, nullif(btrim(coalesce(p_detalle, '')), ''), p_piso, p_importe, p_vence, coalesce(p_urgente, false), p_origen)
  returning id into v;
  if coalesce(p_urgente, false) then
    begin perform privado.avisar('chio', '🔴 ' || t || ' · está en tu panel', true); exception when others then null; end;
  end if;
  return v;
end $fn$;

create or replace function privado.para_chio_cerrar(p_id bigint, p_nota text default null)
returns boolean
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
begin
  update privado.chio_pendientes set hecho = now(), respuesta = coalesce(respuesta, nullif(btrim(coalesce(p_nota, '')), ''), 'Resuelto')
   where id = p_id and hecho is null;
  return found;
end $fn$;

create or replace function public.chio_panel(p_k text)
returns jsonb
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare
  yo equipo; h date := _hoy(); v_carga jsonb := '{}'::jsonb; j_prev jsonb := '[]'::jsonb;
  j_ent jsonb; j_par jsonb; j_dias jsonb; j_rec jsonb; j_mant jsonb; j_res jsonb; j_comp jsonb; j_mail jsonb;
  j_pend jsonb; j_nch jsonb; j_claude jsonb; j_ag jsonb;
begin
  yo := _chio(p_k);
  begin v_carga := privado.carga_parejas(h, privado.ausentes_hoy(h)); exception when others then v_carga := '{}'::jsonb; end;
  begin select coalesce(jsonb_agg(to_jsonb(p)), '[]') into j_prev from privado.prevision_personal(15) p; exception when others then j_prev := '[]'::jsonb; end;

  -- Entradas de hoy
  select coalesce(jsonb_agg(jsonb_build_object(
      'piso', t.apartamento, 'hora', nullif(left(coalesce(t.hora_entrada, ''), 5), ''),
      'listo', (t.activado is not null or (t.tipo = 'salida-entrada' and t.fin is not null)),
      'falta', case when t.tipo = 'salida-entrada' and t.fin is null then case when t.inicio is not null then 'limpiando' else 'sin limpiar' end
                    when t.tipo = 'activar' and t.activado is null then 'sin activar' end,
      'llegado', exists (select 1 from rec_llegadas l where l.apartamento = t.apartamento and l.fecha = h))
      order by nullif(left(coalesce(t.hora_entrada, ''), 5), '') nulls last, t.apartamento), '[]')
    into j_ent
    from tareas_limpieza t
   where t.fecha = h and t.tipo in ('activar', 'salida-entrada') and t.origen is distinct from 'prueba';

  -- Salidas de hoy: quién limpia qué
  select coalesce(jsonb_agg(z.g order by (z.g->>'quedan')::int desc, z.g->>'nombres'), '[]') into j_par
  from (
    select jsonb_build_object(
      'nombres', coalesce((select string_agg(e.nombre, ' y ' order by e.nombre) from equipo e where e.id = any(k.pers)), 'Sin asignar'),
      'sin_nadie', cardinality(k.pers) = 0,
      'termina', (select q->>'fin_estimado' from jsonb_array_elements(coalesce(v_carga->'equipos', '[]'::jsonb)) q
                   where jsonb_array_length(q->'personas') > 0 and array(select jsonb_array_elements_text(q->'personas')) <@ k.pers limit 1),
      'hechos', count(*) filter (where t.fin is not null), 'total', count(*), 'quedan', count(*) filter (where t.fin is null),
      'pisos', jsonb_agg(jsonb_build_object('piso', t.apartamento,
                 'estado', case when t.fin is not null then 'hecho' when t.inicio is not null then 'ahora' else 'falta' end,
                 'entra', t.tipo = 'salida-entrada', 'sale', nullif(left(coalesce(t.hora_salida, ''), 5), ''))
                 order by (t.fin is null), t.fin, (t.inicio is null), t.apartamento)) g
    from tareas_limpieza t
    cross join lateral (select array(select x from unnest(coalesce(t.personas, '{}'::text[])) x order by x) pers) k
    where t.fecha = h and t.tipo in ('salida', 'salida-entrada', 'obra') and t.origen is distinct from 'prueba'
    group by k.pers) z;

  -- Próximos 14 días
  select coalesce(jsonb_agg(jsonb_build_object(
      'fecha', d.f, 'festivo', (select f.nombre from festivos f where f.fecha = d.f),
      'entradas', (select count(*) from tareas_limpieza t where t.fecha = d.f and t.tipo in ('activar', 'salida-entrada') and t.origen is distinct from 'prueba'),
      'salidas', (select count(*) from tareas_limpieza t where t.fecha = d.f and t.tipo in ('salida', 'salida-entrada') and t.origen is distinct from 'prueba'),
      'personas', p.personas, 'acaba', p.acaba, 'estado', p.estado, 'reparto', p.reparto,
      'no_llegan', coalesce(p.no_llegan, 0), 'sin_asignar', coalesce(p.sin_asignar, 0),
      'decisiones', (select count(*) from privado.chio_pendientes c where c.hecho is null and c.vence = d.f),
      'rojo', (coalesce(p.estado, 'bien') <> 'bien' or coalesce(p.no_llegan, 0) > 0 or coalesce(p.sin_asignar, 0) > 0 or coalesce(p.acaba, '') > '18:00'
               or exists (select 1 from privado.chio_pendientes c where c.hecho is null and c.vence = d.f))
      ) order by d.f), '[]')
    into j_dias
    from (select (h + i) f from generate_series(1, 14) i) d
    left join jsonb_to_recordset(j_prev) as p(fecha date, personas int, acaba text, estado text, reparto text, no_llegan int, sin_asignar int) on p.fecha = d.f;

  -- Recepción: solo lo que queda por hacer
  j_rec := jsonb_build_object(
    'por_activar', (select coalesce(jsonb_agg(jsonb_build_object('piso', t.apartamento, 'dia', t.fecha, 'hora', nullif(left(coalesce(t.hora_entrada, ''), 5), '')) order by t.fecha, t.apartamento), '[]')
                      from tareas_limpieza t where t.fecha in (h, h + 1) and t.tipo = 'activar' and t.activado is null and t.origen is distinct from 'prueba'),
    'agenda', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'dia', a.fecha, 'hora', a.hora, 'piso', a.apartamento, 'titulo', left(a.titulo, 90)) order by a.fecha, a.hora nulls last), '[]')
                 from privado.rec_agenda a where a.estado = 'pendiente' and a.fecha <= h + 2),
    'avisos', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'piso', a.apartamento, 'texto', left(a.texto, 140)) order by a.ts), '[]')
                 from privado.avisos a where a.atendido is null),
    'notas', (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'de', n.de, 'piso', n.apartamento, 'texto', left(n.texto, 160)) order by n.ts), '[]')
                from rec_notas n where n.hecho is null and n.para in ('Santi', 'Sete')),
    'hechas_hoy', (select count(*) from rec_llegadas l where l.fecha = h)
                + (select count(*) from tareas_limpieza t where t.fecha = h and t.tipo = 'activar' and t.activado is not null and t.origen is distinct from 'prueba'),
    'manana', jsonb_build_object(
       'entradas', (select count(*) from tareas_limpieza t where t.fecha = h + 1 and t.tipo in ('activar', 'salida-entrada') and t.origen is distinct from 'prueba'),
       'salidas', (select count(*) from tareas_limpieza t where t.fecha = h + 1 and t.tipo in ('salida', 'salida-entrada') and t.origen is distinct from 'prueba')));

  -- Mantenimiento
  j_mant := jsonb_build_object(
    'urgentes', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'piso', p.apartamento, 'texto', left(p.descripcion, 180),
                    'quien', (select e.nombre from equipo e where e.id = p.asignado), 'estado', p.estado,
                    'dias', h - (p.creado at time zone 'Europe/Madrid')::date) order by p.creado), '[]')
                   from partes p where p.urgente and p.estado <> 'terminado' and p.cerrado is null),
    'pendientes', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'piso', p.apartamento, 'texto', left(p.descripcion, 140),
                    'quien', (select e.nombre from equipo e where e.id = p.asignado), 'estado', p.estado,
                    'dias', h - (p.creado at time zone 'Europe/Madrid')::date) order by p.apartamento, p.creado), '[]')
                   from partes p where not coalesce(p.urgente, false) and p.estado <> 'terminado' and p.cerrado is null));

  -- Reservas (ICNEA): sin nombres, solo piso, fechas, canal e importe
  j_res := jsonb_build_object(
    'nuevas', (select coalesce(jsonb_agg(q.x), '[]') from (
                 select jsonb_build_object('piso', r.apartamento, 'entrada', r.entrada, 'salida', r.salida, 'noches', r.noches, 'canal', r.canal, 'total', r.total) x
                   from privado.icnea_reservas r
                  where r.desaparecida is null and r.fecha_reserva >= h - 2 and not coalesce(r.propietario, false)
                  order by r.visto_primero desc limit 40) q),
    'canceladas', (select coalesce(jsonb_agg(jsonb_build_object('piso', r.apartamento, 'entrada', r.entrada, 'salida', r.salida, 'canal', r.canal) order by r.desaparecida desc), '[]')
                     from privado.icnea_reservas r where r.desaparecida > now() - interval '3 days' and r.entrada >= h),
    'meses', (select coalesce(jsonb_agg(jsonb_build_object('mes', m.mes, 'reservas', m.n, 'noches', m.noches, 'total', m.total) order by m.mes), '[]')
                from (select to_char(r.entrada, 'YYYY-MM') mes, count(*) n, sum(r.noches) noches, round(sum(r.total)) total
                        from privado.icnea_reservas r
                       where r.desaparecida is null and not coalesce(r.propietario, false) and r.estado in ('confirmed', 'pre_paid')
                         and r.entrada >= date_trunc('month', h)::date and r.entrada < (date_trunc('month', h) + interval '3 months')::date
                       group by 1) m));

  select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'texto', left(m.texto, 120), 'dias', h - (m.creado at time zone 'Europe/Madrid')::date) order by m.creado), '[]')
    into j_comp from material m where m.comprado is null;

  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'cat', c.categoria, 'piso', c.piso, 'asunto', left(coalesce(c.asunto, ''), 90), 'ts', c.ts) order by c.ts desc), '[]')
    into j_mail
    from (select * from privado.correo_mensajes x where x.atendido is null and x.retirado is null and x.borrado is null order by x.ts desc limit 80) c;

  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'tipo', c.tipo, 'titulo', c.titulo, 'detalle', c.detalle, 'piso', c.piso,
           'importe', c.importe, 'vence', c.vence, 'urgente', c.urgente, 'creado', c.creado) order by c.urgente desc, c.vence nulls last, c.creado), '[]')
    into j_pend from privado.chio_pendientes c where c.hecho is null;

  select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'de', n.de, 'piso', n.apartamento, 'texto', left(n.texto, 300), 'ts', n.ts) order by n.ts), '[]')
    into j_nch from rec_notas n where n.para = 'Chio' and n.hecho is null;

  select coalesce(jsonb_agg(q.x), '[]') into j_claude from (
    select jsonb_build_object('id', n.id, 'ts', n.ts, 'texto', left(n.texto, 400), 'hecho', n.hecho is not null, 'respuesta', left(n.respuesta, 400)) x
      from rec_notas n where n.de = 'Chio' and n.para = 'Claude' and (n.hecho is null or n.ts > now() - interval '3 days')
     order by n.ts desc limit 20) q;

  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'fecha', a.fecha, 'hora', a.hora, 'texto', a.texto, 'hecho', a.hecho is not null)
           order by (a.hecho is not null), a.fecha nulls last, a.hora nulls last, a.id), '[]')
    into j_ag from privado.chio_agenda a where a.hecho is null or a.hecho > now() - interval '18 hours';

  return jsonb_build_object(
    'ahora', to_char(now() at time zone 'Europe/Madrid', 'HH24:MI'), 'fecha', h,
    'gente', (select coalesce(jsonb_object_agg(e.id, e.nombre), '{}') from equipo e),
    'entradas', j_ent, 'parejas', j_par,
    'repartir', coalesce((v_carga->>'repartir')::boolean, false),
    'otro_dia', coalesce(v_carga->'para_otro_dia', '[]'::jsonb),
    'dias', j_dias, 'recepcion', j_rec, 'mant', j_mant, 'reservas', j_res, 'compra', j_comp,
    'emails', j_mail, 'pendientes', j_pend, 'notas_chio', j_nch, 'claude', j_claude, 'agenda', j_ag);
end $fn$;

create or replace function public.chio_admin(p_k text, p_apartamento text default null)
returns jsonb
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare
  yo equipo; h date := _hoy(); ext jsonb; v_pisos text[]; v_h numeric; v_p numeric;
  m0 date := (date_trunc('month', _hoy()) - interval '6 months')::date; m1 date := (date_trunc('month', _hoy()) + interval '4 months')::date;
begin
  yo := _chio(p_k);
  select valor into ext from ajustes where clave = 'externos_limpieza';
  ext := coalesce(ext, '{}'::jsonb);
  v_pisos := array(select jsonb_array_elements_text(coalesce(ext->'pisos', '[]'::jsonb)));
  v_h := coalesce((ext->>'huesped')::numeric, 140); v_p := coalesce((ext->>'propietario')::numeric, 120);

  if p_apartamento is null then
    return jsonb_build_object(
      'mes_actual', to_char(h, 'YYYY-MM'),
      'pisos', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'edificio', a.edificio, 'externo', a.id = any(v_pisos)) order by a.id = any(v_pisos), a.id), '[]')
                  from apartamentos a where a.id <> 'Casa Chio'),
      'meses', (select coalesce(jsonb_agg(jsonb_build_object('mes', x.mes, 'reservas', x.n, 'noches', x.noches, 'total', x.total, 'comision', x.com, 'limpieza', x.ext) order by x.mes desc), '[]')
                  from (select to_char(r.entrada, 'YYYY-MM') mes, count(*) n, sum(r.noches) noches, round(sum(r.total), 2) total, round(sum(r.comision), 2) com, round(sum(r.extras), 2) ext
                          from privado.icnea_reservas r
                         where r.desaparecida is null and not coalesce(r.propietario, false) and r.estado in ('confirmed', 'pre_paid')
                           and r.entrada >= (date_trunc('month', h) - interval '3 months')::date and r.entrada < (date_trunc('month', h) + interval '3 months')::date
                         group by 1) x),
      'externos', jsonb_build_object(
        'huesped', v_h, 'propietario', v_p, 'cobro', ext->>'cobro',
        'meses', (select coalesce(jsonb_agg(jsonb_build_object('mes', x.mes, 'piso', x.apartamento, 'huesped', x.nh, 'propietario', x.np, 'por_hacer', x.pend,
                           'importe', x.nh * v_h + x.np * v_p) order by x.mes desc, x.apartamento), '[]')
                    from (select to_char(t.fecha, 'YYYY-MM') mes, t.apartamento,
                                 count(*) filter (where t.fin is not null and coalesce(t.nota, '') !~* 'propietari') nh,
                                 count(*) filter (where t.fin is not null and coalesce(t.nota, '') ~* 'propietari') np,
                                 count(*) filter (where t.fin is null) pend
                            from tareas_limpieza t
                           where t.apartamento = any(v_pisos) and t.tipo in ('salida', 'salida-entrada') and t.origen is distinct from 'prueba'
                             and t.fecha >= (date_trunc('month', h) - interval '2 months')::date and t.fecha < (date_trunc('month', h) + interval '2 months')::date
                           group by 1, 2) x)));
  end if;

  if not exists (select 1 from apartamentos a where a.id = p_apartamento) then return jsonb_build_object('error', 'no_existe'); end if;

  return jsonb_build_object(
    'piso', p_apartamento, 'externo', p_apartamento = any(v_pisos), 'mes_actual', to_char(h, 'YYYY-MM'),
    'meses', (
      select coalesce(jsonb_agg(z.m order by z.m->>'mes' desc), '[]') from (
        select jsonb_build_object(
          'mes', mm.mes,
          'reservas', coalesce(r.n, 0), 'noches', coalesce(r.noches, 0), 'total', coalesce(r.total, 0), 'alojamiento', coalesce(r.imp, 0),
          'limpieza', coalesce(r.ext, 0), 'comision', coalesce(r.com, 0), 'pagado', coalesce(r.pre, 0), 'del_propietario', coalesce(r.nprop, 0),
          'detalle', coalesce(r.det, '[]'::jsonb),
          'mantenimiento', coalesce(mt.total, 0), 'mant_trabajos', coalesce(mt.trabajos, 0),
          'reposiciones', coalesce(rp.total, 0), 'repos_n', coalesce(rp.n, 0), 'repos_sin_precio', coalesce(rp.sinp, 0),
          'limpiezas', coalesce(lp.n, 0),
          'ext_huesped', coalesce(lp.nh, 0), 'ext_propietario', coalesce(lp.np, 0), 'ext_importe', coalesce(lp.nh, 0) * v_h + coalesce(lp.np, 0) * v_p) m
        from (select to_char(d, 'YYYY-MM') mes from generate_series(m0::timestamp, (m1 - 1)::timestamp, interval '1 month') d) mm
        left join lateral (
          select count(*) filter (where not coalesce(x.propietario, false)) n, count(*) filter (where coalesce(x.propietario, false)) nprop,
                 sum(x.noches) filter (where not coalesce(x.propietario, false)) noches,
                 round(sum(x.total) filter (where not coalesce(x.propietario, false)), 2) total,
                 round(sum(x.importe_noches) filter (where not coalesce(x.propietario, false)), 2) imp,
                 round(sum(x.extras) filter (where not coalesce(x.propietario, false)), 2) ext,
                 round(sum(x.comision) filter (where not coalesce(x.propietario, false)), 2) com,
                 round(sum(x.prepago) filter (where not coalesce(x.propietario, false)), 2) pre,
                 jsonb_agg(jsonb_build_object('entrada', x.entrada, 'salida', x.salida, 'noches', x.noches, 'canal', x.canal, 'total', x.total,
                           'comision', x.comision, 'limpieza', x.extras, 'pagado', x.prepago, 'propietario', coalesce(x.propietario, false)) order by x.entrada) det
            from privado.icnea_reservas x
           where x.apartamento = p_apartamento and x.desaparecida is null and x.estado in ('confirmed', 'pre_paid') and to_char(x.entrada, 'YYYY-MM') = mm.mes) r on true
        left join lateral (select sum(v.total) total, sum(v.trabajos) trabajos from privado.mantenimiento_por_mes v where v.apartamento = p_apartamento and v.mes::text = mm.mes) mt on true
        left join lateral (select round(sum(coalesce(q.precio, 0)), 2) total, count(*) n, count(*) filter (where q.falta_precio is not null or q.duda is not null) sinp
                             from reposiciones q where q.apartamento = p_apartamento and to_char(q.creado at time zone 'Europe/Madrid', 'YYYY-MM') = mm.mes) rp on true
        left join lateral (select count(*) n, count(*) filter (where coalesce(t.nota, '') !~* 'propietari') nh, count(*) filter (where coalesce(t.nota, '') ~* 'propietari') np
                             from tareas_limpieza t
                            where t.apartamento = p_apartamento and t.tipo in ('salida', 'salida-entrada') and t.fin is not null and t.origen is distinct from 'prueba'
                              and to_char(t.fecha, 'YYYY-MM') = mm.mes) lp on true
        where mm.mes = to_char(h, 'YYYY-MM') or coalesce(r.n, 0) + coalesce(r.nprop, 0) + coalesce(mt.trabajos, 0) + coalesce(rp.n, 0) + coalesce(lp.n, 0) > 0) z));
end $fn$;

create or replace function public.chio_hacer(p_k text, p_que text, p jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare
  yo equipo; v_id bigint := nullif(p->>'id', '')::bigint; v_txt text := nullif(btrim(coalesce(p->>'texto', '')), '');
  r privado.chio_pendientes; v_resp text; v_n int;
begin
  yo := _chio(p_k);
  if p_que = 'agenda_nueva' then
    if v_txt is null then return jsonb_build_object('ok', false, 'motivo', 'vacio'); end if;
    insert into privado.chio_agenda (fecha, hora, texto)
    values (nullif(p->>'fecha', '')::date, nullif(left(coalesce(p->>'hora', ''), 5), ''), left(v_txt, 300)) returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id);

  elsif p_que = 'agenda_hecha' then
    update privado.chio_agenda set hecho = case when coalesce((p->>'si')::boolean, true) then now() end where id = v_id;
    return jsonb_build_object('ok', found);

  elsif p_que = 'decir' then              -- una tarea, un aviso o una decisión para Claude
    if v_txt is null then return jsonb_build_object('ok', false, 'motivo', 'vacio'); end if;
    insert into rec_notas (de, para, texto, importante, tipo) values ('Chio', 'Claude', '👑 CHIO (desde su panel): ' || left(v_txt, 1200), true, 'aviso') returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id);

  elsif p_que = 'pendiente' then          -- contestar o dar por hecho algo que le dejó Claude
    select * into r from privado.chio_pendientes where id = v_id;
    if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
    if r.hecho is not null then return jsonb_build_object('ok', true, 'ya', true); end if;
    v_resp := concat_ws(' · ', case p->>'accion' when 'si' then 'Sí' when 'no' then 'No' when 'hecho' then 'Hecho' when 'visto' then 'Visto' end, v_txt);
    if coalesce(v_resp, '') = '' then v_resp := 'Visto'; end if;
    update privado.chio_pendientes set hecho = now(), respuesta = v_resp where id = v_id;
    if r.tipo <> 'info' or v_txt is not null then
      insert into rec_notas (de, para, apartamento, texto, importante, tipo)
      values ('Chio', 'Claude', r.piso, '👑 CHIO contesta a «' || r.titulo || '» (' || r.tipo || '): ' || v_resp, true, 'aviso');
    end if;
    return jsonb_build_object('ok', true);

  elsif p_que = 'nota_hecha' then         -- nota que alguien de Recepción le dejó a ella
    update rec_notas set hecho = now(), hecho_por = 'Chio', respuesta = coalesce(v_txt, respuesta)
     where id = v_id and para = 'Chio' and hecho is null;
    return jsonb_build_object('ok', found);

  elsif p_que = 'email_visto' then
    update privado.correo_mensajes set atendido = now(), atendido_por = 'Chio' where id = v_id and atendido is null;
    return jsonb_build_object('ok', found);

  elsif p_que = 'email_claude' then
    if not exists (select 1 from privado.correo_mensajes c where c.id = v_id) then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
    insert into rec_notas (de, para, texto, importante, tipo)
    values ('Chio', 'Claude', '👑 CHIO pide que te ocupes tú del correo nº ' || v_id || ' (select * from privado.correo_mensajes where id = ' || v_id || ')' || coalesce(': ' || v_txt, '.'), true, 'aviso');
    return jsonb_build_object('ok', true);
  end if;
  raise exception 'no_se_que' using errcode = 'P0001';
end $fn$;

grant execute on function public.chio_panel(text), public.chio_admin(text, text), public.chio_hacer(text, text, jsonb) to anon, authenticated, service_role;
