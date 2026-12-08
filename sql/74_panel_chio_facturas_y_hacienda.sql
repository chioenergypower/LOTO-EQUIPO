-- 74 · Panel de Chio · apartados «Facturas» y «Hacienda» (08/12/2026)
-- Pedido de Chio 08/12: «con esta aplicación tener un sistema de toda la empresa… todas las facturas que se están
--   recogiendo, lo que se le presenta al asesor, lo que no… un apartado de Hacienda… las cosas que por obligación
--   tenemos que presentar».
-- CAMBIO DE ESTRUCTURA (solo se AÑADE; no se toca nada de lo que había):
--   · privado.facturas_idx     → índice de lo guardado en OneDrive (un renglón por factura suelta del mes y uno por
--                                 subcarpeta, con su número de archivos). Solo nombres de archivo, no el contenido.
--   · privado.facturas_asesor  → cuándo marcó Chio «entregado al asesor» cada mes de cada empresa.
--   · privado.hacienda         → plazos de Hacienda y Registro por empresa, con su estado.
--   · public.facturas_cargar   → lo usa herramientas/facturas_indice.py con una llave de un solo uso (como la hoja de ruta).
--   · public.chio_facturas, chio_factura_asesor, chio_hacienda, chio_hac → lo que usa el panel (solo con la llave de Chio).
--   · privado.hacienda_reloj + reloj «chio-hacienda-reloj» (cada día a las 9:00): avisa al móvil 3 días antes SOLO de los
--     plazos que Chio haya confirmado («Sí nos toca») y sigan sin presentar.
-- OJO: los plazos cargados son las FECHAS GENERALES de una sociedad (el calendario oficial de 2027 aún no está publicado)
--   y van todos «por confirmar»: hay que verlos con la asesora. Nada de esto presenta ni calcula impuestos.
-- DESHACER: select cron.unschedule('chio-hacienda-reloj'); drop function public.chio_hac(text,bigint,text), public.chio_hacienda(text),
--   public.chio_factura_asesor(text,text,text,boolean), public.chio_facturas(text), public.facturas_cargar(text,text,jsonb,boolean,text),
--   privado.hacienda_reloj(); (las tres tablas se pueden dejar: no molestan).

create table if not exists privado.facturas_idx (
  id bigserial primary key,
  empresa text not null check (empresa in ('Loto Nevada', 'Loto Group', 'Suite Avalanch')),
  mes text not null check (mes ~ '^\d{4}-\d{2}$'),
  grupo text,
  nombre text not null,
  n int not null default 1,
  guardada date,
  huella text not null unique,
  visto timestamptz not null default now(),
  cambiado timestamptz,
  barrido text,
  falta boolean not null default false
);
create index if not exists facturas_idx_mes on privado.facturas_idx (mes, empresa);
create table if not exists privado.facturas_asesor (
  empresa text not null, mes text not null, entregado timestamptz, primary key (empresa, mes)
);
create table if not exists privado.hacienda (
  id bigserial primary key,
  empresa text not null, modelo text not null, nombre text not null, periodo text not null,
  hasta date not null,
  estado text not null default 'pendiente' check (estado in ('pendiente', 'presentado', 'no_toca')),
  confirmado boolean not null default false,
  nota text, cuando timestamptz, avisado timestamptz,
  unique (empresa, modelo, periodo)
);
alter table privado.facturas_idx enable row level security;
alter table privado.facturas_asesor enable row level security;
alter table privado.hacienda enable row level security;
revoke all on privado.facturas_idx, privado.facturas_asesor, privado.hacienda from anon, authenticated;

