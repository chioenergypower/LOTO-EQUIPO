-- 27 · Partes urgentes y apartado «🔧 Mantenimiento» en la app de limpieza (solo el técnico: jose_luis).
-- APLICADO el 06/12/2026 con el OK de Chio («1 sí… pasa ya la aplicación de limpieza a real»). Migración partes_urgentes_mantenimiento_20261206.
-- Regla: privado.reglas_proyecto, claves R-06.12-PARTES-URGENTES-FLUJO y R-06.12-PARTES-URGENTES-Y-VIGILAR-APPS.
--
-- Qué hace (todo detrás del interruptor ajustes.partes_urgentes_activo; con 'false' nada cambia):
--   · Al crear un parte, si la descripción encaja (electrodoméstico que no funciona, hay que comprar o pedir algo, no se puede entrar,
--     agua o luz; agua caliente o calefacción solo con clientes dentro o que entran hoy o mañana), se marca urgente y se anota el motivo.
--     El wifi no es urgente por sí solo.
--   · Cuando un parte pasa a urgente: aviso en la app al técnico y a recepción, y se guarda la hora en privado.partes_avisos.
--   · mant_partes / mant_responder: lista de partes abiertos y botones «Voy», «Arreglado», «Hay que comprar algo», «No puedo ahora».
--   · privado.partes_urgentes_reloj (cada minuto): a los 15 min sin «Voy» ni «No puedo», aviso «sin respuesta» a recepción.
--   · Vistas para Claude recepción: privado.partes_urgentes_abiertos y privado.partes_urgentes_sin_respuesta.
-- Sin datos de huéspedes: solo piso, avería, fechas y si el piso está ocupado o entra alguien.

create table if not exists privado.partes_avisos (
  id bigint generated always as identity primary key,
  ts timestamptz not null default now(),
  parte_id bigint not null references public.partes(id) on delete cascade,
  tipo text not null check (tipo in ('aviso','voy','no_puedo','sin_respuesta','compra','arreglado')),
  persona text,
  detalle jsonb not null default '{}'::jsonb
);
create index if not exists partes_avisos_parte on privado.partes_avisos (parte_id, tipo);
alter table privado.partes_avisos enable row level security;
revoke all on privado.partes_avisos from public, anon, authenticated;

insert into public.ajustes(clave, valor) values
  ('partes_urgentes_activo', 'false'::jsonb), ('partes_urgentes_tecnico', '"jose_luis"'::jsonb), ('partes_urgentes_min', '15'::jsonb)
on conflict (clave) do nothing;

create or replace function privado.parte_motivo_urgente(p_apartamento text, p_descripcion text, p_fecha date default null)
returns text language plpgsql stable security definer set search_path to 'public' as $f$
declare
  d text := translate(lower(coalesce(p_descripcion, '')), 'áéíóúüàèìòù', 'aeiouuaeiou');
  h date := coalesce(p_fecha, public._hoy());
  m text;
  falla constant text := '(?:no funcionan?|no va\M|no van\M|no enciende|no se enciende|no arranca|no enfria|no congela|no calienta|no centrifuga|no desagua|no lava|no tira|averiad|estropead|\mrot[oa]s?\M|quemad|cambiar|sustituir|dejo de funcionar|deja de funcionar|ha muerto)';
begin
  m := substring(d from '(cerradura|cajetin|puerta[^.]{0,30}no abre|no abre[^.]{0,20}puerta|no se puede entrar|no pueden? entrar|sin llaves?|no hay llaves?|faltan? (?:las? )?llaves?|llaves? (?:olvidad|perdid|dentro|puesta|rota)|perdi\w* (?:las? )?llaves?)');
  if m is not null then return 'no se puede entrar (' || trim(m) || ')'; end if;
  m := substring(d from '(\mfugas?\M|pierde agua|gotea|gotera|inunda\w*|saltan? (?:la )?luz|luz (?:se )?salta|saltan? los plomos|sin luz|no hay luz|se va la luz|se ha ido la luz|diferencial)');
  if m is not null then return 'agua o luz (' || trim(m) || ')'; end if;
  m := substring(d from '\m(nevera|frigorifico|frigo|congelador|lavadora|secadora|termo|calentador|horno|vitroceramica|vitro|placa|microondas|lavavajillas)\M');
  if m is not null and d ~ falla then return 'electrodoméstico (' || m || ')'; end if;
  m := substring(d from '(sin agua caliente|no hay agua caliente|no sale agua caliente|no tiene agua caliente|sin calefaccion|no hay calefaccion)');
  if m is null and d ~ falla then m := substring(d from '\m(radiador|radiadores|calefaccion|calefactor|calefactores|estufa)\M'); end if;
  if m is not null and exists (select 1 from estancias s where s.apartamento = p_apartamento and s.llegada <= h + 1 and s.salida > h) then
    return 'sin agua caliente o calefacción con clientes (' || m || ')';
  end if;
  m := substring(d from '\m(comprar|compra|pedir|repuesto|repuestos|amazon|cambiar por otr[oa])\M');
  if m is not null then return 'hay que comprar o pedir (' || m || ')'; end if;
  return null;
