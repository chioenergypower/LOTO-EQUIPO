-- 87 · Panel de Chio: pestaña «Compra» (09/12/2026)
-- Pedido de Chio: ver en su panel todo lo que va faltando (lo que apuntan en las apps), separado en
-- cosas de casa (Amazon), productos de limpieza (Carrefour) y material del taller, y que la lista
-- salga en ROJO cuando haya muchas cosas.
-- La lista sigue siendo la tabla `material` (sin comprar = comprado vacío). No borra nada.
-- Columna nueva: material.categoria (vacía = se deduce sola). Ajuste nuevo: `compra` → {"muchas": 8}.

alter table public.material add column if not exists categoria text;
do $d$ begin
  if not exists (select 1 from pg_constraint where conname = 'material_categoria_ok') then
    alter table public.material add constraint material_categoria_ok check (categoria is null or categoria in ('casa', 'limpieza', 'taller', 'otros'));
  end if;
end $d$;
comment on column public.material.categoria is 'casa (Amazon), limpieza (Carrefour), taller (material y herramientas) u otros. Vacía = privado.compra_categoria la deduce del texto y de quién lo apuntó.';

insert into ajustes (clave, valor) values ('compra', '{"muchas": 8}') on conflict (clave) do nothing;

create or replace function privado.compra_categoria(p_texto text, p_persona text default null)
returns text language sql immutable as $f$
  select case
    when privado.compra_tienda(p_texto) = 'Carrefour' then 'limpieza'
    when p_texto ~* '(pieza|tornill|\mtaco|broca|silicona|masilla|pintura|brocha|rodillo|cinta americana|cable|enchufe|interruptor|cerradura|bomb[ií]n|bisagra|grifo|cisterna|latiguillo|tubo|\mcodo|junta|radiador|termostato|v[aá]lvula|herramienta|martillo|destornillador|taladro|sierra|lija|pegamento|clavo|candado|alicate|ferreter|madera|tablero|azulejo|lechada|yeso|escalera|regleta|cemento|tuerca|arandela|manilla|pomo|persiana|mampara|sif[oó]n|flexo|fusible|diferencial|caldera)' then 'taller'
    when privado.compra_tienda(p_texto) = 'Amazon' then 'casa'
    when p_persona in ('jose_luis', 'jose_matador') then 'taller'
    else 'otros' end
$f$;

-- La lista para el panel: lo que falta (por categoría) y lo comprado en los últimos 14 días.
create or replace function public.chio_compra(p_k text)
returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
begin
  perform _chio(p_k);
  return jsonb_build_object(
    'muchas', coalesce((select (valor->>'muchas')::int from ajustes where clave = 'compra'), 8),
    'lista', (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'texto', m.texto,
                 'categoria', coalesce(m.categoria, privado.compra_categoria(m.texto, m.persona)),
                 'quien', coalesce((select e.nombre from equipo e where e.id = m.persona), m.persona),
                 'creado', m.creado, 'dias', _hoy() - (m.creado at time zone 'Europe/Madrid')::date) order by m.creado), '[]')
                from material m where m.comprado is null),
    'comprados', (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'texto', m.texto,
                 'categoria', coalesce(m.categoria, privado.compra_categoria(m.texto, m.persona)), 'comprado', m.comprado) order by m.comprado desc), '[]')
                from material m where m.comprado > now() - interval '14 days'));
end $f$;

-- Lo que Chio hace en la pestaña: marcar comprado (o deshacerlo), apuntar algo nuevo, cambiarlo de sitio.
create or replace function public.chio_compra_hacer(p_k text, p_que text, p jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v_id bigint := nullif(p->>'id', '')::bigint; v_txt text := left(nullif(btrim(coalesce(p->>'texto', '')), ''), 200);
        v_cat text := nullif(p->>'categoria', '');
begin
  perform _chio(p_k);
  if v_cat is not null and v_cat not in ('casa', 'limpieza', 'taller', 'otros') then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  if p_que = 'comprado' then
    update material set comprado = case when coalesce((p->>'si')::boolean, true) then coalesce(comprado, now()) end where id = v_id;
    return jsonb_build_object('ok', found);
  elsif p_que = 'nueva' then
    if v_txt is null then return jsonb_build_object('ok', false, 'motivo', 'vacio'); end if;
    insert into material (texto, persona, categoria) values (v_txt, 'chio', v_cat) returning id into v_id;
    return jsonb_build_object('ok', true, 'id', v_id);
  elsif p_que = 'categoria' then
    if v_cat is null then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
    update material set categoria = v_cat where id = v_id;
    return jsonb_build_object('ok', found);
  end if;
  raise exception 'no_se_que' using errcode = 'P0001';
end $f$;

revoke all on function public.chio_compra(text) from public, anon;
revoke all on function public.chio_compra_hacer(text, text, jsonb) from public, anon;
grant execute on function public.chio_compra(text), public.chio_compra_hacer(text, text, jsonb) to anon, authenticated;

-- chio_panel: la lista lleva su categoría y el panel sabe cuántas cosas son «muchas».
do $do$
declare d text; n text;
begin
  d := pg_get_functiondef('public.chio_panel(text)'::regprocedure);
  n := replace(d, $a$'compra', j_comp,$a$, $a$'compra', j_comp, 'compra_muchas', coalesce((select (a.valor->>'muchas')::int from ajustes a where a.clave = 'compra'), 8),$a$);
  if n = d then raise exception 'chio_panel: no encuentro la salida de la compra'; end if;
  execute n;
end $do$;