-- Carga del índice desde el ordenador (herramientas/facturas_indice.py). Llave de un solo uso: su huella está en ajustes.facturas_llave.
create or replace function public.facturas_cargar(p_llave text, p_barrido text, p_filas jsonb, p_fin boolean default false, p_desde text default null)
returns jsonb
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare v jsonb; n int := 0;
begin
  select valor into v from ajustes where clave = 'facturas_llave' for update;
  if v is null or not (v ? 'hash') or (v ->> 'hasta')::timestamptz < now()
     or length(coalesce(p_llave, '')) < 32 or length(coalesce(p_barrido, '')) < 8
     or encode(sha256(convert_to(p_llave, 'UTF8')), 'hex') <> (v ->> 'hash') then
    raise exception 'no_autorizado';
  end if;
  if jsonb_typeof(coalesce(p_filas, '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p_filas, '[]'::jsonb)) > 600 then raise exception 'filas_no_validas'; end if;
  insert into privado.facturas_idx (empresa, mes, grupo, nombre, n, guardada, huella, barrido)
  select x ->> 'empresa', x ->> 'mes', nullif(left(x ->> 'grupo', 80), ''), left(x ->> 'nombre', 160),
         greatest(coalesce((x ->> 'n')::int, 1), 0), nullif(x ->> 'guardada', '')::date, x ->> 'huella', p_barrido
    from jsonb_array_elements(coalesce(p_filas, '[]'::jsonb)) x
   where x ->> 'empresa' in ('Loto Nevada', 'Loto Group', 'Suite Avalanch') and x ->> 'mes' ~ '^\d{4}-\d{2}$'
     and length(x ->> 'huella') = 64 and coalesce(x ->> 'nombre', '') <> ''
  on conflict (huella) do update
     set cambiado = case when privado.facturas_idx.n <> excluded.n or privado.facturas_idx.falta then now() else privado.facturas_idx.cambiado end,
         n = excluded.n, guardada = excluded.guardada, nombre = excluded.nombre, grupo = excluded.grupo,
         empresa = excluded.empresa, mes = excluded.mes, barrido = excluded.barrido, falta = false;
  get diagnostics n = row_count;
  if p_fin then
    update privado.facturas_idx set falta = true where barrido is distinct from p_barrido and not falta and mes >= coalesce(p_desde, '0');
    update ajustes set valor = jsonb_build_object('usada', now()) where clave = 'facturas_llave';
    insert into ajustes (clave, valor) values ('facturas_barrido', jsonb_build_object('cuando', now()))
    on conflict (clave) do update set valor = excluded.valor;
  end if;
  return jsonb_build_object('ok', true, 'filas', n);
end $fn$;
revoke all on function public.facturas_cargar(text, text, jsonb, boolean, text) from public;
grant execute on function public.facturas_cargar(text, text, jsonb, boolean, text) to anon, authenticated, service_role;

-- Facturas recogidas, por mes y empresa (los 6 últimos meses), con lo entregado al asesor y lo nuevo desde entonces.
create or replace function public.chio_facturas(p_k text)
returns jsonb
language plpgsql stable security definer
set search_path to 'public', 'privado'
as $fn$
declare h date := _hoy(); m0 text := to_char(date_trunc('month', _hoy()) - interval '5 months', 'YYYY-MM'); res jsonb;
begin
  perform _chio(p_k);
  with f as (
    select i.*, a.entregado, (a.entregado is not null and greatest(i.visto, coalesce(i.cambiado, i.visto)) > a.entregado) nueva
      from privado.facturas_idx i left join privado.facturas_asesor a on a.empresa = i.empresa and a.mes = i.mes
     where not i.falta and i.n > 0 and i.mes >= m0),
  em as (
    select mes, empresa, sum(n) n, count(*) filter (where nueva) nuevas, max(entregado) entregado,
           coalesce(jsonb_agg(jsonb_build_object('nombre', nombre, 'dia', guardada, 'nueva', nueva) order by guardada desc nulls last, nombre) filter (where grupo is null), '[]'::jsonb) sueltas,
           coalesce(jsonb_agg(jsonb_build_object('grupo', grupo, 'n', n, 'nueva', nueva) order by grupo) filter (where grupo is not null), '[]'::jsonb) grupos
      from f group by mes, empresa)
  select coalesce(jsonb_agg(z.j order by z.mes desc), '[]'::jsonb) into res from (
    select mes, jsonb_build_object('mes', mes, 'n', sum(n), 'nuevas', sum(nuevas),
             'sin_entregar', count(*) filter (where entregado is null),
             'empresas', jsonb_agg(jsonb_build_object('empresa', empresa, 'n', n, 'nuevas', nuevas, 'entregado', entregado, 'sueltas', sueltas, 'grupos', grupos)
                                   order by case empresa when 'Loto Nevada' then 1 when 'Loto Group' then 2 else 3 end)) j
      from em group by mes) z;
  return jsonb_build_object('hoy', h, 'mes_actual', to_char(h, 'YYYY-MM'),
                            'al_dia', (select valor ->> 'cuando' from ajustes where clave = 'facturas_barrido'), 'meses', res);
end $fn$;
revoke all on function public.chio_facturas(text) from public;
grant execute on function public.chio_facturas(text) to anon, authenticated, service_role;

create or replace function public.chio_factura_asesor(p_k text, p_empresa text, p_mes text, p_si boolean default true)
returns jsonb
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
begin
  perform _chio(p_k);
  if p_empresa not in ('Loto Nevada', 'Loto Group', 'Suite Avalanch') or coalesce(p_mes, '') !~ '^\d{4}-\d{2}$' then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  insert into privado.facturas_asesor (empresa, mes, entregado) values (p_empresa, p_mes, case when coalesce(p_si, true) then now() end)
  on conflict (empresa, mes) do update set entregado = excluded.entregado;
  return jsonb_build_object('ok', true);
end $fn$;
revoke all on function public.chio_factura_asesor(text, text, text, boolean) from public;
grant execute on function public.chio_factura_asesor(text, text, text, boolean) to anon, authenticated, service_role;

-- Plazos de Hacienda y Registro: desde hace mes y medio hasta dentro de un año y pico.
create or replace function public.chio_hacienda(p_k text)
returns jsonb
language plpgsql stable security definer
set search_path to 'public', 'privado'
as $fn$
declare h date := _hoy(); res jsonb;
begin
  perform _chio(p_k);
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'empresa', empresa, 'modelo', modelo, 'nombre', nombre, 'periodo', periodo, 'hasta', hasta,
           'dias', hasta - h, 'estado', estado, 'confirmado', confirmado, 'nota', nota)
           order by hasta, case empresa when 'Loto Nevada' then 1 when 'Loto Group' then 2 else 3 end, modelo), '[]'::jsonb) into res
    from privado.hacienda where hasta >= h - 45 and hasta <= h + 380;
  return jsonb_build_object('hoy', h, 'plazos', res);