end $f$;

create or replace function privado.partes_auto_urgente() returns trigger language plpgsql security definer set search_path to 'public' as $f$
declare m text;
begin
  if privado._aj('partes_urgentes_activo', 'false') <> 'true' then return new; end if;
  if coalesce(new.urgente, false) or new.estado = 'terminado' then return new; end if;
  m := privado.parte_motivo_urgente(new.apartamento, new.descripcion);
  if m is not null then
    new.urgente := true;
    new.notas := (case when jsonb_typeof(new.notas) = 'array' then new.notas else '[]'::jsonb end)
      || jsonb_build_object('ts', now(), 'por', 'sistema', 'texto', '🔴 Urgente automático: ' || m, 'auto_urgente', m);
  end if;
  return new;
end $f$;

create or replace function privado.partes_aviso_urgente() returns trigger language plpgsql security definer set search_path to 'public' as $f$
declare tec text; nom text; txt text;
begin
  if privado._aj('partes_urgentes_activo', 'false') <> 'true' then return new; end if;
  if not coalesce(new.urgente, false) or new.estado = 'terminado' then return new; end if;
  if tg_op = 'UPDATE' and coalesce(old.urgente, false) then return new; end if;
  if exists (select 1 from privado.partes_avisos a where a.parte_id = new.id and a.tipo = 'aviso') then return new; end if;
  tec := privado._aj('partes_urgentes_tecnico', 'jose_luis');
  select nombre into nom from equipo where id = tec and activo;
  if nom is null then return new; end if;
  insert into privado.partes_avisos(parte_id, tipo, persona) values (new.id, 'aviso', tec);
  txt := upper(coalesce(nullif(new.apartamento, ''), 'SIN PISO')) || ': 🔴 PARTE URGENTE (parte ' || new.id || '). ' || left(trim(new.descripcion), 300);
  if new.reporta is distinct from nom then
    insert into mensajes(de, para, apartamento, texto, urgente)
    values ('sistema', tec, new.apartamento, txt || ' · Abre «🔧 Mantenimiento» y pulsa «Voy» o «No puedo ahora».', true);
  end if;
  insert into mensajes(de, para, apartamento, texto, urgente)
  values ('sistema', 'recepcion', new.apartamento, txt || ' · Avisado ' || nom || ' en su app. Si en '
          || privado._aj('partes_urgentes_min', '15') || ' min no contesta, llega otro aviso.', true);
  return new;
end $f$;

drop trigger if exists trg_partes_auto_urgente on public.partes;
create trigger trg_partes_auto_urgente before insert on public.partes for each row execute function privado.partes_auto_urgente();
drop trigger if exists trg_partes_aviso_urgente on public.partes;
create trigger trg_partes_aviso_urgente after insert or update of urgente on public.partes for each row execute function privado.partes_aviso_urgente();

-- incidencia_v2: con el interruptor apagado hace exactamente lo de antes.
create or replace function public.incidencia_v2(p_k text, p_apartamento text, p_descripcion text, p_urgente boolean)
 returns bigint language plpgsql security definer set search_path to 'public' as $function$
