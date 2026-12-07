-- 55 · Noche extra: sin precio → el de ICNEA (Chio 07/12/2026: «el precio es el que sale en ICNEA… eso es muy importante»)
-- La función icnea-claude v7 ya lo hace: si no se pone «precio», cada noche nueva va con la tarifa de ICNEA de ese día,
-- y la respuesta enseña siempre «referencia»: precio de ICNEA por noche, media pagada por noche y la regla del 06/12 (−20 €).
-- Aquí solo se cambia el texto de ayuda de la puerta privado.icnea_claude.
-- Deshacer: COPIA-ICNEA-CLAUDE-ANTES-55 de privado.reglas_proyecto.
do $$
declare d text; n int;
begin
  d := pg_get_functiondef('privado.icnea_claude(text,jsonb)'::regprocedure);
  insert into privado.reglas_proyecto(clave, titulo, contenido, actualizado)
  values ('COPIA-ICNEA-CLAUDE-ANTES-55', 'Copia de privado.icnea_claude antes del SQL 55', d, now())
  on conflict (clave) do update set contenido = excluded.contenido, actualizado = now();
  n := length(d);
  d := replace(d, $a$'noche_extra {numero, hasta (nueva salida), precio (por noche), ensayo?}'$a$,
                  $b$'noche_extra {numero, hasta (nueva salida), precio? (sin precio = el de ICNEA), ensayo?}'$b$);
  if length(d) = n then raise exception 'no encontré la ayuda de noche_extra'; end if;
  n := length(d);
  d := replace(d, $a$'Después: avisa al cliente del nuevo total y cobra la diferencia;$a$,
                  $b$'Sin precio se usa el de ICNEA (mira «referencia»). Después: avisa al cliente del nuevo total y cobra la diferencia;$b$);
  if length(d) = n then raise exception 'no encontré el recuerda de noche_extra'; end if;
  execute d;
end $$;
