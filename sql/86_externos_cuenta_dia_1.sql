-- 86 · Pisos externos: la cuenta de limpiezas que se manda el día 1 de cada mes (09/12/2026)
-- Pedido de Chio: guardar el teléfono de cada propietario y, el día 1, escribirles con las reservas
-- del mes, lo que vale cada una (propietario / huéspedes), el total, la cuenta de BBVA, el concepto
-- y que manden una captura del ingreso. Un propietario puede llevar dos pisos: salen por separado.
-- Aquí NO hay teléfonos ni nombres: los datos se cargan aparte, solo en la base.
-- El mensaje lo PREPARA la base; lo ENVÍA Claude recepción por WhatsApp. Nada se envía desde aquí.

create table if not exists privado.externos_propietarios (
  id text primary key,
  nombre text not null,
  telefono text,
  pisos text[] not null,
  concepto text not null,
  nota text,
  subida_avisada boolean not null default false,
  activo boolean not null default true,
  creado timestamptz not null default now()
);
comment on table privado.externos_propietarios is 'A quién se le manda cada mes la cuenta de limpiezas de los pisos externos. Datos personales: solo aquí, nunca en el repositorio ni en registros.';

create table if not exists privado.externos_cuentas (
  id bigint generated always as identity primary key,
  mes text not null check (mes ~ '^\d{4}-\d{2}$'),
  propietario text not null references privado.externos_propietarios(id),
  reservas int not null,
  total numeric not null,
  lineas jsonb not null,
  texto text not null,
  con_aviso boolean not null default false,
  creado timestamptz not null default now(),
  avisado timestamptz,
  enviado timestamptz,
  enviado_por text,
  cobrado timestamptz,
  pendiente bigint,
  unique (mes, propietario)
);
comment on table privado.externos_cuentas is 'La cuenta mensual de cada propietario externo: texto del WhatsApp, cuándo se envió y cuándo se cobró.';

alter table privado.externos_propietarios enable row level security;
alter table privado.externos_cuentas enable row level security;
revoke all on privado.externos_propietarios, privado.externos_cuentas from anon, authenticated;

create or replace function privado.eur0(p numeric) returns text language sql immutable as
$f$ select case when p = trunc(p) then trunc(p)::text else replace(round(p, 2)::text, '.', ',') end || ' €' $f$;

-- La cuenta de un propietario en un mes: líneas, total y el texto del mensaje. No guarda nada.
create or replace function privado.externos_cuenta(p_propietario text, p_mes text)
returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare
  pr privado.externos_propietarios; ext jsonb; d0 date; d1 date; v_desde date; v_h numeric; v_p numeric; v_a numeric; v_cta text;
  ms text[] := array['enero','febrero','marzo','abril','mayo','junio','julio','agosto','septiembre','octubre','noviembre','diciembre'];
  l jsonb; tot numeric; n int; pend int; t text; varios boolean; aviso boolean; ps text; x record; sub numeric; k int;