declare yo equipo; obrero text; nid bigint; txt text; es_urg boolean; act boolean; tec text; tecn text;
begin
  yo := _quien(p_k);
  if length(trim(coalesce(p_descripcion, ''))) = 0 then raise exception 'falta_descripcion'; end if;
  select case when count(*) = 1 then min(id) end into obrero from equipo where rol = 'mantenimiento' and activo;
  insert into partes(apartamento, descripcion, urgente, reporta, asignado, estado)
  values (p_apartamento, left(trim(p_descripcion), 600), coalesce(p_urgente, false), yo.nombre, obrero,
          case when obrero is null then 'pendiente' else 'asignado' end)
  returning id into nid;
  act := privado._aj('partes_urgentes_activo', 'false') = 'true';
  select urgente into es_urg from partes where id = nid;
  if act and es_urg then
    -- Al técnico y a la bandeja de recepción los avisa el disparador de «partes». Aquí, como siempre: mantenimiento, Sete y Santi.
    tec := privado._aj('partes_urgentes_tecnico', 'jose_luis');
    select nombre into tecn from equipo where id = tec and activo;
    txt := upper(coalesce(nullif(p_apartamento,''),'SIN PISO')) || ': 🔴 AVERÍA URGENTE (parte ' || nid || '). ' || left(trim(p_descripcion), 400) || ' · Avisa: ' || yo.nombre;
    insert into mensajes(de, para, apartamento, texto, urgente)
    select 'sistema', e.id, p_apartamento, txt, true from equipo e where e.activo and (e.rol = 'mantenimiento' or e.id in ('sete','santi'));
    if yo.id is distinct from tec then
      insert into mensajes(de, para, apartamento, texto) values ('recepcion', yo.id, p_apartamento,
        'Aviso urgente recibido ✅. Ya hemos avisado a ' || coalesce(tecn, 'mantenimiento') || '. Enseguida te digo si va y a qué hora.');
    end if;
  elsif not act and coalesce(p_urgente, false) then
    txt := upper(coalesce(nullif(p_apartamento,''),'SIN PISO')) || ': 🔴 AVERÍA URGENTE (parte ' || nid || '). ' || left(trim(p_descripcion), 400) || ' · Avisa: ' || yo.nombre;
    -- a mantenimiento (José) y a recepción (Sete y Santi) y a la bandeja de Recepción/Claude
    insert into mensajes(de, para, apartamento, texto, urgente)
    select 'sistema', e.id, p_apartamento, txt, true from equipo e where e.activo and (e.rol = 'mantenimiento' or e.id in ('sete','santi'));
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', p_apartamento, txt || ' → CONFIRMAR con José si va y contestar a ' || yo.nombre, true);
    -- respuesta inmediata a quien avisa (no urgente: no tapa la pantalla)
    insert into mensajes(de, para, apartamento, texto) values ('recepcion', yo.id, p_apartamento,
      'Aviso urgente recibido ✅. Ya hemos avisado a José (mantenimiento). Enseguida te digo si va y a qué hora.');
  end if;
  return nid;
end $function$;

create or replace view privado.partes_urgentes_abiertos as
select p.id, p.apartamento as piso, p.descripcion, p.creado, round(extract(epoch from now() - p.creado) / 60) as abierto_min,
       p.estado, p.asignado, p.reporta, av.ts as avisado_app, p.avisado_whatsapp,
       rs.tipo as respuesta, rs.ts as respuesta_ts,
       exists (select 1 from privado.partes_avisos v where v.parte_id = p.id and v.tipo = 'sin_respuesta' and v.ts >= av.ts) as escalado,
       exists (select 1 from estancias s where s.apartamento = p.apartamento and s.llegada < public._hoy() and s.salida > public._hoy()) as ocupado,
       case when exists (select 1 from estancias s where s.apartamento = p.apartamento and s.llegada = public._hoy()) then 'hoy'
            when exists (select 1 from estancias s where s.apartamento = p.apartamento and s.llegada = public._hoy() + 1) then 'mañana' end as entra,
       (select string_agg(m.concepto, ' · ' order by m.id) from partes_materiales m where m.parte_id = p.id and m.concepto like '🛒%') as compra_pendiente
from partes p
left join lateral (select max(v.ts) as ts from privado.partes_avisos v where v.parte_id = p.id and v.tipo = 'aviso') av on true
left join lateral (select v.tipo, v.ts from privado.partes_avisos v where v.parte_id = p.id and v.tipo in ('voy','no_puedo') order by v.ts desc limit 1) rs on true
where p.urgente and p.estado <> 'terminado';

create or replace view privado.partes_urgentes_sin_respuesta as
select a.*, round(extract(epoch from now() - a.avisado_app) / 60) as minutos_sin_respuesta
from privado.partes_urgentes_abiertos a
where a.avisado_app is not null and a.respuesta is null
  and a.avisado_app < now() - make_interval(mins => privado._aj('partes_urgentes_min', '15')::int);
revoke all on privado.partes_urgentes_abiertos, privado.partes_urgentes_sin_respuesta from public, anon, authenticated;

