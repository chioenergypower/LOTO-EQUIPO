-- 39 · Lista de la compra («No hay» en las reposiciones, aviso y lista en Recepción) y hoja de ruta en la base · 06/12/2026 (pedido de Chio)
-- Aplicadas: lista_de_la_compra_20261206 y hoja_de_ruta_en_la_base_20261206. Solo funciones, un reloj diario y una fila de ajustes. No cambia tablas.
--  · Una reposición «pendiente de llevar» puede pasar a la lista de la compra («No hay»): se apunta en «material»
--    con el texto «<objeto> · para <piso>». Mientras esa línea siga sin comprar, la reposición sale como «en la lista de la compra».
--  · Cada cosa nueva en la lista avisa a Chio (al móvil cuando tenga canal; si no, mensaje a Claude recepción).
--  · Tienda orientativa: cosas de la casa → Amazon; productos de limpieza → Carrefour.

create or replace function privado.compra_tienda(p_texto text) returns text language sql immutable as $f$
  select case
    when p_texto ~* '(estropajo|bayeta|bolsas? de basura|lej[ií]a|fregasuelos|friegasuelos|amon[ií]aco|limpiacristales|papel higi|papel de cocina|rollo|jab[oó]n|gel |champ[uú]|lavavajillas|detergente|suavizante|guantes|fregona|mocho|escoba|recogedor|desengrasante|quitagrasas|multiusos|ambientador|pastillas|abrillantador|servilletas|c[aá]psulas|insecticida|vinagre|limpiador|antical)' then 'Carrefour'
    when p_texto ~* '(tostador|cafetera|secador|sart[eé]n|olla|cazo|plato|vaso|copa|taza|cubierto|tenedor|cuchar|cuchillo|tetera|hervidor|tendedero|plancha|microondas|bombilla|almohada|edred[oó]n|n[oó]rdico|s[aá]bana|funda|toalla|manta|colch[oó]n|cortina|l[aá]mpara|percha|espejo|alfombra|mando|pilas|batidora|exprimidor|escurridor|tabla de|abrelatas|sacacorchos|cubo|papelera|felpudo|aspirador)' then 'Amazon'
    else 'Otros' end
$f$;
revoke all on function privado.compra_tienda(text) from public, anon, authenticated;

-- Aviso de una cosa nueva en la lista. Nunca rompe el guardado.
create or replace function privado.compra_avisar(p_texto text) returns void
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare n int; txt text; r jsonb;
begin
  select count(*) into n from material where comprado is null;
  txt := '🛒 Lista de la compra: ' || p_texto || ' (' || privado.compra_tienda(p_texto) || '). Pendientes: ' || n || '.';
  begin r := privado.avisar('chio', txt, false); exception when others then r := '{}'; end;
  if coalesce(jsonb_array_length(r -> 'al_movil'), 0) = 0 then
    insert into mensajes(de, para, texto) values ('sistema', 'claude', txt || ' AVISAR A CHIO (todavía no tiene aviso al móvil).');
  end if;
exception when others then null;
end $f$;
revoke all on function privado.compra_avisar(text) from public, anon, authenticated;

-- Recordatorio diario si queda algo sin comprar
create or replace function privado.compra_recordar() returns text
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare n int; lista text; txt text; r jsonb;
begin
  select count(*), string_agg(texto, ' · ' order by creado) into n, lista from material where comprado is null;
  if n = 0 then return 'nada pendiente'; end if;
  txt := left('🛒 Lista de la compra: ' || n || ' sin comprar: ' || lista, 550);
  begin r := privado.avisar('chio', txt, false); exception when others then r := '{}'; end;
  if coalesce(jsonb_array_length(r -> 'al_movil'), 0) = 0 then
    insert into mensajes(de, para, texto) values ('sistema', 'claude', txt || ' · AVISAR A CHIO (todavía no tiene aviso al móvil).');
  end if;
  return txt;
end $f$;
revoke all on function privado.compra_recordar() from public, anon, authenticated;
select cron.schedule('compra-recordatorio-diario', '0 8 * * *', $c$select privado.compra_recordar()$c$);

-- Limpieza: «Falta en el almacén» avisa
create or replace function public.falta_material(p_k text, p_texto text) returns void
language plpgsql security definer set search_path to 'public' as $f$
declare yo equipo; v text;
begin
  yo := _quien(p_k);
  if length(trim(coalesce(p_texto, ''))) = 0 then raise exception 'falta_texto'; end if;
  v := left(trim(p_texto), 200);
  insert into material(texto, persona) values (v, yo.id);
  perform privado.compra_avisar(v);
end $f$;

-- Limpieza: «No hay» en una reposición pendiente → a la lista de la compra
create or replace function public.reposicion_no_hay(p_k text, p_id bigint) returns void
language plpgsql security definer set search_path to 'public' as $f$
declare yo equipo; r reposiciones; v text;
begin
  yo := _quien(p_k);
  select * into r from reposiciones where id = p_id and hecho is null;
  if not found then raise exception 'reposicion_no_existe'; end if;
  v := left(r.objeto || ' · para ' || coalesce(r.apartamento, 'almacén'), 200);
  update reposiciones set pendiente = true where id = p_id;
  if not exists (select 1 from material m where m.texto = v and m.comprado is null) then
    insert into material(texto, persona) values (v, yo.id);
    perform privado.compra_avisar(v);
  end if;