begin
  select * into pr from privado.externos_propietarios where id = p_propietario;
  if not found then raise exception 'no_existe'; end if;
  if p_mes !~ '^\d{4}-\d{2}$' then raise exception 'mes_no_valido'; end if;
  d0 := (p_mes || '-01')::date; d1 := (d0 + interval '1 month')::date;
  select valor into ext from ajustes where clave = 'externos_limpieza'; ext := coalesce(ext, '{}'::jsonb);
  v_h := coalesce((ext->>'huesped')::numeric, 140); v_p := coalesce((ext->>'propietario')::numeric, 120);
  v_a := coalesce((ext->>'anterior')::numeric, 100); v_desde := coalesce((ext->>'desde')::date, date '2026-12-01');
  v_cta := nullif(btrim(coalesce(ext->>'cuenta', '')), '');

  select coalesce(jsonb_agg(jsonb_build_object('piso', q.apartamento, 'fecha', q.fecha, 'propietario', q.prop, 'importe', q.imp) order by q.ord, q.fecha, q.id), '[]'),
         coalesce(sum(q.imp), 0), count(*)
    into l, tot, n
    from (select t.id, t.apartamento, t.fecha, coalesce(t.nota, '') ~* 'propietari' prop,
                 case when t.fecha < v_desde then v_a when coalesce(t.nota, '') ~* 'propietari' then v_p else v_h end imp,
                 array_position(pr.pisos, t.apartamento) ord
            from tareas_limpieza t
           where t.apartamento = any(pr.pisos) and t.tipo in ('salida', 'salida-entrada') and t.origen is distinct from 'prueba'
             and t.fin is not null and t.fecha >= d0 and t.fecha < d1) q;
  select count(*) into pend from tareas_limpieza t
   where t.apartamento = any(pr.pisos) and t.tipo in ('salida', 'salida-entrada') and t.origen is distinct from 'prueba'
     and t.fin is null and t.fecha >= d0 and t.fecha < d1;

  varios := coalesce(array_length(pr.pisos, 1), 0) > 1;
  aviso := not pr.subida_avisada and exists (select 1 from jsonb_array_elements(l) e where (e->>'fecha')::date >= v_desde);

  t := 'Hola, ' || pr.nombre || ' 👋 Te pasamos la cuenta de las limpiezas de ' || ms[extract(month from d0)::int] || ':' || E'\n';
  foreach ps in array pr.pisos loop
    select count(*), coalesce(sum((e->>'importe')::numeric), 0) into k, sub from jsonb_array_elements(l) e where e->>'piso' = ps;
    if varios then
      t := t || E'\n🏠 ' || ps || ' · ' || case when k = 0 then 'sin reservas este mes' when k = 1 then '1 reserva' else k || ' reservas' end || E'\n';
    else
      t := t || E'\n' || case when k = 1 then '1 reserva' else k || ' reservas' end || E':\n';
    end if;
    for x in select (e->>'fecha')::date f, (e->>'propietario')::boolean pp, (e->>'importe')::numeric imp
               from jsonb_array_elements(l) e where e->>'piso' = ps order by 1 loop
      t := t || '· ' || to_char(x.f, 'DD/MM') || ' · ' || case when x.pp then 'propietario' else 'huéspedes' end || ' · ' || privado.eur0(x.imp) || E'\n';
    end loop;
    if varios and k > 0 then t := t || 'Total ' || ps || ': ' || privado.eur0(sub) || E'\n'; end if;
  end loop;
  t := t || E'\n*Total a ingresar: ' || privado.eur0(tot) || E'*\n';
  if aviso then
    t := t || E'\nDesde el ' || extract(day from v_desde)::int || ' de ' || ms[extract(month from v_desde)::int] || ' el servicio de limpieza es de ' || privado.eur0(v_h)
           || E'. Ha subido todo y ahora tenemos muchos más gastos; gracias por entenderlo.\n';
  end if;
  t := t || E'\nCuenta de BBVA: ' || coalesce(v_cta, '[FALTA LA CUENTA DE BBVA]') || E'\nConcepto: ' || pr.concepto
         || E'\nCuando hagas el ingreso, mándanos una captura de pantalla y lo damos por pagado. ¡Gracias!';

  return jsonb_build_object('propietario', pr.id, 'mes', p_mes, 'reservas', n, 'total', tot, 'por_hacer', pend, 'lineas', l,
                            'con_aviso', aviso, 'falta_cuenta', v_cta is null, 'texto', t);
end $f$;

