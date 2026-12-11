-- sql/131 · Robot de facturas de Loto Nevada en la nube (Chio 11/12/2026: «Sí, a la nube»).
-- Hace en la nube lo que hacía Claude Code en la revisión (paso 8): facturas a huéspedes de los 15 pisos de
-- Loto Nevada en HOLDED (completa serie F con datos; simplificada serie T sin datos si <= 400 € y ya se fue).
-- La función de la nube «holded-facturas» (cada hora, reloj de la base) usa estas piezas:
--   holded_robot_llave()           la llave de Holded (Vault holded_api_key, sql/130)
--   holded_robot_pendientes(p)     lo que toca facturar (vista privado.fac_holded_pendientes) o, en ensayo, una estancia concreta
--   holded_robot_tomar(r, paso)    candado: una estancia no se factura dos veces (ni por dos pasadas, ni por Code a mano)
--   holded_robot_paso(r, ...)      apunta en qué va (borrador comprobado, creando, id de Holded…) o el fallo
--   holded_robot_hecha(r, ...)     registra la factura (privado.fac_holded_registrar) y guarda su PDF para el enlace del huésped
-- Seguridad: solo la llave de servicio (la función de la nube) puede usarlas. En la tabla y en los registros no entran
-- nombres ni NIF: solo piso, importe, número de factura y el motivo del fallo.
-- Interruptor: ajustes.holded_robot = {activo, ensayo, max_por_pasada}. ensayo = true → solo borradores que se borran.

create table if not exists privado.fac_holded_robot (
  reserva     text primary key,
  piso        text,
  tipo        text,
  total       numeric(10,2),
  estado      text not null default 'tomada'
              check (estado in ('tomada','borrador_ok','creando','creada','hecha','ensayo_ok','fallo','revisar')),
  holded_id   text,
  numero      text,
  intentos    int not null default 0,
  motivo      text,
  creado      timestamptz not null default now(),
  actualizado timestamptz not null default now()
);
alter table privado.fac_holded_robot enable row level security;
comment on table privado.fac_holded_robot is 'sql/131: estado del robot de facturas de Holded por estancia (sin datos personales).';

insert into ajustes (clave, valor)
values ('holded_robot', jsonb_build_object('activo', false, 'ensayo', true, 'max_por_pasada', 4,
  'serie_f', '67cc7cdd32629d19fc071946', 'serie_t', '67cc7cdd32629d19fc071948', 'cuenta', '67cc7ce032629d19fc071a01'))
on conflict (clave) do nothing;

create or replace function public.holded_robot_llave()
returns text language sql security definer set search_path to 'public' as $$
  select decrypted_secret from vault.decrypted_secrets where name = 'holded_api_key' limit 1;
$$;

