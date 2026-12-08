-- 61 · Las incidencias que ve cada trabajador llevan el número del parte (08/12/2026)
--
-- Pedido de Chio (08/12): «que los trabajadores, cuando hagan un parte de mantenimiento, le puedan añadir fotos,
-- porque eso para José Luis o para José es oro».
--
-- Qué hace: en `public.mi_dia(p_k)`, cada elemento de `incidencias` (los partes que esa persona ha avisado hoy)
-- lleva ahora también `id`. Con ese número la app de Limpieza puede ofrecer «📷 Añadir fotos» y «Ver fotos»
-- en cada parte ya creado (usa `parte_foto` y `parte_fotos`, que ya existían).
--
-- No cambia nada más: ni tablas, ni permisos, ni el resto de lo que devuelve `mi_dia`.
-- Se hace sustituyendo solo ese trozo de la función que hay en la base, para no pisar nada de lo demás.
-- Si ya está aplicado, no hace nada. Si el trozo no está tal cual, se para sin tocar nada.
--
-- Probado antes en una transacción deshecha (parte de prueba incluido): `incidencias` sale con
-- apartamento, descripcion, estado, id, nfotos, urgente; `mi_dia` sigue devolviendo sus 22 claves.
--
-- Deshacer: la misma sustitución al revés (quitar `'id', p.id, `). La app funciona igual sin `id`
-- (solo deja de ofrecer los botones de fotos en esa lista).

do $$
declare d text;
  viejo text := 'jsonb_build_object(''apartamento'', p.apartamento, ''descripcion'', p.descripcion, ''urgente'', p.urgente, ''estado'', p.estado,
        ''nfotos'', (select count(*) from partes_fotos f where f.parte_id = p.id))';
  nuevo text := 'jsonb_build_object(''id'', p.id, ''apartamento'', p.apartamento, ''descripcion'', p.descripcion, ''urgente'', p.urgente, ''estado'', p.estado,
        ''nfotos'', (select count(*) from partes_fotos f where f.parte_id = p.id))';
  n int;
begin
  select pg_get_functiondef('public.mi_dia(text)'::regprocedure) into d;
  if position(nuevo in d) > 0 then return; end if;                      -- ya aplicado
  n := (length(d) - length(replace(d, viejo, ''))) / length(viejo);
  if n <> 1 then raise exception 'sql/61: el trozo de incidencias aparece % veces en mi_dia; no toco nada', n; end if;
  execute replace(d, viejo, nuevo);
end $$;