-- Día 1: deja preparada la cuenta del mes anterior de cada propietario, la apunta en el panel de Chio
-- como «pendiente de cobro» y avisa a Claude recepción para que la envíe. Se puede repetir: lo ya enviado no se toca.
create or replace function privado.externos_cuentas_preparar(p_mes text default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare
  m text := coalesce(p_mes, to_char((_hoy() - interval '1 month'), 'YYYY-MM')); pr privado.externos_propietarios; c jsonb; v_id bigint; v_pend bigint;
  hechas int := 0; faltan int := 0; sin_cta boolean := false; nm text;
  ms text[] := array['enero','febrero','marzo','abril','mayo','junio','julio','agosto','septiembre','octubre','noviembre','diciembre'];
begin
  if m !~ '^\d{4}-\d{2}$' then raise exception 'mes_no_valido'; end if;
  nm := ms[substring(m from 6 for 2)::int];
  for pr in select * from privado.externos_propietarios where activo order by id loop
    c := privado.externos_cuenta(pr.id, m);
    faltan := faltan + (c->>'por_hacer')::int;
    if (c->>'reservas')::int = 0 then continue; end if;
    v_id := null;
    insert into privado.externos_cuentas (mes, propietario, reservas, total, lineas, texto, con_aviso)
    values (m, pr.id, (c->>'reservas')::int, (c->>'total')::numeric, c->'lineas', c->>'texto', (c->>'con_aviso')::boolean)
    on conflict (mes, propietario) do update
       set reservas = excluded.reservas, total = excluded.total, lineas = excluded.lineas, texto = excluded.texto, con_aviso = excluded.con_aviso
     where privado.externos_cuentas.enviado is null
    returning id, pendiente into v_id, v_pend;
    if v_id is null then continue; end if;
    sin_cta := sin_cta or (c->>'falta_cuenta')::boolean;
    if v_pend is null or exists (select 1 from privado.chio_pendientes p where p.id = v_pend and p.hecho is null) then
      v_pend := privado.para_chio('cobro', 'Limpiezas de ' || nm || ' · ' || pr.nombre,
                  array_to_string(pr.pisos, ' y ') || ' · ' || case when (c->>'reservas')::int = 1 then '1 reserva' else (c->>'reservas') || ' reservas' end
                  || ' · por transferencia a BBVA, sin factura', false, (c->>'total')::numeric, null, null, 'Sistema');
      update privado.externos_cuentas set pendiente = v_pend where id = v_id;
    end if;
    hechas := hechas + 1;
  end loop;
  if hechas > 0 and not exists (select 1 from privado.externos_cuentas where mes = m and avisado is not null) then
    insert into rec_notas (de, para, texto, importante, tipo)
    values ('sistema', 'Claude', '📤 DÍA 1 · CUENTAS DE LIMPIEZA DE LOS PISOS EXTERNOS (' || nm || '): hay ' || hechas
      || ' por enviar por WhatsApp. Míralas: select * from privado.externos_por_enviar; — manda a cada teléfono su texto TAL CUAL y márcala: select privado.externos_cuenta_enviada(id); '
      || 'Cuando llegue la captura del ingreso: select privado.externos_cuenta_cobrada(id); Regla R-09.12-EXTERNOS-CUENTA-DIA-1.'
      || case when faltan > 0 then ' OJO: ' || faltan || ' limpiezas de ese mes siguen sin marcar como terminadas y NO están en la cuenta: compruébalas antes de enviar; si se hicieron, ciérralas y repite select privado.externos_cuentas_preparar(''' || m || ''');' else '' end
      || case when sin_cta then ' FALTA la cuenta de BBVA en el texto: no envíes hasta tenerla (pídesela a Chio en su panel).' else '' end,
      true, 'aviso');
    update privado.externos_cuentas set avisado = now() where mes = m;
  end if;
  return jsonb_build_object('mes', m, 'cuentas', hechas, 'limpiezas_sin_terminar', faltan, 'falta_cuenta', sin_cta);
end $f$;

create or replace view privado.externos_por_enviar with (security_invoker = true) as
  select c.id, c.mes, p.nombre, p.telefono, c.reservas, c.total, c.texto, (c.texto not like '%[FALTA %') as lista
    from privado.externos_cuentas c join privado.externos_propietarios p on p.id = c.propietario
   where c.enviado is null order by c.mes, p.id;
revoke all on privado.externos_por_enviar from anon, authenticated;

create or replace function privado.externos_cuenta_enviada(p_id bigint, p_por text default 'Claude')
returns boolean language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare r privado.externos_cuentas;
begin
  update privado.externos_cuentas set enviado = now(), enviado_por = p_por
   where id = p_id and enviado is null and texto not like '%[FALTA %' returning * into r;
  if not found then return false; end if;
  if r.con_aviso then update privado.externos_propietarios set subida_avisada = true where id = r.propietario; end if;
  update ajustes set valor = valor || jsonb_build_object('subida_avisada', not exists (select 1 from privado.externos_propietarios where activo and not subida_avisada))
   where clave = 'externos_limpieza';
  return true;
end $f$;

create or replace function privado.externos_cuenta_cobrada(p_id bigint, p_nota text default null)
returns boolean language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare r privado.externos_cuentas;
begin
  update privado.externos_cuentas set cobrado = now() where id = p_id and cobrado is null returning * into r;
  if not found then return false; end if;
  if r.pendiente is not null then perform privado.para_chio_cerrar(r.pendiente, coalesce(p_nota, 'Cobrado · captura recibida')); end if;
  return true;
end $f$;

revoke all on function privado.externos_cuenta(text, text) from public, anon, authenticated;
revoke all on function privado.externos_cuentas_preparar(text) from public, anon, authenticated;
revoke all on function privado.externos_cuenta_enviada(bigint, text) from public, anon, authenticated;
revoke all on function privado.externos_cuenta_cobrada(bigint, text) from public, anon, authenticated;
grant execute on function privado.externos_cuenta(text, text), privado.externos_cuentas_preparar(text),
                         privado.externos_cuenta_enviada(bigint, text), privado.externos_cuenta_cobrada(bigint, text) to service_role;

-- Reloj: el día 1 de cada mes a las 09:00 de Madrid en invierno (10:00 en verano).
select cron.unschedule(jobid) from cron.job where jobname = 'externos-cuentas-dia-1';
select cron.schedule('externos-cuentas-dia-1', '0 8 1 * *', $c$select privado.externos_cuentas_preparar()$c$);