end $fn$;
revoke all on function public.chio_hacienda(text) from public;
grant execute on function public.chio_hacienda(text) to anon, authenticated, service_role;

create or replace function public.chio_hac(p_k text, p_id bigint, p_que text)
returns jsonb
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare n int;
begin
  perform _chio(p_k);
  if p_que not in ('presentado', 'no_toca', 'pendiente', 'confirmar') then return jsonb_build_object('ok', false, 'motivo', 'datos'); end if;
  if p_que = 'confirmar' then update privado.hacienda set confirmado = true where id = p_id;
  else update privado.hacienda set estado = p_que, cuando = now(), confirmado = confirmado or p_que = 'presentado' where id = p_id; end if;
  get diagnostics n = row_count;
  return jsonb_build_object('ok', n = 1);
end $fn$;
revoke all on function public.chio_hac(text, bigint, text) from public;
grant execute on function public.chio_hac(text, bigint, text) to anon, authenticated, service_role;

-- Aviso al móvil: 3 días antes (o menos), una vez, y solo de lo confirmado por Chio que siga sin presentar.
create or replace function privado.hacienda_reloj()
returns int
language plpgsql security definer
set search_path to 'public', 'privado'
as $fn$
declare r record; n int := 0; h date := _hoy();
begin
  for r in select * from privado.hacienda where estado = 'pendiente' and confirmado and avisado is null and hasta - h between 0 and 3 order by hasta, id loop
    begin
      perform privado.avisar('chio', '🏛️ Hacienda · ' || r.empresa || ': el ' || to_char(r.hasta, 'DD/MM') || ' vence ' || r.modelo || ' (' || r.nombre || ', ' || r.periodo || '). Si ya está presentado, márcalo en tu panel.', true);
    exception when others then null; end;
    update privado.hacienda set avisado = now() where id = r.id; n := n + 1;
  end loop;
  return n;
end $fn$;
revoke all on function privado.hacienda_reloj() from public, anon, authenticated;
select cron.schedule('chio-hacienda-reloj', '0 8 * * *', $$select privado.hacienda_reloj()$$);

