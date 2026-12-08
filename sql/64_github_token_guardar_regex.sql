-- 64 · Arreglo de `github_token_guardar` (sql/60) (08/12/2026)
--
-- Qué pasaba: al guardar la llave de GitHub desde la ventana `herramientas/conectar-github-supabase.ps1` salía
-- «fallo al guardar». La función comprobaba la forma de la llave con «{40,300}» y Postgres no admite repeticiones
-- de más de 255 («invalid repetition count»), así que fallaba SIEMPRE, con cualquier llave.
-- Qué hace: cambia solo ese trozo a «{40,255}» (las llaves de GitHub tienen unos 93 caracteres).
-- Probado en una transacción deshecha: llave mal formada → «llave_no_valida»; llave bien formada → «guardada».
-- Si ya está aplicado, no hace nada. Deshacer: no hace falta (la versión anterior no funcionaba).

do $$
declare d text; viejo text := '[A-Za-z0-9_]{40,300}$'; nuevo text := '[A-Za-z0-9_]{40,255}$'; n int;
begin
  select pg_get_functiondef('public.github_token_guardar(text,text)'::regprocedure) into d;
  if position(nuevo in d) > 0 then return; end if;
  n := (length(d) - length(replace(d, viejo, ''))) / length(viejo);
  if n <> 1 then raise exception 'sql/64: el trozo aparece % veces; no toco nada', n; end if;
  execute replace(d, viejo, nuevo);
end $$;
