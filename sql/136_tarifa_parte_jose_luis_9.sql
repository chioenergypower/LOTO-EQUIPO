-- 136 · Tarifa por defecto de un parte según quién lo hace (Chio 12/12 11:42)
-- José Luis = 9 €/h en todo (ajuste tarifa_limpieza). Los demás, como antes: tarifa_mantenimiento (30).
-- Antes: «Empezar» y «Terminar» ponían 30 a cualquier parte sin tarifa, también a los de José Luis.
-- Solo cambia el valor por defecto cuando el parte NO trae tarifa. No toca partes ya guardados.
--
-- DESHACER: volver a poner en parte_empezar y parte_terminar la línea antigua
--   coalesce(tarifa, (select (valor#>>'{}')::numeric from ajustes where clave = 'tarifa_mantenimiento'), 30)
-- (mismo do-block con los dos textos al revés) y: drop function public._tarifa_parte(text);

create or replace function public._tarifa_parte(p_persona text)
returns numeric language sql stable security definer set search_path to 'public' as $$
  select case when p_persona = 'jose_luis'
    then coalesce((select (valor#>>'{}')::numeric from ajustes where clave = 'tarifa_limpieza'), 9)
    else coalesce((select (valor#>>'{}')::numeric from ajustes where clave = 'tarifa_mantenimiento'), 30) end;
$$;
revoke all on function public._tarifa_parte(text) from public, anon, authenticated;

do $do$
declare d text; viejo text;
begin
  -- parte_empezar
  select pg_get_functiondef(p.oid) into d from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'parte_empezar';
  viejo := $v$tarifa = coalesce(tarifa, (select (valor#>>'{}')::numeric from ajustes where clave = 'tarifa_mantenimiento'), 30)$v$;
  if position(viejo in d) = 0 then raise exception 'parte_empezar: no encuentro la línea de la tarifa'; end if;
  execute replace(d, viejo, $n$tarifa = coalesce(tarifa, _tarifa_parte(coalesce(asignado, yo.id)))$n$);
  -- parte_terminar
  select pg_get_functiondef(p.oid) into d from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'parte_terminar';
  viejo := $v$tarifa = coalesce(p.tarifa, (select (valor#>>'{}')::numeric from ajustes where clave = 'tarifa_mantenimiento'), 30)$v$;
  if position(viejo in d) = 0 then raise exception 'parte_terminar: no encuentro la línea de la tarifa'; end if;
  execute replace(d, viejo, $n$tarifa = coalesce(p.tarifa, _tarifa_parte(coalesce(p.asignado, yo.id)))$n$);
end $do$;