-- Plazos generales de una sociedad (fechas ya pasadas al lunes cuando caen en sábado o domingo). TODOS «por confirmar».
insert into privado.hacienda (empresa, modelo, nombre, periodo, hasta, nota)
select 'Loto Nevada', x.modelo, x.nombre, x.periodo, x.hasta::date, x.nota
  from (values
    ('Modelo 202', 'Pago a cuenta del Impuesto de Sociedades', '3.er pago 2026', '2026-12-21', 'El 20 cae en domingo.'),
    ('Modelo 111', 'Retenciones de nóminas y profesionales', '4.º trimestre 2026', '2027-01-20', null),
    ('Modelo 115', 'Retenciones de alquileres', '4.º trimestre 2026', '2027-01-20', 'Solo si se pagan alquileres con retención.'),
    ('Modelo 303', 'IVA del trimestre', '4.º trimestre 2026', '2027-02-01', 'El 30 de enero cae en sábado.'),
    ('Modelo 390', 'Resumen anual del IVA', 'Año 2026', '2027-02-01', 'El 30 de enero cae en sábado.'),
    ('Modelo 349', 'Operaciones con la Unión Europea (p. ej. comisiones de Booking)', '4.º trimestre 2026', '2027-02-01', 'Solo si hay facturas de empresas de otros países de la UE.'),
    ('Modelo 190', 'Resumen anual de retenciones de nóminas', 'Año 2026', '2027-02-01', 'El 31 de enero cae en domingo.'),
    ('Modelo 180', 'Resumen anual de retenciones de alquileres', 'Año 2026', '2027-02-01', 'Solo si se presenta el 115.'),
    ('Modelo 347', 'Operaciones con terceros de más de 3.005,06 €', 'Año 2026', '2027-03-01', 'El 28 de febrero cae en domingo.'),
    ('Modelo 111', 'Retenciones de nóminas y profesionales', '1.er trimestre 2027', '2027-04-20', null),
    ('Modelo 115', 'Retenciones de alquileres', '1.er trimestre 2027', '2027-04-20', 'Solo si se pagan alquileres con retención.'),
    ('Modelo 303', 'IVA del trimestre', '1.er trimestre 2027', '2027-04-20', null),
    ('Modelo 349', 'Operaciones con la Unión Europea (p. ej. comisiones de Booking)', '1.er trimestre 2027', '2027-04-20', 'Solo si hay facturas de empresas de otros países de la UE.'),
    ('Modelo 202', 'Pago a cuenta del Impuesto de Sociedades', '1.er pago 2027', '2027-04-20', null),
    ('Modelo 111', 'Retenciones de nóminas y profesionales', '2.º trimestre 2027', '2027-07-20', null),
    ('Modelo 115', 'Retenciones de alquileres', '2.º trimestre 2027', '2027-07-20', 'Solo si se pagan alquileres con retención.'),
    ('Modelo 303', 'IVA del trimestre', '2.º trimestre 2027', '2027-07-20', null),
    ('Modelo 349', 'Operaciones con la Unión Europea (p. ej. comisiones de Booking)', '2.º trimestre 2027', '2027-07-20', 'Solo si hay facturas de empresas de otros países de la UE.'),
    ('Modelo 111', 'Retenciones de nóminas y profesionales', '3.er trimestre 2027', '2027-10-20', null),
    ('Modelo 115', 'Retenciones de alquileres', '3.er trimestre 2027', '2027-10-20', 'Solo si se pagan alquileres con retención.'),
    ('Modelo 303', 'IVA del trimestre', '3.er trimestre 2027', '2027-10-20', null),
    ('Modelo 349', 'Operaciones con la Unión Europea (p. ej. comisiones de Booking)', '3.er trimestre 2027', '2027-10-20', 'Solo si hay facturas de empresas de otros países de la UE.'),
    ('Modelo 202', 'Pago a cuenta del Impuesto de Sociedades', '2.º pago 2027', '2027-10-20', null),
    ('Modelo 202', 'Pago a cuenta del Impuesto de Sociedades', '3.er pago 2027', '2027-12-20', null)
  ) as x(modelo, nombre, periodo, hasta, nota)
on conflict (empresa, modelo, periodo) do nothing;

-- Lo que presenta TODA sociedad, para las tres.
insert into privado.hacienda (empresa, modelo, nombre, periodo, hasta, nota)
select e.empresa, x.modelo, x.nombre, x.periodo, x.hasta::date, x.nota
  from (values ('Loto Nevada'), ('Loto Group'), ('Suite Avalanch')) as e(empresa),
       (values
    ('Libros', 'Legalización de libros en el Registro Mercantil', 'Año 2026', '2027-04-30', null),
    ('Modelo 200', 'Impuesto de Sociedades', 'Año 2026', '2027-07-26', 'El 25 de julio cae en domingo.'),
    ('Cuentas anuales', 'Depósito de cuentas en el Registro Mercantil', 'Año 2026', '2027-07-30', 'Un mes desde que se aprueban (lo normal, el 30 de junio).')
  ) as x(modelo, nombre, periodo, hasta, nota)
on conflict (empresa, modelo, periodo) do nothing;
