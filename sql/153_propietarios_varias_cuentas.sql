-- 153 · App de propietarios: varias cuentas en el mismo móvil (15/12/2026, pedido de Chio para Philippe).
-- Antes: un móvil guardaba UNA llave; abrir el enlace de otro propietario la cambiaba de dueño.
-- Ahora la app guarda una llave por propietario. Al abrir un enlace, pregunta con esta función
-- cuál de sus llaves ya es de ese propietario (devuelve solo la posición, -1 si ninguna):
-- así no gasta un uso del enlace ni cambia una llave de dueño. No cambia tablas ni datos.
create or replace function public.prop_cual(p_inv text, p_ks text[])
returns jsonb language plpgsql security definer set search_path to 'public','privado','extensions' as $$
declare i privado.prop_invitaciones; n int;
begin
  if length(coalesce(p_inv,'')) not between 32 and 100 or p_ks is null or cardinality(p_ks) > 10 then
    return jsonb_build_object('i', -1); end if;
  select * into i from privado.prop_invitaciones where hash = privado.prop_hash(p_inv) and anulada is null;
  if not found then return jsonb_build_object('i', -1); end if;
  for n in 1 .. cardinality(p_ks) loop
    if length(coalesce(p_ks[n],'')) between 32 and 100 and exists (
      select 1 from privado.prop_dispositivos
      where hash = privado.prop_hash(p_ks[n]) and quitado is null and propietario = i.propietario) then
      return jsonb_build_object('i', n - 1);
    end if;
  end loop;
  return jsonb_build_object('i', -1);
end $$;
revoke all on function public.prop_cual(text, text[]) from public;
grant execute on function public.prop_cual(text, text[]) to anon, authenticated;
