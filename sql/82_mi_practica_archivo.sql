-- 82 · «Mi práctica»: lista de ejercicios guardados (archivados) para poder recuperarlos desde Ajustes.
create or replace function public.pra_archivo(p_k text) returns jsonb
language plpgsql stable security definer set search_path to 'public', 'privado' as $f$
declare v_p text := _pra(p_k);
begin
  return (select coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'bloque', b.id, 'bloque_nombre', b.nombre, 'nombre', e.nombre, 'unidad', e.unidad)
                          order by b.orden, e.orden, e.id), '[]'::jsonb)
            from privado.pra_ejercicios e join privado.pra_bloques b on b.persona = e.persona and b.id = e.bloque
           where e.persona = v_p and not e.activo);
end $f$;
revoke all on function public.pra_archivo(text) from public;
grant execute on function public.pra_archivo(text) to anon, authenticated;
