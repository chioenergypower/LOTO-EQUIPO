-- 205 (24/12/2026) · Chio: la hora que dice el cliente manda sobre la de ICNEA, siempre.
-- Alarma siempre que una reserva de Booking no entre en ICNEA. Los partes de mantenimiento no salen en la app de limpieza.
do $m$
declare d text; n text;
begin
  -- 1) La hora que escribe el cliente manda. Lo puesto a mano (lo último hablado con el cliente) sigue mandando sobre todo.
  d := pg_get_functiondef('privado.icnea_obs_a_limpieza(boolean,integer)'::regprocedure);
  n := replace(d, $a$if v_pedida is not null and (v_llegada is null or (v_llegada = '17:00' and v_pedida < '17:00')) then
          v_hora := v_pedida; v_caso := 'hora';$a$,
$b$if v_pedida is not null and v_pedida is distinct from coalesce(v_llegada, '17:00')
           and not (v_pedida < '17:00' and coalesce(v_llegada, '17:00') >= '20:00') then  -- 205: manda el cliente («a la 1:00» con llegada de noche = madrugada)
          v_hora := v_pedida; v_caso := case when v_pedida < '17:00' then 'hora' end;$b$);
  if n = d then raise exception '205: obs'; end if;
  execute n;
  -- 2) Las notas nuestras («orden de Chio 23/12 21:20») no son una hora del cliente
  d := pg_get_functiondef('privado.hora_pedida(text)'::regprocedure);
  n := replace(d, $a$t text := lower(coalesce(p, ''));$a$,
    $b$t text := regexp_replace(lower(coalesce(p, '')), 'chio\s+\d{1,2}/\d{1,2}(/\d{2,4})?\s+\d{1,2}:\d{2}', 'chio', 'g');  -- 205$b$);
  if n = d then raise exception '205: hora_pedida'; end if;
  execute n;
  -- 3) Mantenimiento separado de limpieza
  d := pg_get_functiondef('public.mi_dia(text)'::regprocedure);
  n := replace(d, $a$from partes p where p.estado <> 'terminado' and p.urgente
        and exists$a$, $b$from partes p where false and p.estado <> 'terminado' and p.urgente  -- 205: los partes solo salen en Mantenimiento
        and exists$b$);
  if n = d then raise exception '205: mi_dia'; end if;
  execute n;
end $m$;

create table if not exists privado.booking_alarmas (
  id bigint generated always as identity primary key,
  creado timestamptz not null default now(),
  correo bigint, correo_ts timestamptz not null,
  tipo text not null check (tipo in ('nueva', 'cancelacion', 'modificacion')),
  origen text not null, numero text, piso text, entrada date,
  resuelto timestamptz, resuelto_como text,
  aviso_chio timestamptz, aviso_claude timestamptz
);
alter table privado.booking_alarmas enable row level security;
revoke all on privado.booking_alarmas from public, anon, authenticated;

create or replace function privado.piso_en_texto(p text) returns text
 language sql stable set search_path to 'public', 'privado' as $f$
  select a.id from apartamentos a
   where translate(lower(p), 'áéíóúüñ', 'aeiouun') ~ ('\m' || translate(lower(a.id), 'áéíóúüñ', 'aeiouun') || '\M')
   order by length(a.id) desc limit 1
$f$;

create or replace function privado.booking_alarma_cerrar(p_numero text, p_motivo text) returns integer
 language sql security definer set search_path to 'public', 'privado' as $f$
  with u as (update privado.booking_alarmas set resuelto = now(), resuelto_como = left(p_motivo, 300)
              where numero = p_numero and resuelto is null returning 1) select count(*)::int from u
$f$;

create or replace function privado.booking_vigilar(p_silencio boolean default false, p_ahora timestamptz default now())
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $f$
declare c record; a record; v_tipo text; v_num text; v_piso text; v_ent date; v_or text; v_nom text; v_hay boolean; v_como text; txt text; que text;
  v_nuevas int := 0; v_res int := 0; m text[]; v_dia boolean := extract(hour from p_ahora at time zone 'Europe/Madrid') between 8 and 22;
  v_correo timestamptz; v_sync timestamptz;
