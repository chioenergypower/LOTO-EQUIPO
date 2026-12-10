-- 96 · Mantenimiento de José Luis igual que el de José: Empezar / Terminar / Material / Nota
-- Chio 10/12/2026 (R-10.12-APPS-MANTENIMIENTO-JL-Y-MATADOR-CONECTADAS): «la app de José Luis no tiene botones de
-- empezar / terminar ni material usado». Su «Voy» ponía en marcha un reloj que él no veía ni podía parar.
--
-- Qué cambia (solo funciones, ninguna tabla ni dato):
--   1) _puede_mant: además de mantenimiento y jefes, deja pasar al técnico de los partes urgentes
--      (ajuste partes_urgentes_tecnico, hoy jose_luis) mientras partes_urgentes_activo = true.
--      Así puede usar parte_pausar, parte_material, parte_material_borrar y parte_tiempo_real.
--   2) mant_partes: cada parte lleva además «minutos» (lo que ha contado el reloj), «mats» (piezas puestas, sin
--      las peticiones de compra 🛒) y «notas» (las 3 últimas).
--   3) mant_responder: acción nueva 'nota' (apunta una nota en el parte).
--
-- La lista de partes ya era una sola para los dos (tabla partes): lo que uno termina desaparece de las dos apps.
--
-- CÓMO DESHACERLO: volver a crear las tres funciones como estaban (huellas md5 de antes:
--   mant_partes f43cd92154ebed92fb0f0d3f5327b58a · mant_responder fcb17241f79775934503957127c81630 ·
--   _puede_mant 86b4be9fffd3111302130ed4a4874368). Para _puede_mant basta con:
--     create or replace function public._puede_mant(yo equipo) returns void language plpgsql as $x$
--     begin if yo.rol <> 'mantenimiento' and not yo.lider then raise exception 'sin_permiso'; end if; end $x$;
--   En mant_partes y mant_responder, quitar el trozo añadido (mismo replace al revés). Y publicar la app anterior
--   (git revert del commit de «Mant. de José Luis: Empezar / Terminar»).

do $m$
declare d text; d2 text;
begin
  execute $f$create or replace function public._puede_mant(yo equipo) returns void language plpgsql as $x$
begin
  if yo.rol <> 'mantenimiento' and not yo.lider
     and not (privado._aj('partes_urgentes_activo', 'false') = 'true' and yo.id = privado._aj('partes_urgentes_tecnico', 'jose_luis')) then
    raise exception 'sin_permiso';
  end if;
end $x$$f$;

  d := pg_get_functiondef('public.mant_partes(text)'::regprocedure);
  if position($a$'minutos', coalesce(p.minutos, 0)$a$ in d) = 0 then
    d2 := replace(d, $a$'reporta', p.reporta, 'inicio', p.inicio,$a$, $a$'reporta', p.reporta, 'inicio', p.inicio,
        'minutos', coalesce(p.minutos, 0),
        'mats', (select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'concepto', m.concepto, 'precio', m.precio) order by m.id), '[]')
                   from partes_materiales m where m.parte_id = p.id and m.concepto not like '🛒%'),
        'notas', (select coalesce(jsonb_agg(n.x order by n.o), '[]') from (
                    select e.x, e.o from jsonb_array_elements(case when jsonb_typeof(p.notas) = 'array' then p.notas else '[]'::jsonb end)
                           with ordinality as e(x, o) order by e.o desc limit 3) n),$a$);
    if d2 = d then raise exception 'mant_partes: no se encontró el sitio del cambio'; end if;
    execute d2;
  end if;

  d := pg_get_functiondef('public.mant_responder(text,bigint,text,text)'::regprocedure);
  if position($a$p_accion = 'nota'$a$ in d) = 0 then
    d2 := replace(d, $a$  else
    raise exception 'accion_no_valida';$a$, $a$  elsif p_accion = 'nota' then
    if t is null then raise exception 'falta_texto'; end if;
    update partes set notas = arr || jsonb_build_object('ts', now(), 'por', yo.nombre, 'texto', t) where id = p_id;
  else
    raise exception 'accion_no_valida';$a$);
    if d2 = d then raise exception 'mant_responder: no se encontró el sitio del cambio'; end if;
    execute d2;
  end if;
end $m$;
