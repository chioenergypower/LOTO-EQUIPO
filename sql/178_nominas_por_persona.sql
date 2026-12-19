-- 178 · Panel nuevo, fase 3 (19/12): «Nóminas» con un espacio por persona (nóminas, contratos, IBAN, aviso de pago).
-- Tablas NUEVAS en privado (no toca equipo ni nada de lo que ya hay). Solo Chio lee y escribe desde su panel;
-- Claude recepción y el robot del correo suben nóminas y guardan IBAN con funciones privadas.
create table if not exists privado.nom_personas (
  id text primary key, nombre text not null, puesto text, equipo_id text, activo boolean not null default true, orden int not null default 50,
  iban text, iban_titular text, iban_actualizado timestamptz, iban_por text, creado timestamptz not null default now());
create table if not exists privado.nom_docs (
  id bigserial primary key, persona text not null references privado.nom_personas(id), tipo text not null check (tipo in ('nomina', 'contrato', 'otro')),
  titulo text not null, mes text check (mes is null or mes ~ '^\d{4}-\d{2}$'), importe numeric, nombre_archivo text not null, mime text not null default 'application/pdf',
  b64 text not null, creado timestamptz not null default now(), subido_por text, oculto timestamptz);
create index if not exists nom_docs_persona on privado.nom_docs (persona, creado desc);
alter table privado.nom_personas enable row level security;
alter table privado.nom_docs enable row level security;
revoke all on privado.nom_personas, privado.nom_docs from anon, authenticated;

insert into privado.nom_personas (id, nombre, puesto, equipo_id, orden) values
  ('yudi', 'Yudi', 'Limpieza', 'yudi', 10), ('julieta', 'Julieta', 'Limpieza', 'julieta', 20),
  ('alejandro', 'Alejandro', 'Gerente', null, 1), ('chio', 'Chio', 'Administración', 'chio', 2)
on conflict (id) do nothing;

create or replace function privado.iban_ok(p text) returns text language plpgsql immutable as $f$
declare s text := upper(regexp_replace(coalesce(p, ''), '[\s-]', '', 'g')); r text; c text; m int := 0; i int;
begin
  if s !~ '^[A-Z]{2}\d{2}[A-Z0-9]{10,30}$' then return null; end if;
  r := substr(s, 5) || substr(s, 1, 4);
  for i in 1..length(r) loop
    c := substr(r, i, 1);
    if c ~ '[A-Z]' then c := (ascii(c) - 55)::text; end if;
    m := ((m::text || c)::bigint % 97)::int;
  end loop;
  return case when m = 1 then s end;
end $f$;

create or replace function privado.nom_mes_texto(p text) returns text language sql immutable as $f$
  select (array['enero','febrero','marzo','abril','mayo','junio','julio','agosto','septiembre','octubre','noviembre','diciembre'])[substr(p, 6, 2)::int] || ' ' || substr(p, 1, 4) $f$;

create or replace function privado.nom_iban_tapado(p text) returns text language sql immutable as $f$
  select case when p is null then null else substr(p, 1, 4) || ' •••• •••• ' || right(p, 4) end $f$;

-- Para Claude recepción / el robot: guardar IBAN y subir nóminas o contratos (no las ve nadie más que Chio)
create or replace function privado.nom_iban_guardar(p_persona text, p_iban text, p_titular text default null, p_por text default 'claude')
returns jsonb language plpgsql security definer set search_path = public, privado as $f$
declare v text := privado.iban_ok(p_iban);
begin
  if v is null then return jsonb_build_object('ok', false, 'motivo', 'iban_no_valido'); end if;
  update privado.nom_personas set iban = v, iban_titular = nullif(trim(p_titular), ''), iban_actualizado = now(), iban_por = p_por where id = p_persona;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'persona'); end if;
  return jsonb_build_object('ok', true, 'iban', privado.nom_iban_tapado(v));
end $f$;

create or replace function privado.nom_doc_subir(p_persona text, p_tipo text, p_titulo text, p_nombre text, p_b64 text,
  p_mes text default null, p_importe numeric default null, p_mime text default 'application/pdf', p_por text default 'claude')
