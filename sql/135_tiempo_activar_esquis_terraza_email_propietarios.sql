-- 135 · 12/12/2026 (revisión automática de Code, 14:00)
-- Tres pedidos de Claude recepción con regla de Chio del 12/12:
--   a) R-12.12-TIEMPO-ACTIVAR-DESDE-EMPEZAR (PARA-CODE-TIEMPO-ACTIVAR):
--      al marcar «Activado» en Recepción, si se pulsó «Empezar» y no «Terminar»,
--      el tiempo se cierra solo en ese momento (fin = hora de activar).
--      Si ni siquiera se pulsó «Empezar», aviso (no urgente) a Recepción para recordarlo.
--   b) PARA-CODE-ESQUIS-TERRAZA: ficha del piso, esquis_terraza (false en Atlas, Nature, Aire, Queen).
--   c) PARA-CODE-EMAIL-PROPIETARIOS: email y telefono en privado.prop_propietarios.
--
-- DESHACER:
--   a) volver a crear public.rec_activado con la versión anterior (copiada al final, comentada).
--   b) alter table public.apartamentos_ficha drop column esquis_terraza;   (solo si Chio lo pide)
--   c) alter table privado.prop_propietarios drop column email, drop column telefono;   (solo si Chio lo pide)

-- b) -------------------------------------------------------------------------
alter table public.apartamentos_ficha add column if not exists esquis_terraza boolean not null default true;
comment on column public.apartamentos_ficha.esquis_terraza is
  'Chio 12/12/2026: true = los esquís y tablas se dejan en la terraza. false = no hay terraza para eso (bañera si traen nieve y luego dentro).';
update public.apartamentos_ficha set esquis_terraza = false where id in ('Atlas', 'Nature', 'Aire', 'Queen');

-- c) -------------------------------------------------------------------------
alter table privado.prop_propietarios add column if not exists email text;
alter table privado.prop_propietarios add column if not exists telefono text;
comment on column privado.prop_propietarios.email is 'Correo del propietario para administración (Chio 12/12/2026). Privado: no sale en ninguna app.';
-- El primer dato (Guarida) se carga aparte, fuera de este archivo, para no dejar correos personales escritos aquí.

-- a) -------------------------------------------------------------------------
create or replace function public.rec_activado(p_k text, p_id bigint, p_si boolean default true)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare yo equipo; t tareas_limpieza; a tareas_limpieza; v_cierra boolean;
begin
  select * into yo from equipo where clave = p_k and activo and rol = 'recepcion';
  if yo is null then raise exception 'enlace_no_valido' using errcode = 'P0001'; end if;
  select * into a from tareas_limpieza where id = p_id;
  -- Chio 12/12: pulsó «Empezar» y no «Terminar» → el tiempo cuenta hasta este momento.
  v_cierra := coalesce(p_si and a.tipo = 'activar' and a.inicio is not null and a.fin is null, false);
  update tareas_limpieza set activado = case when p_si then now() end, activado_por = case when p_si then yo.nombre end,
         fin = case when v_cierra then now() else fin end
   where id = p_id returning * into t;
  if found and t.origen is distinct from 'prueba' then
    -- Si se ha cerrado el tiempo, la nota «ACTIVADO» ya la deja privado.trg_activar_fin: no se repite.
    if not v_cierra then
      insert into rec_notas(de, para, apartamento, texto, importante, tipo) values (yo.nombre, 'claude', t.apartamento,
        case when p_si then '✅ ' || upper(t.apartamento) || ' ACTIVADO por ' || yo.nombre || ' a las ' || to_char(now() at time zone 'Europe/Madrid', 'HH24:MI') ||
          ': ya puede entrar el cliente' || coalesce(' (llega a las ' || t.hora_entrada || ')', '') || '. Si está esperando o ha preguntado, díselo.'
        else '↩️ ' || upper(t.apartamento) || ': ' || yo.nombre || ' ha DESHECHO la activación. Todavía NO está listo para entrar.' end,
        true, 'activado');
    end if;
    if p_si and t.tipo = 'activar' and a.inicio is null and a.fin is null then
      insert into mensajes(de, para, apartamento, texto, urgente) values ('sistema', 'recepcion', t.apartamento,
        '⏱️ ' || upper(t.apartamento) || ' activado sin pulsar «Empezar»: no se ha contado el tiempo. La próxima vez, pulsa «Empezar» al llegar al piso.', false);
    end if;
  end if;
end $function$;

-- VERSIÓN ANTERIOR de public.rec_activado (para deshacer):
-- declare yo equipo; t tareas_limpieza;
-- begin
--   select * into yo from equipo where clave = p_k and activo and rol = 'recepcion';
--   if yo is null then raise exception 'enlace_no_valido' using errcode = 'P0001'; end if;
--   update tareas_limpieza set activado = case when p_si then now() end, activado_por = case when p_si then yo.nombre end where id = p_id returning * into t;
--   if found and t.origen is distinct from 'prueba' then
--     insert into rec_notas(de, para, apartamento, texto, importante, tipo) values (yo.nombre, 'claude', t.apartamento,
--       case when p_si then '✅ ' || upper(t.apartamento) || ' ACTIVADO por ' || yo.nombre || ' a las ' || to_char(now() at time zone 'Europe/Madrid', 'HH24:MI') ||
--         ': ya puede entrar el cliente' || coalesce(' (llega a las ' || t.hora_entrada || ')', '') || '. Si está esperando o ha preguntado, díselo.'
--       else '↩️ ' || upper(t.apartamento) || ': ' || yo.nombre || ' ha DESHECHO la activación. Todavía NO está listo para entrar.' end,
--       true, 'activado');
--   end if;
-- end
