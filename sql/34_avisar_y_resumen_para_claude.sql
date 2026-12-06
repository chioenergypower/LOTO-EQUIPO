-- 34 · privado.avisar y privado.resumen_para_claude · 06/12/2026 (pedido de Claude recepción, OK de Chio)
-- Solo una función y una vista. No cambia tablas. Aplicada: avisar_y_resumen_para_claude_20261206.

-- privado.avisar: mensaje en la app de esa persona y, si tiene canal de móvil guardado en Vault («ntfy_<persona>»), aviso al móvil.
-- A Chio NO se le escribe en la app (regla suya): solo móvil.
-- El texto del aviso al móvil pasa por un servicio de fuera (ntfy): nunca nombres de clientes, teléfonos ni códigos.
create or replace function privado.avisar(p_persona text, p_texto text, p_urgente boolean default false)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado', 'extensions' as $f$
declare
  v_p text := lower(trim(coalesce(p_persona, '')));
  v_txt text := left(regexp_replace(trim(coalesce(p_texto, '')), '\s+', ' ', 'g'), 600);
  v_dest text[]; v_app text[] := '{}'; v_movil text[] := '{}'; v_fallo text[] := '{}';
  d text; v_canal text; r record; v_recep boolean;
begin
  if length(v_txt) < 2 then return jsonb_build_object('ok', false, 'motivo', 'falta el texto'); end if;
  if v_p = 'recepcion' then v_dest := array['recepcion'];
  elsif v_p = 'limpieza' then select array_agg(id order by id) into v_dest from equipo where activo and rol ilike 'limpieza%';
  elsif exists (select 1 from equipo where id = v_p and activo) then v_dest := array[v_p];
  else
    return jsonb_build_object('ok', false, 'motivo', 'no conozco a esa persona',
                              'personas', (select jsonb_agg(id order by id) from equipo where activo) || '["recepcion", "limpieza"]'::jsonb);
  end if;

  foreach d in array v_dest loop
    v_recep := d = 'recepcion' or exists (select 1 from equipo where id = d and rol ilike 'recep%');
    if d <> 'chio' then
      insert into mensajes(de, para, texto, urgente) values (case when v_recep then 'claude' else 'recepcion' end, d, v_txt, coalesce(p_urgente, false));
      v_app := v_app || d;
    end if;
    -- móvil: «recepcion» = quien tenga canal entre los de recepción; los demás, el suyo
    for r in select e.id from equipo e where e.activo and (e.id = d or (d = 'recepcion' and e.rol ilike 'recep%' and e.id <> 'chio')) loop
      select decrypted_secret into v_canal from vault.decrypted_secrets where name = 'ntfy_' || r.id;
      continue when coalesce(v_canal, '') !~ '^[A-Za-z0-9_-]{16,64}$';
      begin
        perform http_set_curlopt('CURLOPT_TIMEOUT_MS', '8000');
        perform 1 from http(('POST', 'https://ntfy.sh/' || v_canal,
          array[http_header('Title', 'Loto'), http_header('Priority', case when p_urgente then '5' else '3' end)],
          'text/plain; charset=utf-8', v_txt)::http_request) h where h.status between 200 and 299;
        if found then v_movil := v_movil || r.id; else v_fallo := v_fallo || r.id; end if;
      exception when others then v_fallo := v_fallo || r.id;
      end;
    end loop;
  end loop;

  return jsonb_build_object('ok', cardinality(v_app) + cardinality(v_movil) > 0, 'en_la_app', to_jsonb(v_app), 'al_movil', to_jsonb(v_movil))
    || case when cardinality(v_fallo) > 0 then jsonb_build_object('movil_fallido', to_jsonb(v_fallo)) else '{}'::jsonb end
    || case when cardinality(v_movil) = 0 then jsonb_build_object('nota', case when v_dest = array['chio']
            then 'Chio aún no tiene aviso al móvil y no quiere mensajes en la app: avísala por WhatsApp.'
            else 'Sin aviso al móvil (esa persona no tiene canal guardado): lo verá al abrir su app.' end) else '{}'::jsonb end;
end $f$;
revoke all on function privado.avisar(text, text, boolean) from public, anon, authenticated;