create or replace function privado.partes_urgentes_reloj() returns integer language plpgsql security definer set search_path to 'public' as $f$
declare r record; c int := 0; tec text; nom text;
begin
  if privado._aj('partes_urgentes_activo', 'false') <> 'true' then return 0; end if;
  tec := privado._aj('partes_urgentes_tecnico', 'jose_luis');
  select nombre into nom from equipo where id = tec;
  for r in select * from privado.partes_urgentes_sin_respuesta s where not s.escalado loop
    insert into privado.partes_avisos(parte_id, tipo, persona) values (r.id, 'sin_respuesta', tec);
    insert into mensajes(de, para, apartamento, texto, urgente)
    values ('sistema', 'recepcion', r.piso, upper(coalesce(nullif(r.piso, ''), 'SIN PISO')) || ': ⏰ ' || r.minutos_sin_respuesta || ' min SIN RESPUESTA de '
            || coalesce(nom, tec) || ' al parte urgente ' || r.id || ' (' || left(r.descripcion, 150) || '). Hay que avisar a Chio.', true);
    c := c + 1;
  end loop;
  return c;
end $f$;

create or replace function public.mant_partes(p_k text) returns jsonb language plpgsql security definer set search_path to 'public' as $f$
declare yo equipo; h date := _hoy();
begin
  yo := _quien(p_k);
  if privado._aj('partes_urgentes_activo', 'false') <> 'true' or yo.id <> privado._aj('partes_urgentes_tecnico', 'jose_luis') then
    return jsonb_build_object('activo', false);
  end if;
  return jsonb_build_object('activo', true, 'hoy', h, 'ahora', now(),
    'apartamentos', (select coalesce(jsonb_agg(a.id order by a.id), '[]') from apartamentos a),
    'partes', coalesce((select jsonb_agg(x.j order by x.urg desc, x.creado) from (
      select p.urgente as urg, p.creado, jsonb_build_object(
        'id', p.id, 'apartamento', p.apartamento, 'descripcion', p.descripcion, 'urgente', p.urgente, 'creado', p.creado,
        'estado', p.estado, 'mio', p.asignado = yo.id, 'en_curso', coalesce(p.asignado = yo.id and p.estado = 'en_curso', false),
        'reporta', p.reporta, 'inicio', p.inicio,
        'nfotos', (select count(*) from partes_fotos f where f.parte_id = p.id),
        'ocupado', exists (select 1 from estancias s where s.apartamento = p.apartamento and s.llegada < h and s.salida > h),
        'entra', case when exists (select 1 from estancias s where s.apartamento = p.apartamento and s.llegada = h) then 'hoy'
                      when exists (select 1 from estancias s where s.apartamento = p.apartamento and s.llegada = h + 1) then 'mañana' end,
        'edificio', a.edificio, 'planta', a.planta, 'puerta', a.puerta,
        'compra', (select string_agg(m.concepto, ' · ' order by m.id) from partes_materiales m where m.parte_id = p.id and m.concepto like '🛒%'),
        'aviso', (select max(v.ts) from privado.partes_avisos v where v.parte_id = p.id and v.tipo = 'aviso'),
        'respuesta', (select v.tipo from privado.partes_avisos v where v.parte_id = p.id and v.tipo in ('voy','no_puedo') and v.persona = yo.id order by v.ts desc limit 1)
      ) as j
      from partes p left join apartamentos a on a.id = p.apartamento
      where p.estado <> 'terminado') x), '[]'));
end $f$;