begin
  -- 1) Correos que dicen (o demuestran) que algo de Booking no ha entrado en ICNEA
  for c in select x.* from privado.correo_mensajes x
            where x.ts > p_ahora - interval '4 days' and not exists (select 1 from privado.booking_alarmas b where b.correo = x.id)
              and ((x.remitente ilike '%booking.com' and x.asunto ~* 'no registrad|not registered|no se ha registrado')
                or (x.remitente ilike '%icnea%' and x.asunto ~* 'no disponible|not available')
                or (x.categoria = 'booking_cliente' and x.ts < p_ahora - interval '15 minutes'))
            order by x.ts loop
    v_tipo := 'nueva'; v_num := null; v_piso := null; v_ent := null; v_nom := null;
    if c.asunto ~* 'registrad|registered' and c.remitente ilike '%booking.com' and c.categoria is distinct from 'booking_cliente' then
      v_or := 'Booking avisa';
      if c.asunto ~* 'cancel' then v_tipo := 'cancelacion'; elsif c.asunto ~* 'modific|cambi|change' then v_tipo := 'modificacion'; end if;
      v_num := substring(c.asunto from '\d{9,11}');
      m := regexp_match(c.asunto, '(\d{1,2})/(\d{1,2})/(\d{4})');
      if m is not null then v_ent := make_date(m[3]::int, m[2]::int, m[1]::int); end if;
      v_piso := coalesce(privado.piso_en_texto(substring(c.texto from '\[Booking\.com\]([^\r\n]*)')), c.piso);
    elsif c.categoria = 'booking_cliente' then
      v_or := 'mensaje de un cliente';
      v_num := substring(c.remitente from '^(\d{9,11})');
      m := regexp_match(c.texto, 'Check-in:\s*[[:alpha:]áéíóú.]+,?\s+(\d{1,2})\s+([[:alpha:]]{3})[[:alpha:].]*\s+(\d{4})');
      if m is null or position(lower(m[2]) in 'enefebmarabrmayjunjulagosepoctnovdic') = 0 then continue; end if;
      v_ent := make_date(m[3]::int, (position(lower(m[2]) in 'enefebmarabrmayjunjulagosepoctnovdic') + 2) / 3, m[1]::int);
      if v_ent < (p_ahora at time zone 'Europe/Madrid')::date then continue; end if;
      v_piso := privado.piso_en_texto(substring(c.texto from 'Nombre del establecimiento:\s*([^\r\n<]*)'));
      v_nom := trim(substring(c.texto from 'Nombre del cliente:\s*([^\r\n]*)'));
      if v_piso is null then continue; end if;
      -- está en ICNEA (en ese piso, o en otro si se movió al cliente), o estuvo y se canceló
      if exists (select 1 from privado.icnea_reservas r where r.entrada = v_ent
                  and (r.apartamento = v_piso or (length(v_nom) > 4 and lower(coalesce(r.cliente, '')) = lower(v_nom)))) then continue; end if;
    else
      v_or := 'ICNEA la rechaza';
      v_num := substring(c.texto from 'Booking - (\d{9,11})');
      m := coalesce(regexp_match(c.texto, '(?:Entrada|Arrival)\s+(\d{1,2})/(\d{1,2})/(\d{4})'),
                    regexp_match(substring(c.texto from '(?:inquiry|Consulta|Petici)[^\r\n]*\s+(.*)'), '(\d{1,2})/(\d{1,2})/(\d{4})'));
      if m is not null then v_ent := make_date(m[3]::int, m[2]::int, m[1]::int); end if;
      v_piso := coalesce(privado.piso_en_texto(substring(c.texto from '(?:Referencia|Reference) ([^\r\n]*)')), nullif(c.piso, 'Loto'));
    end if;
    -- repetida: mismo número y tipo, o mismo piso y día si este correo no trae número
    if exists (select 1 from privado.booking_alarmas b where b.tipo = v_tipo
                and (b.numero = v_num or (b.piso = v_piso and b.entrada = v_ent and (v_num is null or b.numero is null)))) then
      update privado.booking_alarmas b set numero = coalesce(b.numero, v_num) where b.tipo = v_tipo and b.piso = v_piso and b.entrada = v_ent and b.numero is null;
      continue;
    end if;
    insert into privado.booking_alarmas(correo, correo_ts, tipo, origen, numero, piso, entrada, resuelto, resuelto_como)
    values (c.id, c.ts, v_tipo, v_or, v_num, v_piso, v_ent, case when p_silencio then now() end, case when p_silencio then 'carga inicial' end);
    v_nuevas := v_nuevas + 1;
  end loop;

  -- 2) Avisar, recordar o cerrar
  for a in select * from privado.booking_alarmas where resuelto is null order by id loop
    que := case a.tipo when 'nueva' then 'una RESERVA de Booking NO ha entrado en ICNEA' when 'cancelacion' then 'una CANCELACIÓN de Booking NO ha llegado a ICNEA'
                       else 'un CAMBIO de una reserva de Booking NO ha llegado a ICNEA' end;
    v_como := null;
    if a.piso is not null and a.entrada is not null then
      if a.tipo = 'nueva' then
        select exists (select 1 from privado.icnea_reservas r where r.apartamento = a.piso and r.entrada = a.entrada and r.desaparecida is null
                        and r.estado in ('confirmed','pre_paid','reminded','arrived') and r.visto_primero > a.correo_ts - interval '2 hours') into v_hay;
        if v_hay then v_como := 'ya está en ICNEA'; end if;
      elsif a.tipo = 'cancelacion' then
        select exists (select 1 from privado.icnea_reservas r where r.apartamento = a.piso and r.entrada = a.entrada and r.desaparecida is null
                        and r.estado in ('confirmed','pre_paid','reminded','arrived') and r.visto_primero < a.correo_ts) into v_hay;
        if not v_hay then v_como := 'ya está cancelada en ICNEA'; end if;
      else
        select exists (select 1 from privado.icnea_reservas r where r.apartamento = a.piso and r.cambiado > a.correo_ts and r.salida >= a.entrada
                        and r.entrada between a.entrada - 14 and a.entrada + 14) into v_hay;
        if v_hay then v_como := 'ICNEA ya tiene el cambio'; end if;
      end if;
    end if;
    txt := upper(coalesce(a.piso, 'piso sin identificar')) || coalesce(', entrada ' || to_char(a.entrada, 'DD/MM/YYYY'), '') || ': ' || que;
    if a.aviso_chio is null then  -- la primera vez salta siempre, a cualquier hora
      perform privado.avisar('chio', '🚨 ' || txt || '. ' || case when v_como is not null then 'Comprobado: ' || v_como || '.' else 'Claude la está arreglando.' end, v_como is null);
      insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'Claude', a.piso, '🚨 BOOKING · ' || txt || coalesce(' · nº ' || a.numero, '')
        || ' (' || a.origen || coalesce(', correo ' || a.correo, '') || '). ' || case when v_como is not null then 'Parece que ' || v_como || ': compruébalo.'
           when a.tipo = 'nueva' then 'Haz YA los pasos de R-23.12-BOOKING-PERDIDAS-METER-A-MANO-Y-VIGILAR: cierra las noches y métela a mano con canal Booking. Si esas noches ya tienen otra reserva es OVERBOOKING: avisa a Chio.'
           when a.tipo = 'cancelacion' then 'Cancélala en ICNEA y abre las noches.' else 'Pon el cambio en ICNEA.' end
        || ' La alarma se repite hasta que ICNEA lo tenga. Si ya no hace falta: select privado.booking_alarma_cerrar(''' || coalesce(a.numero, '') || ''', ''motivo'').', true, 'aviso');
      update privado.booking_alarmas set aviso_chio = p_ahora, aviso_claude = p_ahora where id = a.id;
    elsif v_como is not null then
      perform privado.avisar('chio', '✅ ' || upper(coalesce(a.piso, '')) || coalesce(', entrada ' || to_char(a.entrada, 'DD/MM/YYYY'), '') || ': arreglado, ' || v_como || '.', false);
    elsif v_dia then
      if a.aviso_claude < p_ahora - interval '1 hour' then
        insert into rec_notas(de, para, apartamento, texto, importante, tipo) values ('sistema', 'Claude', a.piso, '🚨 SIGUE SIN ARREGLAR · ' || txt || coalesce(' · nº ' || a.numero, '') || '.', true, 'aviso');
        update privado.booking_alarmas set aviso_claude = p_ahora where id = a.id;
      end if;
      if a.aviso_chio < p_ahora - interval '3 hours' then
        perform privado.avisar('chio', '🚨 SIGUE SIN ARREGLAR · ' || txt || '.', true);
        update privado.booking_alarmas set aviso_chio = p_ahora where id = a.id;
      end if;
    end if;
    if v_como is not null then update privado.booking_alarmas set resuelto = p_ahora, resuelto_como = v_como where id = a.id; v_res := v_res + 1; end if;
  end loop;

  -- 3) Si se para la lectura del correo o la de ICNEA, la alarma no podría saltar: también se avisa
  if not p_silencio then
    select max(h.created) into v_correo from net._http_response h where h.status_code = 200 and h.content like '%"leidos"%';
    select max(fin) into v_sync from privado.icnea_sync_runs where ok;
    if (coalesce(v_correo, '-infinity') < p_ahora - interval '25 minutes' or coalesce(v_sync, '-infinity') < p_ahora - interval '30 minutes')
       and not exists (select 1 from privado.icnea_cambios k where k.accion = 'vigia_booking_ciego' and k.ts > p_ahora - interval '3 hours') then
      insert into privado.icnea_cambios(accion, detalle) values ('vigia_booking_ciego', jsonb_build_object('correo', v_correo, 'icnea', v_sync));
      txt := '⚠️ No se está leyendo ' || case when coalesce(v_correo, '-infinity') < p_ahora - interval '25 minutes' then 'el correo de reservas' else 'ICNEA' end
             || '. Mientras siga así, la alarma de Booking no puede saltar: hay que mirar Booking a mano.';
      perform privado.avisar('chio', txt, true);
      insert into rec_notas(de, para, texto, importante, tipo) values ('sistema', 'Claude', txt, true, 'aviso'), ('sistema', 'Code', txt, true, 'aviso');
    end if;
  end if;
  return jsonb_build_object('ok', true, 'nuevas', v_nuevas, 'cerradas', v_res, 'abiertas', (select count(*) from privado.booking_alarmas where resuelto is null));
end $f$;
revoke all on function privado.piso_en_texto(text), privado.booking_alarma_cerrar(text, text), privado.booking_vigilar(boolean, timestamptz) from public, anon, authenticated;
select privado.booking_vigilar(true);  -- carga inicial sin avisar
select cron.schedule('booking-vigia', '1-59/5 * * * *', 'select privado.booking_vigilar()');