-- privado.resumen_para_claude: una sola fila con todo lo que hay que mirar ahora (tarda menos de 0,1 s)
create or replace view privado.resumen_para_claude as
with hoy as (select (now() at time zone 'Europe/Madrid')::date d)
select
  now() as generado,
  (select coalesce(jsonb_agg(jsonb_build_object('apartamento', t.apartamento, 'cuando', case when t.fecha = hoy.d then 'hoy' else 'mañana' end,
            'hora_entrada', t.hora_entrada, 'tipo', t.tipo,
            'activado', coalesce(nullif(to_jsonb(t)->>'activado', 'false'), '') <> '',
            'limpieza_hecha', case when t.tipo = 'salida-entrada' then t.fin is not null end,
            'info_enviada', l.info_enviada is not null, 'ha_llegado', l.hora is not null) order by t.fecha, t.hora_entrada nulls last, t.apartamento), '[]')
     from tareas_limpieza t left join rec_llegadas l on l.apartamento = t.apartamento and l.fecha = t.fecha
    where t.fecha in (hoy.d, hoy.d + 1) and t.tipo in ('activar', 'salida-entrada') and t.origen is distinct from 'prueba') as llegadas,
  (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'de', m.de, 'texto', left(m.texto, 160), 'urgente', m.urgente,
            'hace_min', (extract(epoch from now() - m.ts) / 60)::int) order by m.ts), '[]')
     from (select * from mensajes where para = 'claude' and revisado_claude is null order by ts desc limit 25) m) as mensajes_para_claude,
  (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'de', m.de, 'para', m.para, 'urgente', m.urgente, 'minutos_sin_leer', m.minutos_sin_leer,
            'texto', left(m.texto, 120)) order by m.minutos_sin_leer desc), '[]')
     from (select * from privado.mensajes_equipo_para_claude where leido is null order by minutos_sin_leer desc nulls last limit 25) m) as mensajes_sin_leer,
  (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'piso', p.piso, 'asignado', p.asignado, 'minutos_sin_respuesta', p.minutos_sin_respuesta,
            'escalado', p.escalado, 'entra', p.entra)), '[]') from privado.partes_urgentes_sin_respuesta p) as partes_urgentes_sin_respuesta,
  (select coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'de', n.de, 'para', n.para, 'apartamento', n.apartamento, 'importante', n.importante,
            'tipo', n.tipo, 'texto', left(n.texto, 140)) order by n.importante desc, n.ts), '[]')
     from (select * from rec_notas where hecho is null order by importante desc, ts limit 25) n) as notas_recepcion_abiertas,
  (select coalesce(jsonb_agg(jsonb_build_object('persona', c.persona, 'pregunta', left(c.pregunta, 140), 'hace_min', (extract(epoch from now() - c.ts) / 60)::int) order by c.ts desc), '[]')
     from (select * from rec_chat where ts > now() - interval '24 hours' order by ts desc limit 8) c) as chat_asistente_ultimo,
  (select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'apartamento', x.apartamento, 'llegada', x.llegada, 'estado', x.estado, 'error', left(x.error, 140))), '[]')
     from privado.rec_reservas x where x.estado is distinct from 'anulada'
      and (x.error is not null or (x.estado in ('pendiente', 'creando') and x.creado < now() - interval '10 minutes'))) as reservas_con_error,
  (select coalesce(jsonb_agg(jsonb_build_object('persona', z.persona, 'peor_piso', z.peor_piso, 'margen_min', z.margen_min, 'no_llega', z.no_llega)), '[]')
     from privado.riesgo_tiempo_hoy z where z.estado ilike '%rojo%') as riesgo_rojo,
  (select coalesce(jsonb_agg(jsonb_build_object('tipo', a.tipo, 'apartamento', a.apartamento, 'fecha', a.fecha, 'escalado', a.escalado is not null,
            'hace_min', (extract(epoch from now() - a.ts) / 60)::int) order by a.ts), '[]')
     from privado.avisos a where a.atendido is null and a.ts > now() - interval '3 days') as avisos_sin_atender,
  (select coalesce(jsonb_agg(jsonb_build_object('tarea', k.tarea, 'hace_min', (extract(epoch from now() - k.ultima_vez) / 60)::int, 'cada_min', k.cada_min)), '[]')
     from privado.latidos k where k.cada_min is not null and k.ultima_vez < now() - make_interval(mins => k.cada_min * 2) and k.tarea not like 'app:%') as latidos_parados
from hoy;
revoke all on privado.resumen_para_claude from public, anon, authenticated;
