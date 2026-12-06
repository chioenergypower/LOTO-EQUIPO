-- 17 · Entrar en la app con un código de 6 cifras (06/12/2026)
-- ESTADO: APLICADO el 06/12/2026 con el OK de Chio («Sí, prepárala»). Migración acceso_por_codigo_20261206.
--
-- Para qué: un móvil que no tiene guardado el enlace personal no podía entrar, y el enlace
-- lleva la clave, así que no se puede mandar por un chat. Con esto la clave no viaja por ningún chat:
--   1) El móvil inventa un código de 6 cifras y un secreto largo que NO sale del móvil. Guarda aquí
--      el código y solo la huella (sha256) del secreto.
--   2) La persona dice el código (el código solo no sirve para nada).
--   3) Quien administra lo autoriza A MANO para una persona:  select privado.acceso_autorizar('123456','chio');
--   4) El móvil, que es el único que tiene el secreto, recoge su clave una sola vez.
-- Seguros: caduca a los 30 minutos, un solo uso, como mucho 30 códigos vivos a la vez,
-- y autorizar solo se puede desde la base (no desde internet).
-- Para apagarlo: revoke execute on function public.acceso_pedir(text,text), public.acceso_recoger(text,text) from anon;

create table if not exists privado.acceso_codigo (
  codigo        text primary key check (codigo ~ '^[0-9]{6}$'),
  secreto_hash  text not null,
  creado        timestamptz not null default now(),
  persona       text references public.equipo(id),
  autorizado    timestamptz,
  recogido      timestamptz
);
alter table privado.acceso_codigo enable row level security;
revoke all on privado.acceso_codigo from anon, authenticated;

create or replace function public.acceso_pedir(p_codigo text, p_secreto text)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
begin
  if p_codigo is null or p_codigo !~ '^[0-9]{6}$' or length(coalesce(p_secreto, '')) not between 32 and 100 then
    return jsonb_build_object('error', 'datos');
  end if;
  if (select count(*) from privado.acceso_codigo where creado > now() - interval '30 minutes') >= 30 then
    return jsonb_build_object('error', 'ocupado');
  end if;
  insert into privado.acceso_codigo as a (codigo, secreto_hash)
  values (p_codigo, encode(sha256(convert_to(p_secreto, 'UTF8')), 'hex'))
  on conflict (codigo) do update
     set secreto_hash = excluded.secreto_hash, creado = now(), persona = null, autorizado = null, recogido = null
   where a.creado < now() - interval '30 minutes';
  if not found then return jsonb_build_object('error', 'repetido'); end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.acceso_recoger(p_codigo text, p_secreto text)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
declare f privado.acceso_codigo; k text;
begin
  select * into f from privado.acceso_codigo
   where codigo = p_codigo and creado > now() - interval '30 minutes' for update;
  if not found or f.secreto_hash <> encode(sha256(convert_to(coalesce(p_secreto, ''), 'UTF8')), 'hex') then
    return jsonb_build_object('estado', 'no');
  end if;
  if f.recogido is not null then return jsonb_build_object('estado', 'usado'); end if;
  if f.autorizado is null or f.persona is null then return jsonb_build_object('estado', 'espera'); end if;
  select clave into k from public.equipo where id = f.persona and activo;
  if k is null then return jsonb_build_object('estado', 'no'); end if;
  update privado.acceso_codigo set recogido = now() where codigo = p_codigo;
  return jsonb_build_object('estado', 'ok', 'k', k);
end $$;

-- Solo desde la base (quien administra). Devuelve un texto que dice qué ha pasado.
create or replace function privado.acceso_autorizar(p_codigo text, p_persona text)
returns text language plpgsql security definer set search_path = public, privado as $$
begin
  if not exists (select 1 from public.equipo where id = p_persona and activo) then
    return 'esa persona no existe o no está activa';
  end if;
  update privado.acceso_codigo set persona = p_persona, autorizado = now()
   where codigo = p_codigo and creado > now() - interval '30 minutes'
     and recogido is null and autorizado is null;
  if not found then return 'ese código no existe, ha caducado o ya se usó'; end if;
  return 'autorizado';
end $$;

revoke all on function public.acceso_pedir(text, text) from public;
revoke all on function public.acceso_recoger(text, text) from public;
revoke all on function privado.acceso_autorizar(text, text) from public, anon, authenticated;
grant execute on function public.acceso_pedir(text, text) to anon, authenticated;
grant execute on function public.acceso_recoger(text, text) to anon, authenticated;
