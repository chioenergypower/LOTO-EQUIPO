-- 115 · 10/12/2026 ~18:20 · Code (revisión automática). Aplicado en real.
-- Pedidos de Claude recepción del 10/12 16:55 y 17:03 (reglas de Chio).
--
-- 1) R-10.12-SANTI-SOLO-RECEPCION: la app de Recepción (public.rec_panel) ya no entrega a Santi (ni a Sete)
--    las notas que no son de recepción. Solo ve: las que van «para» recepción / Santi / Sete / todos / sin destinatario,
--    y las que escribió él (aunque sean para Claude o Chio, para ver la respuesta).
--    Chio, si entra en la app de Recepción, lo sigue viendo todo. No se borra ni se cambia ninguna nota.
--    Ensayo antes de aplicar: Santi pasa de ~150 notas a 1 (la suya que espera respuesta); Chio 149.
-- 2) Estancias facturadas fuera del programa (fac_estancias.factura_externa, p. ej. Suite Avalanch 23/11–16/12 = 005/26):
--    su enlace público (public.factura_estancia) contesta «no_vale» → la página dice «Esta factura no existe».
--    No emite nada, no toca el contador (SUITEAVA sigue en 5 → la siguiente será 006/26).
--
-- Sin tablas ni columnas nuevas.

do $$
declare d text; d2 text; a text := 'where n.hecho is null or n.hecho > now() - interval ''2 days'')'; b text;
begin
  select pg_get_functiondef(p.oid) into d from pg_proc p where p.proname='rec_panel' and p.pronamespace='public'::regnamespace;
  b := 'where (n.hecho is null or n.hecho > now() - interval ''2 days'')
                  and (yo.id = ''chio''
                       or lower(coalesce(n.para, '''')) in ('''', ''recepcion'', ''recepción'', ''todos'', ''santi'', ''sete'', lower(yo.nombre))
                       or lower(coalesce(n.de, '''')) in (''santi'', ''sete'', lower(yo.nombre))))';
  d2 := replace(d, a, b);
  if d2 = d then raise exception 'no_encontrado'; end if;
  execute d2;
end $$;

do $$
declare d text; d2 text; a text := 'return jsonb_build_object(''modo'', ''estancia'',';
begin
  d := pg_get_functiondef('public.factura_estancia(text)'::regprocedure);
  d2 := replace(d, a, 'if e.factura_externa is not null then return jsonb_build_object(''error'', ''no_vale''); end if;  -- sql/115: facturada fuera, el enlace no enseña nada
  ' || a);
  if d2 = d or (length(d2) - length(d)) > 200 then raise exception 'no_encontrado_o_doble'; end if;
  execute d2;
end $$;

-- CÓMO DESHACERLO
-- 1) rec_panel: en la función, dejar otra vez el filtro de las notas como estaba:
--      where n.hecho is null or n.hecho > now() - interval '2 days')
--    (quitar las tres líneas «and (yo.id = 'chio' or … or …)» y el paréntesis de apertura).
-- 2) factura_estancia: quitar la línea «if e.factura_externa is not null then return … end if;».
-- Las dos se hacen con el mismo truco de pg_get_functiondef + replace al revés.
