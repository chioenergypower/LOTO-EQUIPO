-- 85 · Panel de Chio: las preguntas de Claude y las decisiones del día (09/12/2026)
-- Pedido de Chio: «todas las decisiones que tenga aquí tomando a lo largo del día con Claude,
-- que me la vaya enviando siempre a mi panel».
-- · Una pregunta puede llevar opciones (botones) y se puede contestar escribiendo.
-- · Claude recepción apunta también lo que ella decide hablando con él (privado.chio_decidido).
-- · El panel recibe la lista de decisiones (abiertas y de los últimos 14 días).
-- No borra nada. Columna nueva: privado.chio_pendientes.opciones.

alter table privado.chio_pendientes add column if not exists opciones text[];
comment on column privado.chio_pendientes.opciones is 'Solo en tipo decision: de 2 a 4 respuestas posibles que salen como botones en el panel de Chio. Vacío = Sí / No.';

-- Preguntarle algo a Chio en su panel (con o sin opciones).
create or replace function privado.chio_pregunta(p_pregunta text, p_detalle text default null, p_opciones text[] default null,
                                                 p_urgente boolean default false, p_piso text default null)
returns bigint language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v bigint; o text[];
begin
  v := privado.para_chio('decision', p_pregunta, p_detalle, p_urgente, null, null, p_piso);
  select array_agg(left(btrim(x.t), 40) order by x.n) into o
    from unnest(coalesce(p_opciones, '{}'::text[])) with ordinality x(t, n) where btrim(coalesce(x.t, '')) <> '';
  if coalesce(array_length(o, 1), 0) between 2 and 4 then
    update privado.chio_pendientes set opciones = o where id = v;
  end if;
  return v;
end $f$;

-- Apuntar una decisión que Chio ya ha tomado hablando con Claude (fuera del panel).
-- Con p_id (o si hay una pregunta abierta con ese mismo texto) cierra esa pregunta con su respuesta;
-- si no, la deja apuntada ya contestada. No suena ni deja punto: ella ya lo sabe.
create or replace function privado.chio_decidido(p_pregunta text, p_respuesta text, p_detalle text default null,
                                                 p_piso text default null, p_id bigint default null, p_cuando timestamptz default null)
returns bigint language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v bigint := p_id; t text := left(btrim(coalesce(p_pregunta, '')), 120);
        r text := left(btrim(coalesce(p_respuesta, '')), 600); c timestamptz := least(coalesce(p_cuando, now()), now());
begin
  if r = '' then raise exception 'falta_respuesta'; end if;
  if v is null then
    if t = '' then raise exception 'falta_pregunta'; end if;
    select id into v from privado.chio_pendientes where hecho is null and tipo = 'decision' and titulo = t order by id limit 1;
  end if;
  if v is not null then
    update privado.chio_pendientes set hecho = c, respuesta = r where id = v and tipo = 'decision' and hecho is null;
    if not found then
      if exists (select 1 from privado.chio_pendientes where id = v and tipo = 'decision') then return v; end if;  -- ya la contestó ella en el panel
      raise exception 'no_existe';
    end if;
  else
    insert into privado.chio_pendientes (tipo, titulo, detalle, piso, urgente, origen, creado, hecho, respuesta)
    values ('decision', t, nullif(btrim(coalesce(p_detalle, '')), ''), p_piso, false, 'Claude', c, c, r) returning id into v;
    update privado.chio_chat set ts = c where pendiente = v and de = 'claude';
  end if;
  update privado.chio_chat set leido = coalesce(leido, now()) where pendiente = v and de = 'claude';
  insert into privado.chio_chat (ts, de, texto, pendiente) values (c, 'chio', r, v);
  return v;
end $f$;

revoke all on function privado.chio_pregunta(text, text, text[], boolean, text) from public, anon, authenticated;
revoke all on function privado.chio_decidido(text, text, text, text, bigint, timestamptz) from public, anon, authenticated;
grant execute on function privado.chio_pregunta(text, text, text[], boolean, text) to service_role;
grant execute on function privado.chio_decidido(text, text, text, text, bigint, timestamptz) to service_role;

-- La conversación del panel: cada pregunta lleva sus opciones y va aparte la lista de decisiones.
create or replace function public.chio_chat(p_k text)
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado'
as $function$
begin
  perform _chio(p_k);
  return jsonb_build_object(
    'sin_leer', (select count(*) from privado.chio_chat c where c.de = 'claude' and c.leido is null),
    'hoy', _hoy(),
    'decisiones', (select coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'ts', p.creado, 'pregunta', p.titulo, 'detalle', p.detalle, 'piso', p.piso,
                            'urgente', p.urgente, 'opciones', p.opciones, 'abierto', p.hecho is null, 'respuesta', p.respuesta, 'cuando', p.hecho,
                            'dia', (coalesce(p.hecho, p.creado) at time zone 'Europe/Madrid')::date)
                          order by (p.hecho is null) desc, coalesce(p.hecho, p.creado) desc, p.id desc), '[]')
                     from privado.chio_pendientes p
                    where p.tipo = 'decision' and (p.hecho is null or p.hecho > now() - interval '14 days')),
    'mensajes', (select coalesce(jsonb_agg(q.x order by q.id), '[]') from (
        select c.id, jsonb_build_object('id', c.id, 'ts', c.ts, 'de', c.de, 'texto', c.texto, 'urgente', c.urgente,
                 'nuevo', (c.de = 'claude' and c.leido is null),
                 'visto', case when c.de = 'chio' and c.nota is not null then (select n.hecho is not null from rec_notas n where n.id = c.nota) end,
                 'pend', case when c.de = 'claude' and c.pendiente is not null then
                           (select jsonb_build_object('id', p.id, 'tipo', p.tipo, 'abierto', p.hecho is null, 'opciones', p.opciones) from privado.chio_pendientes p where p.id = c.pendiente) end) x
          from privado.chio_chat c order by c.id desc limit 80) q));
end $function$;

-- chio_panel: las pendientes llevan sus opciones. chio_hacer: una decisión no se cierra vacía.
do $do$
declare d text; n text;
begin
  d := pg_get_functiondef('public.chio_panel(text)'::regprocedure);
  n := replace(d, $a$'enlace', c.enlace) order by c.urgente desc$a$, $a$'enlace', c.enlace, 'opciones', c.opciones) order by c.urgente desc$a$);
  if n = d then raise exception 'chio_panel: no encuentro el trozo de pendientes'; end if;
  execute n;

  d := pg_get_functiondef('public.chio_hacer(text,text,jsonb)'::regprocedure);
  n := replace(d, $a$if coalesce(v_resp, '') = '' then v_resp := 'Visto'; end if;$a$,
$a$if coalesce(v_resp, '') = '' then
      if r.tipo = 'decision' then return jsonb_build_object('ok', false, 'motivo', 'vacio'); end if;
      v_resp := 'Visto';
    end if;
    v_resp := left(v_resp, 1200);$a$);
  if n = d then raise exception 'chio_hacer: no encuentro el trozo de la respuesta'; end if;
  execute n;
end $do$;