end $f$;
grant execute on function public.reposicion_no_hay(text, bigint) to anon, authenticated;

-- mi_dia: cada «pendiente de llevar» dice si está en la lista de la compra
do $t$
declare d text; v text;
begin
  select pg_get_functiondef('public.mi_dia(text)'::regprocedure) into d;
  v := $a$'llevar', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'apartamento', r.apartamento, 'objeto', r.objeto) order by r.creado)$a$;
  assert position(v in d) > 0, 'llevar';
  execute replace(d, v, $a$'llevar', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'apartamento', r.apartamento, 'objeto', r.objeto,
        'compra', exists (select 1 from material m where m.comprado is null and m.texto = left(r.objeto || ' · para ' || coalesce(r.apartamento, 'almacén'), 200))) order by r.creado)$a$);
end $t$;

-- Recepción: ver la lista, marcar comprado y apuntar algo
create or replace function public.rec_compra(p_k text) returns jsonb
language plpgsql security definer set search_path to 'public' as $f$
declare yo equipo;
begin
  yo := _rec(p_k);
  return jsonb_build_object(
    'compra', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'texto', m.texto, 'creado', m.creado, 'tienda', privado.compra_tienda(m.texto),
        'persona', coalesce((select e.nombre from equipo e where e.id = m.persona), m.persona)) order by privado.compra_tienda(m.texto), m.creado)
      from material m where m.comprado is null), '[]'),
    'llevar', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'apartamento', r.apartamento, 'objeto', r.objeto, 'creado', r.creado,
        'persona', coalesce((select e.nombre from equipo e where e.id = r.persona), r.persona),
        'compra', exists (select 1 from material m where m.comprado is null and m.texto = left(r.objeto || ' · para ' || coalesce(r.apartamento, 'almacén'), 200))) order by r.creado)
      from reposiciones r where r.pendiente and r.hecho is null), '[]'));
end $f$;

create or replace function public.rec_compra_hecha(p_k text, p_id bigint) returns void
language plpgsql security definer set search_path to 'public' as $f$
declare yo equipo; m material;
begin
  yo := _rec(p_k);
  update material set comprado = now() where id = p_id and comprado is null returning * into m;
  if not found then raise exception 'material_no_existe'; end if;
  -- si venía de una reposición, se avisa a quien la apuntó: ya se puede llevar
  if m.texto like '% · para %' and exists (select 1 from equipo e where e.id = m.persona and e.activo and e.rol ilike 'limpieza%') then
    perform privado.avisar(m.persona, '🛒 Comprado: ' || m.texto || '. Ya se puede llevar al piso.', false);
  end if;
end $f$;

create or replace function public.rec_compra_nueva(p_k text, p_texto text) returns void
language plpgsql security definer set search_path to 'public' as $f$
declare yo equipo; v text;
begin
  yo := _rec(p_k);
  if length(trim(coalesce(p_texto, ''))) = 0 then raise exception 'falta_texto'; end if;
  v := left(trim(p_texto), 200);
  insert into material(texto, persona) values (v, yo.id);
  perform privado.compra_avisar(v);
end $f$;
grant execute on function public.rec_compra(text), public.rec_compra_hecha(text, bigint), public.rec_compra_nueva(text, text) to anon, authenticated;

-- ─────────── Hoja de ruta de Claude Code en la base (migración hoja_de_ruta_en_la_base_20261206) ───────────
-- Copia entera de HOJA_DE_RUTA.md en privado.reglas_proyecto (clave HOJA-DE-RUTA-CODE) para que Claude recepción lea la última versión.
-- Solo guarda si Claude Code ha dejado antes, en ajustes.hoja_ruta_llave, la huella (sha256) de una llave de un solo uso que caduca a los 10 minutos.
create or replace function public.hoja_de_ruta_guardar(p_llave text, p_texto text) returns text
language plpgsql security definer set search_path to 'public', 'privado' as $f$
declare v jsonb;
begin
  select valor into v from ajustes where clave = 'hoja_ruta_llave' for update;
  if v is null or not (v ? 'hash') or (v ->> 'hasta')::timestamptz < now()
     or length(coalesce(p_llave, '')) < 32
     or encode(sha256(convert_to(p_llave, 'UTF8')), 'hex') <> (v ->> 'hash') then
    raise exception 'no_autorizado';
  end if;
  if length(coalesce(p_texto, '')) < 500 or length(p_texto) > 600000 then raise exception 'texto_no_valido'; end if;
  insert into privado.reglas_proyecto(clave, titulo, contenido, origen, fecha, actualizado)
  values ('HOJA-DE-RUTA-CODE', 'Hoja de ruta de Claude Code (copia entera de HOJA_DE_RUTA.md; lo más nuevo, arriba)', p_texto, 'Claude Code',
          (now() at time zone 'Europe/Madrid')::date, now())
  on conflict (clave) do update set titulo = excluded.titulo, contenido = excluded.contenido, origen = excluded.origen, fecha = excluded.fecha, actualizado = now();
  update ajustes set valor = jsonb_build_object('usada', now()) where clave = 'hoja_ruta_llave';
  return 'guardada: ' || length(p_texto) || ' caracteres';
end $f$;
revoke all on function public.hoja_de_ruta_guardar(text, text) from public;
grant execute on function public.hoja_de_ruta_guardar(text, text) to anon, authenticated;
