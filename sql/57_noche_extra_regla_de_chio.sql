-- 57 · Noche extra: sin precio → REGLA DE CHIO (R-06.12-NOCHE-EXTRA-PRECIO, confirmada el 07/12/2026 ~20:00:
-- «que siga la regla que te enseñé»): lo pagado por noche en la reserva de ICNEA (restando los 45 € de limpieza si el
-- total los lleva) − 20 €. Lo calcula icnea-claude v8 (función precioReglaChio; ejemplo MULHACÉN → 154 €).
-- Sustituye lo del sql/55 (tarifa de ICNEA, que ya NO se usa; solo sale como dato). Aquí solo cambia el texto de ayuda.
-- Deshacer: COPIA-ICNEA-CLAUDE-ANTES-57 de privado.reglas_proyecto. (Aplicado como noche_extra_regla_de_chio_20261207.)
do $$
declare d text; n int;
begin
  d := pg_get_functiondef('privado.icnea_claude(text,jsonb)'::regprocedure);
  insert into privado.reglas_proyecto(clave, titulo, contenido, actualizado)
  values ('COPIA-ICNEA-CLAUDE-ANTES-57', 'Copia de privado.icnea_claude antes del SQL 57', d, now())
  on conflict (clave) do update set contenido = excluded.contenido, actualizado = now();
  n := length(d);
  d := replace(d, $a$precio? (sin precio = el de ICNEA)$a$, $b$precio? (sin precio = regla de Chio: pagado por noche sin los 45 € − 20 €)$b$);
  if length(d) = n then raise exception 'no encontré la ayuda'; end if;
  n := length(d);
  d := replace(d, $a$'Sin precio se usa el de ICNEA (mira «referencia»).$a$, $b$'Sin precio se usa la regla de Chio (mira «referencia»: cálculo y si hay que revisar).$b$);
  if length(d) = n then raise exception 'no encontré el recuerda'; end if;
  execute d;
end $$;
