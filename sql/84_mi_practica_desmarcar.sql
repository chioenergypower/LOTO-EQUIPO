-- 84 · «Mi práctica»: un ejercicio desmarcado no da energía aunque tenga cantidad apuntada
--      (antes, al quitar el ✓ con cantidad puesta, la energía no bajaba). Para volver: la función de sql/83.
create or replace function privado.pra_pct(p_obj numeric, p_cant numeric, p_hecho boolean) returns numeric language sql immutable as
$f$ select case when not coalesce(p_hecho, false) then 0
                when coalesce(p_obj, 0) > 0 and coalesce(p_cant, 0) > 0 then least(p_cant / p_obj, 1)
                else 1 end $f$;
