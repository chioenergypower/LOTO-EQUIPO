-- 73 · Panel de Chio · Administración por grupos de pisos, con ingresos y gastos (08/12/2026)
-- Pedido de Chio 08/12: en Administración, un desplegable con «toda la empresa», «los apartamentos solo de la empresa»,
--   «apartamentos Loto Group» (todos los que gestionamos MENOS Blossom, Amanecer y Edén, que van aparte, y MENOS
--   Suite Avalanch), Avalanch aparte, y cada piso; con lo que entra y lo que se gasta, no solo los rendimientos.
-- CAMBIO DE ESTRUCTURA: ninguno (solo un ajuste nuevo y una función nueva de lectura).
--   · ajustes.admin_grupos → qué pisos van aparte, cuál es Avalanch y cuáles no cuentan (Casa Chio, KOMODIN).
--   · public.chio_admin_grupo(p_k, p_grupo) → grupo = todo | loto | empresa | propietarios | aparte | avalanch.
-- Qué números da, por mes de ENTRADA (igual que el resto del panel):
--   · lo que pagan los clientes, comisión de los canales y limpieza cobrada (ICNEA);
--   · «Para Loto, aprox.»: pisos de la empresa = cobrado − comisión; pisos de propietarios = el 30 % con su mínimo
--     (100 €; Santa Fe 160 €), con la forma antigua hasta noviembre (se resta la limpieza, que también es de Loto) y la
--     forma nueva desde las salidas de diciembre de 2026 (IVA 10 %, limpieza dentro). ES UNA APROXIMACIÓN: no mira
--     reservas de propietario, Internet, saldos ni excepciones. La liquidación de verdad sigue siendo la del manual.
--   · Blossom, Amanecer y Edén: sin esa cuenta (se liquidan aparte); Suite Avalanch: solo importes de ICNEA.
--   · gastos que hay en la base: mantenimiento, reposiciones y, en «toda la empresa», el personal del mes (Equipo).
--     Las facturas (luz, lavandería, etc.) todavía NO entran: no están en la base.
-- DESHACER: drop function public.chio_admin_grupo(text, text); delete from ajustes where clave = 'admin_grupos';

insert into public.ajustes (clave, valor)
values ('admin_grupos', '{"aparte": ["Blossom", "Amanecer", "Edén"], "avalanch": ["Suite Avalanch"], "fuera": ["Casa Chio", "KOMODIN"]}'::jsonb)
on conflict (clave) do nothing;

create or replace function public.chio_admin_grupo(p_k text, p_grupo text)
returns jsonb
language plpgsql stable security definer
set search_path to 'public', 'privado'
as $fn$
declare
  h date := _hoy(); ext jsonb; g jsonb; v_ext text[]; v_aparte text[]; v_aval text[]; v_fuera text[]; v_pisos text[];
  v_h numeric; v_p numeric; res jsonb; v_nombre text;
  m0 date := (date_trunc('month', _hoy()) - interval '3 months')::date; m1 date := (date_trunc('month', _hoy()) + interval '3 months')::date;
