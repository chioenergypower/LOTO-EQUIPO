-- 140 · Vecinos para una queja de ruido (regla R-13.12-RUIDO-FIESTA-VECINOS, Chio 13/12/2026)
-- Pedido: PARA-CODE-RUIDO-FIESTA-VECINOS. Solo base, solo LECTURA. Ninguna pantalla cambia.
--
-- privado.vecinos_ruido('Horizonte') devuelve los pisos de la base que están en el mismo
-- edificio y portal que el piso del que llega la queja, con:
--   piso, planta, puerta, misma_planta, gestionado (lo llevamos por ICNEA: se puede escribir
--   a sus huéspedes), ocupado (hay estancia esta noche), entra_hoy, sale_hoy, reserva (nº).
-- Sin nombres ni teléfonos. Primero salen los de la misma planta.
-- Lo usa Claude recepción para proponer la letra («¿es el 2ºK?») y saber si el piso ruidoso
-- es nuestro y está ocupado. Escribir a los huéspedes y avisar a Chio lo sigue haciendo Claude.
--
-- DESHACER: drop function privado.vecinos_ruido(text);

create or replace function privado.vecinos_ruido(p_piso text)
returns jsonb
language sql
stable
set search_path = public, privado
as $$
  with hoy as (
    select (now() at time zone 'Europe/Madrid')::date as d,
           extract(hour from now() at time zone 'Europe/Madrid')::int as h
  ),
  yo as (
    select id, edificio, portal, planta, puerta
    from public.apartamentos
    where lower(id) = lower(trim(p_piso))
  ),
  vec as (
    select a.id, a.planta, a.puerta, a.icnea,
           (a.planta is not distinct from yo.planta) as misma_planta
    from public.apartamentos a
    join yo on a.edificio = yo.edificio
           and a.portal is not distinct from yo.portal
           and a.id <> yo.id
  )
  select jsonb_build_object(
    'piso', (select id from yo),
    'encontrado', exists (select 1 from yo),
    'edificio', (select edificio from yo),
    'portal', (select portal from yo),
    'planta', (select planta from yo),
    'puerta', (select puerta from yo),
    'vecinos', coalesce((
      select jsonb_agg(jsonb_build_object(
               'piso', v.id,
               'planta', v.planta,
               'puerta', v.puerta,
               'misma_planta', v.misma_planta,
               'gestionado', v.icnea is not null,
               'ocupado', e.reserva_n is not null,
               'entra_hoy', coalesce(e.entra_hoy, false),
               'sale_hoy', coalesce(e.sale_hoy, false),
               'reserva', e.reserva_n
             ) order by v.misma_planta desc, v.planta, v.puerta)
      from vec v
      left join lateral (
        select coalesce(s.reserva, '?') as reserva_n,
               s.llegada = hoy.d as entra_hoy,
               s.salida = hoy.d as sale_hoy
        from public.estancias s, hoy
        where s.apartamento = v.id
          and s.llegada <= hoy.d
          and (s.salida > hoy.d or (s.salida = hoy.d and hoy.h < 12))
        order by s.llegada desc
        limit 1
      ) e on true
    ), '[]'::jsonb)
  );
$$;

revoke all on function privado.vecinos_ruido(text) from public, anon, authenticated;
