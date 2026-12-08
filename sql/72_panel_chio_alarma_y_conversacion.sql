-- 72 · Panel de Chio: alarma de la agenda y conversación con Claude (08/12/2026)
-- Pedido de Chio 08/12: «quiero que mi agenda tenga alarma y que me salte»; «que siempre que esté hablando con Claude
--   podamos mantener la conversación ahí, que se vayan reflejando las cosas importantes o las decisiones, que le pueda
--   responder por ahí y que sea un flujo automático que siempre se esté actualizando».
-- CAMBIO DE ESTRUCTURA (solo añade):
--   · privado.chio_agenda.avisado → cuándo sonó la alarma de ese apunte.
--   · privado.chio_chat           → la conversación Chio ↔ Claude, mensaje a mensaje.
--   · reloj «chio-agenda-reloj» (cada minuto): a la hora del apunte le suena en el móvil (sin hora: a las 9:00).
--   · disparadores: lo que Claude le deja con privado.para_chio (decisión, aviso, info) y lo que Claude contesta a una
--     nota suya (rec_notas.respuesta) entran solos en la conversación.
-- PARA CLAUDE:  select privado.chio_decir('texto');                 → mensaje a Chio en la conversación
--               select privado.chio_decir('texto', true);           → además le suena en el móvil (solo si es importante)
--               select privado.chio_decir('texto', false, <nota>);  → contesta a una nota suya y la da por atendida
-- Lo que escribe Chio sigue llegando a rec_notas (de 'Chio', para 'Claude', «👑 CHIO…»), como hasta ahora.
-- Cambia: public.chio_hacer (agenda con alarma, conversación, «chat_leido»). Nueva: public.chio_chat(p_k).
-- DESHACER: select cron.unschedule('chio-agenda-reloj'); drop trigger chio_chat_nota on public.rec_notas;
--   drop trigger chio_chat_pend on privado.chio_pendientes; volver a aplicar chio_hacer de sql/69. La tabla puede quedarse.

alter table privado.chio_agenda add column if not exists avisado timestamptz;
update privado.chio_agenda set avisado = now()
 where avisado is null and fecha is not null and fecha <= public._hoy();   -- lo ya pasado no suena de golpe

create table if not exists privado.chio_chat (
  id bigserial primary key,
  ts timestamptz not null default now(),
  de text not null check (de in ('chio', 'claude')),
  texto text not null,
  nota bigint,
  pendiente bigint,
  urgente boolean not null default false,
  leido timestamptz
);
alter table privado.chio_chat enable row level security;
comment on table privado.chio_chat is 'Conversación de Chio con Claude en su panel. Claude escribe con privado.chio_decir().';

-- Alarma de la agenda
create or replace function privado.chio_agenda_reloj()
returns int
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare a record; n int := 0;
begin
  for a in
    select g.id, g.texto, g.hora from privado.chio_agenda g
     where g.hecho is null and g.avisado is null and g.fecha is not null
       and ((g.fecha::text || ' ' || case when g.hora ~ '^([01]\d|2[0-3]):[0-5]\d$' then g.hora else '09:00' end)::timestamp
             at time zone 'Europe/Madrid') between now() - interval '3 hours' and now()
     order by g.id
  loop
    update privado.chio_agenda set avisado = now() where id = a.id;
    begin
      perform privado.avisar('chio', '⏰ Agenda' || coalesce(' · ' || a.hora, '') || ': ' || a.texto, true);
    exception when others then null; end;
    n := n + 1;
  end loop;
  return n;
end $fn$;
revoke all on function privado.chio_agenda_reloj() from public, anon, authenticated;

select cron.unschedule('chio-agenda-reloj') where exists (select 1 from cron.job where jobname = 'chio-agenda-reloj');
select cron.schedule('chio-agenda-reloj', '* * * * *', $$select privado.chio_agenda_reloj()$$);

-- Lo que Claude le deja (decisión, aviso, info) entra en la conversación
create or replace function privado.chio_chat_de_pend()
returns trigger
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
begin
  begin
    if new.tipo in ('decision', 'aviso', 'info') then
      insert into privado.chio_chat (de, texto, pendiente, urgente)
      values ('claude', left(new.titulo || coalesce(E'\n' || new.detalle, ''), 2000), new.id, new.urgente);
    end if;
  exception when others then null; end;
  return new;
end $fn$;
drop trigger if exists chio_chat_pend on privado.chio_pendientes;
create trigger chio_chat_pend after insert on privado.chio_pendientes for each row execute function privado.chio_chat_de_pend();

-- Lo que Claude contesta a una nota de Chio entra en la conversación
create or replace function privado.chio_chat_de_nota()
returns trigger
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
begin
  begin
    if new.de = 'Chio' and new.para = 'Claude' and new.respuesta is not null and new.respuesta is distinct from old.respuesta then
      insert into privado.chio_chat (de, texto, nota) values ('claude', left(new.respuesta, 2000), new.id);
    end if;
  exception when others then null; end;
  return new;
end $fn$;
drop trigger if exists chio_chat_nota on public.rec_notas;
create trigger chio_chat_nota after update of respuesta on public.rec_notas for each row execute function privado.chio_chat_de_nota();