-- Lo que toca facturar. p_reserva solo para el ensayo de una estancia concreta (la de la nube no la usa sola).
create or replace function public.holded_robot_pendientes(p_reserva text default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $$
declare cfg jsonb; filas jsonb;
begin
  select valor into cfg from ajustes where clave = 'holded_robot';
  if p_reserva is not null then
    select coalesce(jsonb_agg(to_jsonb(z)), '[]') into filas from (
      select e.reserva, e.piso, e.entrada, e.salida, e.noches, e.total,
             case when e.noches > 30 then 0 else 10 end as iva_pct,
             case when e.huesped is not null then 'completa' else 'simplificada' end as tipo,
             'APARTAMENTO ' || upper(translate(e.piso, 'áéíóúÁÉÍÓÚ', 'aeiouAEIOU')) || ' ' || to_char(e.entrada, 'DD/MM/YYYY')
               || ' - ' || to_char(e.salida, 'DD/MM/YYYY') as concepto, e.huesped
        from privado.fac_estancias e
       where e.reserva = p_reserva and e.propietario = 'loto-nevada' and e.estado = 'abierta'
         and not exists (select 1 from privado.fac_holded h where h.reserva = e.reserva)) z;
  else
    select coalesce(jsonb_agg(to_jsonb(v)), '[]') into filas from (
      select v.* from privado.fac_holded_pendientes v
       where not exists (select 1 from privado.fac_holded_robot r where r.reserva = v.reserva
                          and (r.estado in ('creando','creada','hecha','revisar') or r.intentos >= 3
                               or (r.estado in ('tomada','borrador_ok') and r.actualizado > now() - interval '15 minutes')))
       order by v.entrada, v.reserva
       limit greatest(1, coalesce((cfg->>'max_por_pasada')::int, 4))) v;
  end if;
  return jsonb_build_object('cfg', cfg, 'filas', filas);
end $$;

-- Candado. Devuelve true si esta pasada se queda la estancia. Nunca se vuelve a tomar una que ya llegó a «creando».
create or replace function public.holded_robot_tomar(p_reserva text, p_piso text, p_tipo text, p_total numeric)
returns boolean language plpgsql security definer set search_path to 'public', 'privado' as $$
declare r privado.fac_holded_robot;
begin
  perform pg_advisory_xact_lock(hashtext('holded_robot:' || p_reserva));
  if exists (select 1 from privado.fac_holded h where h.reserva = p_reserva) then return false; end if;
  select * into r from privado.fac_holded_robot where reserva = p_reserva for update;
  if not found then
    insert into privado.fac_holded_robot (reserva, piso, tipo, total) values (p_reserva, p_piso, p_tipo, p_total);
    return true;
  end if;
  if r.estado in ('creando','creada','hecha','revisar') or r.intentos >= 3 then return false; end if;
  if r.estado in ('tomada','borrador_ok') and r.actualizado > now() - interval '15 minutes' then return false; end if;
  update privado.fac_holded_robot set estado = 'tomada', piso = p_piso, tipo = p_tipo, total = p_total,
         motivo = null, actualizado = now() where reserva = p_reserva;
  return true;
end $$;

-- Apunta el paso. 'fallo' suma un intento (a los 3 se deja). 'revisar' = no se toca más y se avisa a Code y a Chio.
create or replace function public.holded_robot_paso(p_reserva text, p_estado text, p_motivo text default null,
  p_holded_id text default null, p_numero text default null)
returns void language plpgsql security definer set search_path to 'public', 'privado' as $$
declare r privado.fac_holded_robot;
begin
  update privado.fac_holded_robot
     set estado = p_estado, motivo = left(p_motivo, 300), actualizado = now(),
         holded_id = coalesce(p_holded_id, holded_id), numero = coalesce(p_numero, numero),
         intentos = intentos + case when p_estado = 'fallo' then 1 else 0 end
   where reserva = p_reserva returning * into r;
  if p_estado = 'revisar' or (p_estado = 'fallo' and r.intentos >= 3) then
    insert into rec_notas (de, para, texto, importante, tipo)
    values ('Code', 'Code', '🧾 ROBOT DE FACTURAS (Holded): la factura de ' || coalesce(r.piso, '?') || ' (' || coalesce(r.total::text, '?')
      || ' €) se ha quedado parada: ' || coalesce(p_motivo, '?') || '. Revisar en Holded antes de tocar nada (select * from privado.fac_holded_robot where estado in (''revisar'',''fallo'')).',
      true, 'nota');
  end if;
end $$;

-- Factura hecha y aprobada en Holded: se registra (misma función que usaba Code) y se guarda su PDF.
create or replace function public.holded_robot_hecha(p_reserva text, p_holded_id text, p_numero text, p_fecha date,
  p_total numeric, p_iva_pct numeric, p_contacto text, p_tipo text, p_pdf_b64 text)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $$
declare x jsonb; v_pdf boolean := false;
begin
  if exists (select 1 from privado.fac_holded where reserva = p_reserva) then
    x := jsonb_build_object('ok', true, 'ya', true);
  else
    x := privado.fac_holded_registrar(p_reserva, p_holded_id, p_numero, p_fecha, p_total, p_iva_pct, p_contacto, p_tipo);
  end if;
  if (x->>'ok')::boolean then
    update privado.fac_holded set por = 'Robot de la nube' where reserva = p_reserva and por is distinct from 'Claude Code';
    if p_pdf_b64 is not null and length(p_pdf_b64) between 500 and 3000000 and left(p_pdf_b64, 6) = 'JVBERi' then
      update privado.fac_holded set pdf_b64 = p_pdf_b64, pdf_en = now() where reserva = p_reserva and numero = p_numero;
      v_pdf := found;
    end if;
    update privado.fac_holded_robot set estado = 'hecha', holded_id = p_holded_id, numero = p_numero,
           motivo = case when v_pdf then null else 'sin PDF: subirlo a mano' end, actualizado = now()
     where reserva = p_reserva;
  else
    perform public.holded_robot_paso(p_reserva, 'revisar', 'aprobada en Holded (' || p_numero || ') pero no se pudo registrar: ' || coalesce(x->>'motivo', '?'), p_holded_id, p_numero);
  end if;
  return x || jsonb_build_object('pdf', v_pdf);
end $$;

revoke all on function public.holded_robot_llave() from public, anon, authenticated;
revoke all on function public.holded_robot_pendientes(text) from public, anon, authenticated;
revoke all on function public.holded_robot_tomar(text, text, text, numeric) from public, anon, authenticated;
revoke all on function public.holded_robot_paso(text, text, text, text, text) from public, anon, authenticated;
revoke all on function public.holded_robot_hecha(text, text, text, date, numeric, numeric, text, text, text) from public, anon, authenticated;
grant execute on function public.holded_robot_llave() to service_role;
grant execute on function public.holded_robot_pendientes(text) to service_role;
grant execute on function public.holded_robot_tomar(text, text, text, numeric) to service_role;
grant execute on function public.holded_robot_paso(text, text, text, text, text) to service_role;
grant execute on function public.holded_robot_hecha(text, text, text, date, numeric, numeric, text, text, text) to service_role;
