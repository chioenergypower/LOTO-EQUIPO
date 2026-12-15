-- sql/143 · Chio 15/12/2026: «¿Está todo repuesto?» al terminar un piso y lista «👕 Falta por llevar».
-- Lo que falta (toallas, nórdico, trapo, cafetera…) se apunta al terminar o en cualquier momento, sale en Limpieza a todo el que
-- trabaje (hoy y los días siguientes) hasta que alguien lo tache, y Recepción recibe el aviso.
-- Va en su propia tabla y NO en reposiciones: la ropa de lavandería no es un gasto del propietario ni tiene precio.
-- Deshacer: drop de las 3 funciones; la tabla se puede dejar.

create table if not exists privado.faltas (
  id bigserial primary key,
  apartamento text not null references public.apartamentos(id),
  objeto text not null,
  cantidad int not null default 1 check (cantidad between 1 and 50),
  por text,
  ts timestamptz not null default now(),
  hecho timestamptz,
  hecho_por text
);
alter table privado.faltas enable row level security;
revoke all on privado.faltas from public, anon, authenticated;

create or replace function public.falta_apuntar(p_k text, p_apartamento text, p_items jsonb)
returns jsonb language plpgsql security definer set search_path to 'public','privado' as $f$
declare yo equipo; it jsonb; n int := 0; txt text := ''; o text; c int;
begin
  yo := _quien(p_k);
  if not exists (select 1 from apartamentos where id = p_apartamento) then raise exception 'piso_no_valido'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 or jsonb_array_length(p_items) > 20 then raise exception 'sin_cosas'; end if;
  for it in select * from jsonb_array_elements(p_items) loop
    o := nullif(left(trim(coalesce(it->>'objeto','')), 80), '');
    c := least(greatest(coalesce((it->>'cantidad')::int, 1), 1), 50);
    continue when o is null;
    insert into privado.faltas(apartamento, objeto, cantidad, por) values (p_apartamento, o, c, yo.nombre);
    n := n + 1; txt := txt || case when txt = '' then '' else ', ' end || c || ' ' || o;
  end loop;
  if n = 0 then raise exception 'sin_cosas'; end if;
  insert into mensajes(de, para, apartamento, texto) values ('sistema', 'recepcion', p_apartamento,
    upper(p_apartamento) || ': 👕 falta por llevar: ' || txt || ' (lo apuntó ' || yo.nombre || '). Queda en la lista de Limpieza hasta que lo tachen.');
  return jsonb_build_object('ok', true, 'apuntadas', n);
end $f$;

create or replace function public.faltas_lista(p_k text)
returns jsonb language plpgsql stable security definer set search_path to 'public','privado' as $f$
declare yo equipo; h date := _hoy();
begin
  yo := _quien(p_k);
  return coalesce((select jsonb_agg(jsonb_build_object('id', f.id, 'apartamento', f.apartamento, 'objeto', f.objeto, 'cantidad', f.cantidad, 'por', f.por,
            'dia', (f.ts at time zone 'Europe/Madrid')::date, 'de_hoy', (f.ts at time zone 'Europe/Madrid')::date = h,
            'hecho', f.hecho is not null, 'hecho_por', f.hecho_por) order by f.hecho is not null, f.apartamento, f.ts)
    from privado.faltas f where f.hecho is null or (f.hecho at time zone 'Europe/Madrid')::date = h), '[]'::jsonb);
end $f$;

create or replace function public.falta_hecha(p_k text, p_id bigint, p_hecho boolean default true)
returns jsonb language plpgsql security definer set search_path to 'public','privado' as $f$
declare yo equipo;
begin
  yo := _quien(p_k);
  update privado.faltas set hecho = case when coalesce(p_hecho, true) then now() end, hecho_por = case when coalesce(p_hecho, true) then yo.nombre end where id = p_id;
  if not found then raise exception 'no_existe'; end if;
  return jsonb_build_object('ok', true);
end $f$;

revoke all on function public.falta_apuntar(text,text,jsonb), public.faltas_lista(text), public.falta_hecha(text,bigint,boolean) from public;
grant execute on function public.falta_apuntar(text,text,jsonb), public.faltas_lista(text), public.falta_hecha(text,bigint,boolean) to anon, authenticated;