create or replace function public.mant_responder(p_k text, p_id bigint, p_accion text, p_texto text default null) returns jsonb
language plpgsql security definer set search_path to 'public' as $f$
declare yo equipo; p partes; piso text; d text; tar numeric; arr jsonb; t text := nullif(left(trim(coalesce(p_texto, '')), 600), '');
begin
  yo := _quien(p_k);
  if privado._aj('partes_urgentes_activo', 'false') <> 'true' or yo.id <> privado._aj('partes_urgentes_tecnico', 'jose_luis') then raise exception 'no_permitido'; end if;
  select * into p from partes where id = p_id and estado <> 'terminado' for update;
  if not found then raise exception 'parte_no_existe'; end if;
  piso := upper(coalesce(nullif(p.apartamento, ''), 'SIN PISO'));
  d := left(trim(p.descripcion), 120);
  arr := case when jsonb_typeof(p.notas) = 'array' then p.notas else '[]'::jsonb end;
  -- Tarifa del técnico: ajuste partes_urgentes_tarifa; si no existe, la de limpieza (Chio, 06/12: como su limpieza).
  tar := coalesce(nullif(privado._aj('partes_urgentes_tarifa', ''), '')::numeric, (select (valor #>> '{}')::numeric from ajustes where clave = 'tarifa_limpieza'), 9);
  if p_accion = 'voy' then
    perform _parte_parar(q.id) from partes q where q.inicio is not null
      and ((q.id = p_id and q.asignado is distinct from yo.id) or (q.id <> p_id and q.asignado = yo.id));
    update partes q set asignado = yo.id, estado = 'en_curso', inicio = coalesce(case when q.asignado = yo.id then q.inicio end, now()),
           tarifa = case when coalesce(q.minutos, 0) = 0 then tar else coalesce(q.tarifa, tar) end
     where q.id = p_id;
    insert into privado.partes_avisos(parte_id, tipo, persona) values (p_id, 'voy', yo.id);
    insert into mensajes(de, para, apartamento, texto) values ('sistema', 'recepcion', p.apartamento, piso || ': 👍 ' || yo.nombre || ' va al parte ' || p_id || ' (' || d || ').');
  elsif p_accion = 'no_puedo' then
    if p.asignado = yo.id and p.estado = 'en_curso' then
      perform _parte_parar(p_id);
      update partes set estado = 'asignado' where id = p_id;
    end if;
    insert into privado.partes_avisos(parte_id, tipo, persona) values (p_id, 'no_puedo', yo.id);
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', p.apartamento,
      piso || ': ❌ ' || yo.nombre || ' NO puede ir ahora al parte ' || p_id || ' (' || d || ').' || case when p.urgente then ' Es urgente: hay que avisar a Chio.' else '' end, p.urgente);
  elsif p_accion = 'arreglado' then
    perform _parte_parar(p_id);
    update partes q set estado = 'terminado', cerrado = now(), asignado = yo.id, tarifa = coalesce(q.tarifa, tar),
           cargo_propietario = coalesce((select a.cobrar_mantenimiento from apartamentos a where a.id = q.apartamento), true),
           notas = arr || jsonb_build_object('ts', now(), 'por', yo.nombre, 'texto', 'Hecho: ' || coalesce(t, 'arreglado'))
     where q.id = p_id;
    perform _parte_recalc(p_id);
    insert into privado.partes_avisos(parte_id, tipo, persona) values (p_id, 'arreglado', yo.id);
    insert into mensajes(de, para, apartamento, texto) values ('sistema', 'recepcion', p.apartamento,
      piso || ': ✅ ' || yo.nombre || ' ha arreglado el parte ' || p_id || ' (' || d || ').' || coalesce(' Nota: ' || t, ''));
  elsif p_accion = 'comprar' then
    if t is null then raise exception 'falta_texto'; end if;
    insert into partes_materiales(parte_id, concepto, precio, por) values (p_id, '🛒 COMPRAR: ' || left(t, 300), 0, yo.nombre);
    perform _parte_recalc(p_id);
    update partes set notas = arr || jsonb_build_object('ts', now(), 'por', yo.nombre, 'texto', '🛒 Hay que comprar: ' || t) where id = p_id;
    insert into privado.partes_avisos(parte_id, tipo, persona, detalle) values (p_id, 'compra', yo.id, jsonb_build_object('texto', t));
    insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', p.apartamento,
      piso || ': 🛒 Hay que COMPRAR para el parte ' || p_id || ' (' || d || '): ' || t || ' · Lo pide ' || yo.nombre || '. La compra la hace Chio.', true);
  else
    raise exception 'accion_no_valida';
  end if;
  return jsonb_build_object('ok', true);
end $f$;

revoke all on function public.mant_partes(text), public.mant_responder(text, bigint, text, text) from public;
grant execute on function public.mant_partes(text), public.mant_responder(text, bigint, text, text) to anon, authenticated, service_role;
revoke all on function privado.parte_motivo_urgente(text, text, date), privado.partes_auto_urgente(), privado.partes_aviso_urgente(), privado.partes_urgentes_reloj() from public, anon, authenticated;

-- Encendido el 06/12/2026:
--   update ajustes set valor = 'true' where clave = 'partes_urgentes_activo';
--   select cron.schedule('partes-urgentes-reloj', '* * * * *', 'select privado.partes_urgentes_reloj();');