returns jsonb language plpgsql security definer set search_path = public, privado as $f$
declare i bigint;
begin
  if not exists (select 1 from privado.nom_personas where id = p_persona) then return jsonb_build_object('ok', false, 'motivo', 'persona'); end if;
  if p_tipo not in ('nomina', 'contrato', 'otro') or coalesce(trim(p_titulo), '') = '' or coalesce(p_b64, '') = '' then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  if length(p_b64) > 11000000 then return jsonb_build_object('ok', false, 'motivo', 'grande'); end if;
  if p_mime not in ('application/pdf', 'image/jpeg', 'image/png') then return jsonb_build_object('ok', false, 'motivo', 'tipo'); end if;
  insert into privado.nom_docs (persona, tipo, titulo, mes, importe, nombre_archivo, mime, b64, subido_por)
  values (p_persona, p_tipo, trim(p_titulo), p_mes, p_importe, coalesce(nullif(trim(p_nombre), ''), 'documento.pdf'), p_mime, p_b64, p_por) returning id into i;
  if p_tipo = 'nomina' and p_mes is not null and p_importe is not null and exists (select 1 from equipo where id = p_persona) then
    insert into privado.chio_nominas (persona, mes, nomina, nota) values (p_persona, p_mes, round(p_importe, 2), 'Subida con su PDF')
    on conflict (persona, mes) do update set nomina = excluded.nomina, actualizado = now();
  end if;
  return jsonb_build_object('ok', true, 'id', i);
end $f$;
revoke all on function privado.nom_iban_guardar(text, text, text, text), privado.nom_doc_subir(text, text, text, text, text, text, numeric, text, text) from public, anon, authenticated;

-- Panel de Chio
create or replace function public.chio_nominas_ver(p_k text)
returns jsonb language plpgsql stable security definer set search_path = public, privado as $f$
begin
  perform _chio(p_k);
  return jsonb_build_object('mes_actual', to_char(_hoy(), 'YYYY-MM'), 'personas', (select coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id, 'nombre', p.nombre, 'puesto', p.puesto, 'activo', p.activo, 'en_equipo', p.equipo_id is not null,
      'iban', privado.nom_iban_tapado(p.iban), 'iban_titular', p.iban_titular, 'iban_cuando', p.iban_actualizado,
      'nominas', (select coalesce(jsonb_agg(jsonb_build_object('mes', n.mes, 'importe', n.nomina, 'nota', n.nota,
                     'pagado', exists (select 1 from privado.chio_pagos g where g.persona = n.persona and g.mes = n.mes and g.anulado is null),
                     'avisado', exists (select 1 from privado.chio_pendientes c where c.origen = 'nominas:' || n.persona || ':' || n.mes and c.oculto is null))
                     order by n.mes desc), '[]'::jsonb) from privado.chio_nominas n where n.persona = coalesce(p.equipo_id, p.id)),
      'docs', (select coalesce(jsonb_agg(jsonb_build_object('id', d.id, 'tipo', d.tipo, 'titulo', d.titulo, 'mes', d.mes, 'importe', d.importe,
                     'nombre', d.nombre_archivo, 'creado', d.creado, 'kb', round(length(d.b64) * 3 / 4 / 1024.0)) order by d.mes desc nulls last, d.creado desc), '[]'::jsonb)
               from privado.nom_docs d where d.persona = p.id and d.oculto is null),
      'avisos', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'titulo', c.titulo, 'importe', c.importe, 'hecho', c.hecho, 'creado', c.creado) order by c.creado desc), '[]'::jsonb)
                 from privado.chio_pendientes c where c.origen like 'nominas:' || p.id || ':%' and c.oculto is null))
    order by p.activo desc, p.orden, p.nombre), '[]'::jsonb) from privado.nom_personas p));
end $f$;

create or replace function public.chio_nom_doc(p_k text, p_id bigint)
returns jsonb language plpgsql stable security definer set search_path = public, privado as $f$
declare d privado.nom_docs;
begin
  perform _chio(p_k);
  select * into d from privado.nom_docs where id = p_id and oculto is null;
  if not found then return jsonb_build_object('error', 'no_existe'); end if;
  return jsonb_build_object('nombre', d.nombre_archivo, 'mime', d.mime, 'b64', d.b64);
end $f$;