begin
  perform _chio(p_k);
  select valor into ext from ajustes where clave = 'externos_limpieza'; ext := coalesce(ext, '{}'::jsonb);
  select valor into g from ajustes where clave = 'admin_grupos'; g := coalesce(g, '{}'::jsonb);
  v_ext    := array(select jsonb_array_elements_text(coalesce(ext->'pisos', '[]'::jsonb)));
  v_aparte := array(select jsonb_array_elements_text(coalesce(g->'aparte', '[]'::jsonb)));
  v_aval   := array(select jsonb_array_elements_text(coalesce(g->'avalanch', '[]'::jsonb)));
  v_fuera  := array(select jsonb_array_elements_text(coalesce(g->'fuera', '[]'::jsonb)));
  v_h := coalesce((ext->>'huesped')::numeric, 140); v_p := coalesce((ext->>'propietario')::numeric, 120);
  v_nombre := case p_grupo when 'todo' then 'Toda la empresa' when 'loto' then 'Apartamentos Loto Group' when 'empresa' then 'Pisos de la empresa'
                when 'propietarios' then 'Pisos de propietarios' when 'aparte' then array_to_string(v_aparte, ' · ') when 'avalanch' then array_to_string(v_aval, ' · ') end;
  if v_nombre is null then return jsonb_build_object('error', 'no_existe'); end if;

  select coalesce(array_agg(a.id order by a.id), '{}'::text[]) into v_pisos
    from apartamentos a
   where not (a.id = any(v_fuera)) and case p_grupo
           when 'todo' then not (a.id = any(v_aval))
           when 'loto' then not (a.id = any(v_ext || v_aparte || v_aval))
           when 'empresa' then coalesce(a.propio, false) and not (a.id = any(v_ext || v_aparte || v_aval))
           when 'propietarios' then not coalesce(a.propio, false) and not (a.id = any(v_ext || v_aparte || v_aval))
           when 'aparte' then a.id = any(v_aparte)
           when 'avalanch' then a.id = any(v_aval) end;

  with r as (
    select x.apartamento, to_char(x.entrada, 'YYYY-MM') mes, coalesce(x.noches, 0) noches, coalesce(x.total, 0) total,
           coalesce(x.comision, 0) com, coalesce(x.extras, 0) lim, coalesce(a.propio, false) propio,
           (x.apartamento = any(v_aparte || v_aval)) aparte, x.salida,
           case when x.apartamento = 'Santa Fe' then 160 else 100 end mn
      from privado.icnea_reservas x join apartamentos a on a.id = x.apartamento
     where x.apartamento = any(v_pisos) and x.desaparecida is null and not coalesce(x.propietario, false)
       and x.estado in ('confirmed', 'pre_paid') and x.entrada >= m0 and x.entrada < m1),
  c as (
    select r.*, case
        when r.aparte then null
        when r.propio then r.total - r.com
        when r.salida >= date '2026-12-01' then
          (select case when q.b <= 0 then 0 else least(q.b, greatest(round(q.b * 0.30, 2), r.mn)) end
             from (select r.total - round(r.total * 10 / 110, 2) - r.com b) q)
        else
          (select case when q.b >= r.mn then greatest(round(q.b * 0.30, 2), r.mn) + r.lim
                       when q.b2 <= 0 then 0 else least(q.b2, greatest(round(q.b2 * 0.30, 2), r.mn)) end
             from (select r.total - r.com - r.lim b, r.total - r.com b2) q)
      end loto
      from r),
  pp as (
    select c.mes, c.apartamento, bool_or(c.propio) propio, bool_or(c.aparte) aparte, count(*) n, sum(c.noches) noches,
           round(sum(c.total), 2) total, round(sum(c.com), 2) com, round(sum(c.lim), 2) lim, round(sum(c.loto), 2) loto
      from c group by 1, 2),
  mm as (select to_char(d, 'YYYY-MM') mes from generate_series(m0::timestamp, (m1 - 1)::timestamp, interval '1 month') d)
  select coalesce(jsonb_agg(z.j order by z.mes desc), '[]'::jsonb) into res from (
    select mm.mes, jsonb_build_object('mes', mm.mes,
        'reservas', coalesce(t.n, 0), 'noches', coalesce(t.noches, 0), 'total', coalesce(t.total, 0),
        'comision', coalesce(t.com, 0), 'limpieza', coalesce(t.lim, 0),
        'loto', t.loto, 'propietarios', t.prop, 'aparte', t.aparte,
        'mantenimiento', coalesce(mt.total, 0), 'mant_trabajos', coalesce(mt.trabajos, 0),
        'reposiciones', coalesce(rp.total, 0), 'repos_n', coalesce(rp.n, 0), 'limpiezas', coalesce(lp.n, 0),
        'externos', case when p_grupo = 'todo' then coalesce(ex.importe, 0) end,
        'personal', case when p_grupo = 'todo' and mm.mes <= to_char(h, 'YYYY-MM')
                         then (privado.chio_equipo_mes(to_date(mm.mes || '-01', 'YYYY-MM-DD'))->>'euros')::numeric end,
        'por_piso', coalesce(t.det, '[]'::jsonb)) j
      from mm
      left join lateral (
        select sum(pp.n) n, sum(pp.noches) noches, sum(pp.total) total, sum(pp.com) com, sum(pp.lim) lim, sum(pp.loto) loto,
               sum(pp.total - pp.com - pp.loto) filter (where not pp.propio and pp.loto is not null) prop,
               sum(pp.total - pp.com) filter (where pp.aparte) aparte,
               jsonb_agg(jsonb_build_object('piso', pp.apartamento, 'propio', pp.propio, 'aparte', pp.aparte, 'reservas', pp.n, 'noches', pp.noches,
                         'total', pp.total, 'comision', pp.com, 'loto', pp.loto) order by pp.total desc, pp.apartamento) det
          from pp where pp.mes = mm.mes) t on true
      left join lateral (select sum(v.total) total, sum(v.trabajos) trabajos from privado.mantenimiento_por_mes v
                          where v.apartamento = any(v_pisos) and v.mes::text = mm.mes) mt on true
      left join lateral (select round(sum(coalesce(q.precio, 0)), 2) total, count(*) n from reposiciones q
                          where q.apartamento = any(v_pisos) and to_char(q.creado at time zone 'Europe/Madrid', 'YYYY-MM') = mm.mes) rp on true
      left join lateral (select count(*) n from tareas_limpieza tl
                          where tl.apartamento = any(v_pisos) and tl.tipo in ('salida', 'salida-entrada') and tl.fin is not null
                            and tl.origen is distinct from 'prueba' and to_char(tl.fecha, 'YYYY-MM') = mm.mes) lp on true
      left join lateral (select sum(case when coalesce(tl.nota, '') ~* 'propietari' then v_p else v_h end) importe from tareas_limpieza tl
                          where tl.apartamento = any(v_ext) and tl.tipo in ('salida', 'salida-entrada') and tl.fin is not null
                            and tl.origen is distinct from 'prueba' and to_char(tl.fecha, 'YYYY-MM') = mm.mes) ex on true
     where mm.mes = to_char(h, 'YYYY-MM') or coalesce(t.n, 0) + coalesce(mt.trabajos, 0) + coalesce(rp.n, 0) + coalesce(lp.n, 0) > 0
  ) z;

  return jsonb_build_object('grupo', p_grupo, 'nombre', v_nombre, 'pisos', to_jsonb(v_pisos), 'mes_actual', to_char(h, 'YYYY-MM'), 'meses', res);
end $fn$;

revoke all on function public.chio_admin_grupo(text, text) from public;
grant execute on function public.chio_admin_grupo(text, text) to anon, authenticated, service_role;
