-- Aplicado en producción el 09/12/2026 como migración «panel_chio_79_gastos_respeta_no_es_gasto_20261209» (versión 20261209090511).
-- SQL 79 (09/12/2026) · gastos_cargar: si Chio marcó una factura como «No es un gasto», la carga siguiente lo respeta.
do $p$
declare d text; n text;
begin
  d := pg_get_functiondef('public.gastos_cargar(text,text,jsonb,boolean)'::regprocedure);
  n := replace(d, 'duplicado = excluded.duplicado, cuenta = excluded.cuenta,', 'duplicado = excluded.duplicado, cuenta = privado.gastos.cuenta and excluded.cuenta,');
  if n = d then raise exception 'parche gastos_cargar'; end if;
  execute n;
end $p$;