create or replace function public.chio_nom_hacer(p_k text, p_que text, p jsonb)
returns jsonb language plpgsql security definer set search_path = public, privado as $f$
declare v_p privado.nom_personas; v_mes text := p->>'mes'; v_imp numeric; v_id bigint; r jsonb;
begin
  perform _chio(p_k);
  if p_que = 'persona_nueva' then
    if coalesce(trim(p->>'nombre'), '') = '' then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
    insert into privado.nom_personas (id, nombre, puesto, orden)
    values (lower(regexp_replace(translate(trim(p->>'nombre'), 'áéíóúÁÉÍÓÚñÑüÜ', 'aeiouAEIOUnNuU'), '[^a-zA-Z0-9]+', '_', 'g')) || '_' || to_char(now(), 'MISS'), trim(p->>'nombre'), nullif(trim(p->>'puesto'), ''), 60);
    return jsonb_build_object('ok', true);
  end if;
  select * into v_p from privado.nom_personas where id = p->>'persona';
  if not found then return jsonb_build_object('ok', false, 'motivo', 'persona'); end if;
  if p_que = 'activo' then
    update privado.nom_personas set activo = coalesce((p->>'si')::boolean, true) where id = v_p.id;
    return jsonb_build_object('ok', true);
  elsif p_que = 'iban' then
    return privado.nom_iban_guardar(v_p.id, p->>'iban', p->>'titular', 'chio');
  elsif p_que = 'ver_iban' then
    return jsonb_build_object('ok', true, 'iban', v_p.iban, 'titular', v_p.iban_titular);
  elsif p_que = 'subir' then
    return privado.nom_doc_subir(v_p.id, p->>'tipo', p->>'titulo', p->>'nombre', p->>'b64', nullif(p->>'mes', ''), (nullif(p->>'importe', ''))::numeric, coalesce(p->>'mime', 'application/pdf'), 'chio');
  elsif p_que = 'quitar_doc' then
    update privado.nom_docs set oculto = now() where id = (p->>'id')::bigint and persona = v_p.id and oculto is null;
    return jsonb_build_object('ok', found);
  elsif p_que = 'avisar_pago' then
    if v_mes is null or v_mes !~ '^\d{4}-\d{2}$' then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
    v_imp := coalesce((nullif(p->>'importe', ''))::numeric, (select n.nomina from privado.chio_nominas n where n.persona = coalesce(v_p.equipo_id, v_p.id) and n.mes = v_mes));
    if v_imp is null or v_imp <= 0 then return jsonb_build_object('ok', false, 'motivo', 'importe'); end if;
    if exists (select 1 from privado.chio_pendientes c where c.origen = 'nominas:' || v_p.id || ':' || v_mes and c.oculto is null and c.hecho is null) then
      return jsonb_build_object('ok', false, 'motivo', 'ya_avisado');
    end if;
    insert into privado.chio_pendientes (tipo, titulo, detalle, importe, urgente, origen)
    values ('pago', 'Nómina de ' || privado.nom_mes_texto(v_mes) || ' de ' || v_p.nombre || ' · Loto Nevada',
            'Pendiente de pagar. ' || case when v_p.iban is null then 'Falta su IBAN.' else 'IBAN guardado en su ficha de Nóminas.' end,
            round(v_imp, 2), false, 'nominas:' || v_p.id || ':' || v_mes) returning id into v_id;
    insert into rec_notas (de, para, texto, importante, tipo)
    values ('Chio', 'claude', '💶 NÓMINA PENDIENTE DE PAGO · ' || v_p.nombre || ' · ' || privado.nom_mes_texto(v_mes) || ' · ' || to_char(v_imp, 'FM999G990D00') || ' €. ' ||
            case when v_p.iban is null then 'Falta su IBAN: pídeselo y guárdalo con privado.nom_iban_guardar. ' else 'El IBAN está en privado.nom_personas. ' end ||
            'Déjala preparada para que Chio firme la transferencia (Santander lo firma ella) y avísale. Ya está en su pestaña Pagos (#' || v_id || ').', true, 'nota');
    return jsonb_build_object('ok', true, 'id', v_id, 'importe', round(v_imp, 2), 'sin_iban', v_p.iban is null);
  end if;
  return jsonb_build_object('ok', false, 'motivo', 'que');
end $f$;
revoke all on function public.chio_nominas_ver(text), public.chio_nom_doc(text, bigint), public.chio_nom_hacer(text, text, jsonb) from public;
grant execute on function public.chio_nominas_ver(text), public.chio_nom_doc(text, bigint), public.chio_nom_hacer(text, text, jsonb) to anon, authenticated;
