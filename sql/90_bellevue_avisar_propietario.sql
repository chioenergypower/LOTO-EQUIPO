-- 90 · Bellevue: aviso a Claude recepción con cada alta, baja o cambio de reserva
-- Regla de Chio R-10.12-BELLEVUE-AVISAR-PROPIETARIO-SIEMPRE (10/12/2026 00:06):
-- el propietario de Bellevue lleva Interhome y necesita su calendario al día.
-- Recepción le avisa de cada reserva nueva, cancelación o cambio.
--
-- Qué hace: cada 5 min compara las reservas de Bellevue que ya trae la sincronización
-- (privado.icnea_reservas, SOLO LECTURA) con lo último que vio, y deja una nota
-- importante a Claude en rec_notas. No escribe en ICNEA, no manda mensajes a nadie
-- y no toca las funciones icnea-*. Sin nombres de huéspedes.
--
-- CÓMO DESHACERLO:
--   select cron.unschedule('bellevue-vigia');
--   drop function privado.bellevue_vigilar(boolean);
--   drop table privado.bellevue_visto;

create table if not exists privado.bellevue_visto (
  clave    text primary key,
  entrada  date,
  salida   date,
  personas integer,
  canal    text,
  viva     boolean not null default true,
  visto    timestamptz not null default now(),
  avisado  timestamptz
);
alter table privado.bellevue_visto enable row level security;
revoke all on privado.bellevue_visto from anon, authenticated;

create or replace function privado.bellevue_vigilar(p_ensayo boolean default false)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'privado'
as $function$
declare
  r record; v record;
  v_primera boolean := not exists (select 1 from privado.bellevue_visto);
  v_canal text; v_pers integer; v_viva boolean; v_txt text; v_cuando text;
  v_notas jsonb := '[]'::jsonb;
  v_regla constant text := ' (regla R-10.12-BELLEVUE-AVISAR-PROPIETARIO-SIEMPRE; verifica el envío con captura y marca esta nota como hecha).';
begin
  for r in
    select i.clave, i.entrada, i.salida, i.estado, i.canal, i.desaparecida,
           coalesce(i.adultos, 0) + coalesce(i.ninos, 0) + coalesce(i.bebes, 0) as pers,
           exists (select 1 from privado.interhome_registro h
                    where h.apartamento = 'Bellevue' and h.entrada = i.entrada
                      and (h.salida is null or h.salida = i.salida)) as interhome
      from privado.icnea_reservas i
     where i.apartamento = 'Bellevue' and i.salida >= current_date
       and coalesce(i.propietario, false) = false
     order by i.entrada
  loop
    v_viva  := r.desaparecida is null and coalesce(r.estado, '') not ilike 'cancel%';
    v_canal := case when r.interhome then 'Interhome'
                    when r.canal ilike 'airbnb%' then 'Airbnb'
                    when r.canal ilike 'booking%' then 'Booking'
                    when r.canal ilike 'directa%' then 'directa'
                    when r.canal ilike 'p_gina web%' then 'Página web (mira si es de Interhome)'
                    else coalesce(nullif(trim(r.canal), ''), 'canal sin identificar') end;
    v_pers  := nullif(r.pers, 0);
    v_cuando := 'del ' || to_char(r.entrada, 'DD/MM/YYYY') || ' al ' || to_char(r.salida, 'DD/MM/YYYY')
             || case when v_pers is null then ' · personas: míralo en ICNEA' else ' · ' || v_pers || ' personas' end;
    v_txt := null;

    select * into v from privado.bellevue_visto b where b.clave = r.clave;

    if not found then
      if v_viva and not v_primera then
        v_txt := case when v_canal = 'Interhome'
          then '🏠 BELLEVUE · RESERVA NUEVA de Interhome · ' || v_cuando
               || '. Viene de su propio Interhome: no hace falta pedirle que bloquee nada; solo confírmale que la tenemos apuntada'
          else '🏠 BELLEVUE · RESERVA NUEVA · ' || v_canal || ' · ' || v_cuando
               || '. Avisa al propietario de Bellevue por WhatsApp UpMarket: «entra reserva de ' || v_canal || ' ' || v_cuando
               || ', bloquéala en Interhome»' end;
      end if;
      if not p_ensayo then
        insert into privado.bellevue_visto(clave, entrada, salida, personas, canal, viva, avisado)
        values (r.clave, r.entrada, r.salida, v_pers, v_canal, v_viva, case when v_txt is not null then now() end);
      end if;

    elsif v.viva and not v_viva then
      v_txt := case when v_canal = 'Interhome'
        then '🏠 BELLEVUE · CANCELADA una reserva de Interhome · ' || v_cuando
             || '. Pregunta al propietario de Bellevue por WhatsApp UpMarket: «esta reserva de Interhome se ha caído, ¿lo confirmas?»'
        else '🏠 BELLEVUE · CANCELADA · ' || v_canal || ' · ' || v_cuando
             || '. Avisa al propietario de Bellevue por WhatsApp UpMarket: «esta reserva de ' || v_canal
             || ' ya no existe, puedes abrir esas fechas en Interhome»' end;
      if not p_ensayo then
        update privado.bellevue_visto set viva = false, visto = now(), avisado = now() where clave = r.clave;
      end if;

    elsif not v.viva and v_viva then
      v_txt := '🏠 BELLEVUE · VUELVE A ESTAR una reserva que se había caído · ' || v_canal || ' · ' || v_cuando
            || '. Avisa al propietario de Bellevue por WhatsApp UpMarket para que la tenga bloqueada en Interhome';
      if not p_ensayo then
        update privado.bellevue_visto set viva = true, entrada = r.entrada, salida = r.salida, personas = v_pers,
               canal = v_canal, visto = now(), avisado = now() where clave = r.clave;
      end if;

    elsif v_viva and (v.entrada is distinct from r.entrada or v.salida is distinct from r.salida
                      or v.personas is distinct from v_pers) then
      v_txt := '🏠 BELLEVUE · CAMBIO en una reserva · ' || v_canal || ' · antes del '
            || to_char(v.entrada, 'DD/MM/YYYY') || ' al ' || to_char(v.salida, 'DD/MM/YYYY')
            || coalesce(' · ' || v.personas || ' personas', '') || ' → ahora ' || v_cuando
            || '. Avisa al propietario de Bellevue por WhatsApp UpMarket del cambio para que ajuste su calendario';
      if not p_ensayo then
        update privado.bellevue_visto set entrada = r.entrada, salida = r.salida, personas = v_pers,
               canal = v_canal, visto = now(), avisado = now() where clave = r.clave;
      end if;
    end if;

    if v_txt is not null then
      v_txt := v_txt || v_regla;
      v_notas := v_notas || to_jsonb(v_txt);
      if not p_ensayo then
        insert into rec_notas(de, para, apartamento, texto, importante, tipo)
        values ('Code', 'Claude', 'Bellevue', v_txt, true, 'reserva');
      end if;
    end if;
  end loop;

  return jsonb_build_object('ok', true, 'ensayo', p_ensayo, 'primera_carga', v_primera,
                            'notas', jsonb_array_length(v_notas), 'textos', v_notas);
end $function$;

revoke all on function privado.bellevue_vigilar(boolean) from public, anon, authenticated;

-- Primera carga: apunta lo que hay hoy SIN avisar (lo que ya existe no es novedad).
select privado.bellevue_vigilar();

select cron.schedule('bellevue-vigia', '*/5 * * * *', 'select privado.bellevue_vigilar()');
