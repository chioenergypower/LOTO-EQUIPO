-- 80 · Gastos del panel de Chio: las comisiones de Booking y Airbnb cuentan como gasto SOLO en los pisos de la empresa.
-- Regla de Chio (09/12/2026): «las comisiones de Booking y Airbnb no se cuentan como gastos, solo en los apartamentos de
-- empresa, porque en los de propietarios se lo desgravarán ellos». Salen de las reservas (privado.icnea_reservas), por mes
-- de SALIDA, igual que Administración. Las facturas sueltas de Booking/Airbnb de las carpetas siguen sin contar (no se duplica).
-- Para deshacerlo: volver a crear chio_gastos sin el «union all» (está en sql/78) o poner el ajuste gastos_comisiones.activo = false.

insert into ajustes(clave, valor)
values ('gastos_comisiones', '{"activo": true, "empresa": "Loto Nevada", "categoria": "Comisiones Booking y Airbnb"}'::jsonb)
on conflict (clave) do nothing;

create or replace function privado.gastos_comisiones(p_desde text, p_hasta text)
returns table(mes text, empresa text, categoria text, proveedor text, total numeric, n bigint)
language sql stable security definer set search_path to 'public', 'privado'
as $f$
  with g as (select coalesce((select valor from ajustes where clave = 'admin_grupos'), '{}'::jsonb) v),
       e as (select coalesce((select valor from ajustes where clave = 'externos_limpieza'), '{}'::jsonb) v),
       c as (select coalesce((select valor from ajustes where clave = 'gastos_comisiones'), '{}'::jsonb) v),
       fuera as (select array(select jsonb_array_elements_text(coalesce(g.v->'fuera', '[]'::jsonb) || coalesce(g.v->'propietarios', '[]'::jsonb)
                                                                || coalesce(e.v->'pisos', '[]'::jsonb))) a from g, e),
       r as (select to_char(x.salida, 'YYYY-MM') mes,
                    case when x.canal ~* 'airbnb' then 'Airbnb' when x.canal ~* 'booking' then 'Booking'
                         else coalesce(nullif(btrim(x.canal), ''), 'Otro portal') end portal,
                    x.comision
               from privado.icnea_reservas x join apartamentos a on a.id = x.apartamento, fuera
              where coalesce(a.propio, false) and not (a.id = any(fuera.a))
                and x.desaparecida is null and not coalesce(x.propietario, false)
                and x.estado in ('confirmed', 'pre_paid') and coalesce(x.comision, 0) > 0
                and to_char(x.salida, 'YYYY-MM') between p_desde and p_hasta)
  select r.mes, coalesce(c.v->>'empresa', 'Loto Nevada'), coalesce(c.v->>'categoria', 'Comisiones Booking y Airbnb'),
         r.portal || ' · ' || count(*) || case when count(*) = 1 then ' reserva' else ' reservas' end,
         round(sum(r.comision), 2), count(*)
    from r, c
   where coalesce((c.v->>'activo')::boolean, true)
   group by r.mes, c.v, r.portal
$f$;
revoke all on function privado.gastos_comisiones(text, text) from public, anon, authenticated;

do $p$
declare d text; n text;
  v text := 'group by 1, 2, 3, 4) p group by 1, 2, 3) c';
  w text := 'group by 1, 2, 3, 4
                              union all
                              select k.mes, k.empresa, k.categoria, k.proveedor, k.total, 0::bigint, 0::bigint, 0::bigint
                                from privado.gastos_comisiones(to_char(h - interval ''11 months'', ''YYYY-MM''), to_char(h, ''YYYY-MM'')) k) p group by 1, 2, 3) c';
begin
  d := pg_get_functiondef('public.chio_gastos(text)'::regprocedure);
  if position('gastos_comisiones' in d) > 0 then return; end if;
  n := replace(d, v, w);
  if n = d then raise exception 'chio_gastos: no encuentro donde enganchar las comisiones'; end if;
  execute n;
end $p$;
