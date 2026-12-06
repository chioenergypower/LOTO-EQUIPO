-- 19 · rec_apartamentos devuelve también la descripción de camas de la ficha (06/12/2026)
-- ESTADO: APLICADO el 06/12/2026 (migración rec_apartamentos_camas_ficha_20261206).
-- Pedido de Chio (06/12, tarde): en el cuadro de apartamentos de Recepción no quiere «plazas reales»: quiere las camas.
-- Solo AÑADE un dato (camas_ficha); lo que ya devolvía queda igual, así que la app publicada no nota nada.
create or replace function public.rec_apartamentos(p_k text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare yo equipo;
begin
  yo := _rec(p_k);
  return coalesce((select jsonb_agg(jsonb_build_object('id',a.id,'edificio',a.edificio,'portal',a.portal,'planta',a.planta,'puerta',a.puerta,'parking',a.parking,'propio',a.propio,
    'cajetin',a.cajetin,'codigo',a.codigo,
    'plazas',coalesce(f.plazas_junta,f.capacidad_icnea),'plazas_reales',f.plazas_reales,'camas',coalesce(f.plazas_reales_nota,f.camas),'camas_ficha',coalesce(f.camas,''),'dormitorios',f.dormitorios,'altillo',f.altillo,'mascotas',f.mascotas,'wifi',f.wifi_datos)
    order by a.edificio, a.id) from apartamentos a left join apartamentos_ficha f on f.id=a.id),'[]'::jsonb);
end $function$;