-- PARA CLAUDE: escribirle a Chio en la conversación
create or replace function privado.chio_decir(p_texto text, p_urgente boolean default false, p_nota bigint default null)
returns bigint
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare v bigint; t text := left(btrim(coalesce(p_texto, '')), 2000);
begin
  if t = '' then raise exception 'falta_texto'; end if;
  if p_nota is not null then
    update rec_notas set respuesta = t, respondido = now(), respondido_por = 'Claude',
           hecho = coalesce(hecho, now()), hecho_por = coalesce(hecho_por, 'Claude')
     where id = p_nota and de = 'Chio' and para = 'Claude';
    if not found then raise exception 'nota_no_existe'; end if;
    select max(id) into v from privado.chio_chat where nota = p_nota and de = 'claude';
    if coalesce(p_urgente, false) and v is not null then update privado.chio_chat set urgente = true where id = v; end if;
  else
    insert into privado.chio_chat (de, texto, urgente) values ('claude', t, coalesce(p_urgente, false)) returning id into v;
  end if;
  if coalesce(p_urgente, false) then
    begin perform privado.avisar('chio', '💬 Claude: ' || left(t, 300), true); exception when others then null; end;
  end if;
  return v;
end $fn$;
revoke all on function privado.chio_decir(text, boolean, bigint) from public, anon, authenticated;

-- Lectura de la conversación (los últimos 80 mensajes)
create or replace function public.chio_chat(p_k text)
returns jsonb
language plpgsql stable security definer
set search_path to 'public', 'privado'
as $fn$
begin
  perform _chio(p_k);
  return jsonb_build_object(
    'sin_leer', (select count(*) from privado.chio_chat c where c.de = 'claude' and c.leido is null),
    'mensajes', (select coalesce(jsonb_agg(q.x order by q.id), '[]') from (
        select c.id, jsonb_build_object('id', c.id, 'ts', c.ts, 'de', c.de, 'texto', c.texto, 'urgente', c.urgente,
                 'nuevo', (c.de = 'claude' and c.leido is null),
                 'visto', case when c.de = 'chio' and c.nota is not null then (select n.hecho is not null from rec_notas n where n.id = c.nota) end,
                 'pend', case when c.de = 'claude' and c.pendiente is not null then
                           (select jsonb_build_object('id', p.id, 'tipo', p.tipo, 'abierto', p.hecho is null) from privado.chio_pendientes p where p.id = c.pendiente) end) x
          from privado.chio_chat c order by c.id desc limit 80) q));
end $fn$;

create or replace function public.chio_hacer(p_k text, p_que text, p jsonb default '{}'::jsonb)
returns jsonb
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare
  yo equipo; v_id bigint := nullif(p->>'id', '')::bigint; v_txt text := nullif(btrim(coalesce(p->>'texto', '')), '');
  r privado.chio_pendientes; v_resp text; v_n int; v_f date; v_h text;
begin
  yo := _chio(p_k);
  if p_que = 'agenda_nueva' then
    if v_txt is null then return jsonb_build_object('ok', false, 'motivo', 'vacio'); end if;
    v_h := nullif(left(coalesce(p->>'hora', ''), 5), '');
    v_f := coalesce(nullif(p->>'fecha', '')::date, case when v_h is not null then _hoy() end);   -- solo hora = hoy
    insert into privado.chio_agenda (fecha, hora, texto, avisado)
    values (v_f, v_h, left(v_txt, 300),
            case when v_f is not null and ((v_f::text || ' ' || case when v_h ~ '^([01]\d|2[0-3]):[0-5]\d$' then v_h else '09:00' end)::timestamp
                       at time zone 'Europe/Madrid') <= now() then now() end)                     -- hora ya pasada: no suena
    returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id);

  elsif p_que = 'agenda_hecha' then
    update privado.chio_agenda set hecho = case when coalesce((p->>'si')::boolean, true) then now() end where id = v_id;
    return jsonb_build_object('ok', found);

  elsif p_que = 'decir' then              -- una tarea, un aviso o una decisión para Claude
    if v_txt is null then return jsonb_build_object('ok', false, 'motivo', 'vacio'); end if;
    insert into rec_notas (de, para, texto, importante, tipo) values ('Chio', 'Claude', '👑 CHIO (desde su panel): ' || left(v_txt, 1200), true, 'aviso') returning id into v_id;
    insert into privado.chio_chat (de, texto, nota) values ('chio', left(v_txt, 1200), v_id);
    return jsonb_build_object('ok', true, 'id', v_id);

  elsif p_que = 'chat_leido' then
    update privado.chio_chat set leido = now() where de = 'claude' and leido is null;
    return jsonb_build_object('ok', true);

  elsif p_que = 'pendiente' then          -- contestar o dar por hecho algo que le dejó Claude
    select * into r from privado.chio_pendientes where id = v_id;
    if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
    if r.hecho is not null then return jsonb_build_object('ok', true, 'ya', true); end if;
    v_resp := concat_ws(' · ', case p->>'accion' when 'si' then 'Sí' when 'no' then 'No' when 'hecho' then 'Hecho' when 'visto' then 'Visto' end, v_txt);
    if coalesce(v_resp, '') = '' then v_resp := 'Visto'; end if;
    update privado.chio_pendientes set hecho = now(), respuesta = v_resp where id = v_id;
    if r.tipo in ('decision', 'aviso', 'info') then
      insert into privado.chio_chat (de, texto, pendiente) values ('chio', v_resp, v_id);
    end if;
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

revoke all on function public.chio_chat(text) from public;
grant execute on function public.chio_chat(text), public.chio_hacer(text, text, jsonb) to anon, authenticated, service_role;
