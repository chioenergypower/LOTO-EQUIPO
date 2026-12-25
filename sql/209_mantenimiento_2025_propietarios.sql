-- 209 · Mantenimiento 2025 a propietarios (Chio 25/12/2026). Arreglos de 2025 de partes en papel (sin fecha) y un presupuesto
-- de Sierra de Mariola que no se descontaron nunca. Se restan de la liquidación desde diciembre de 2026, al final y de la parte
-- del propietario, sin dejar nunca un pago en negativo: lo que no cabe pasa al siguiente pago y se ve como pendiente.
-- Mano de obra 30 €/h sin IVA; material sin IVA; IVA 21 % sobre el total de cada piso (redondeado a 2 decimales); se descuenta el total con IVA.
-- Sin Belén (no tiene liquidación en la app) ni los pisos de Loto. No toca Holded (liq_mes_holded solo mira «loto» y «detalle»).
create table if not exists privado.prop_mant_2025 (
  id text primary key,                       -- MANT-2025-<PISO>-<n>: no se puede cargar dos veces
  piso text not null,
  orden int not null,
  descripcion text not null,
  minutos numeric,                           -- null = precio cerrado sin horas
  mano_obra numeric not null default 0,      -- sin IVA
  materiales jsonb not null default '[]',    -- [{concepto, precio sin IVA}]
  material numeric not null default 0,       -- suma de materiales sin IVA
  precio_cerrado boolean not null default false,
  origen text not null,                      -- 'parte en papel' | 'presupuesto'
  fecha date not null default '2025-12-31',
  fecha_nota text not null default '2025, sin fecha exacta',
  documento bigint,                          -- prop_documentos.id del presupuesto (PDF), cuando llegue
  creado timestamptz not null default now()
);
create table if not exists privado.prop_mant_2025_cobros (   -- lo descontado en cada liquidación ya cerrada
  piso text not null, mes text not null, importe numeric not null, creado timestamptz not null default now(),
  primary key (piso, mes));
alter table privado.prop_mant_2025 enable row level security;
alter table privado.prop_mant_2025_cobros enable row level security;

-- Líneas con IVA repartido (la última línea de cada piso se queda los céntimos, para que sumen el IVA del piso).
create or replace view privado.prop_mant_2025_lineas as
with b as (
  select m.*, m.mano_obra + m.material as base,
         round(sum(m.mano_obra + m.material) over (partition by m.piso) * 0.21, 2) as iva_piso,
         row_number() over (partition by m.piso order by m.orden desc) = 1 as ultima
    from privado.prop_mant_2025 m)
select b.*, case when b.ultima then b.iva_piso - coalesce(sum(round(b.base * 0.21, 2)) over (partition by b.piso) - round(b.base * 0.21, 2), 0)
                 else round(b.base * 0.21, 2) end as iva
  from b;

create or replace function privado.mant2025_cargo(p_piso text, p_mes text, p_disp numeric)
 returns jsonb language plpgsql stable security definer set search_path to 'public', 'privado'
as $function$
declare tot numeric; prev numeric := 0; m text := '2026-12'; c numeric; aplic numeric; lin jsonb; acum numeric := 0; x record; fijo numeric;
begin
  if p_mes < '2026-12' then return null; end if;
  select sum(base + iva) into tot from privado.prop_mant_2025_lineas where piso = p_piso;
  if tot is null then return null; end if;
  while m < p_mes loop
    select importe into c from privado.prop_mant_2025_cobros where piso = p_piso and mes = m;
    if c is null then
      select coalesce(sum((e->>'importe')::numeric), 0) into c from jsonb_array_elements(coalesce(privado.prop_mes_json(p_piso, m)->'cargos', '[]')) e where e->>'tipo' = 'mant2025';
    end if;
    prev := prev + c;
    m := to_char((m || '-01')::date + interval '1 month', 'YYYY-MM');
  end loop;
  if tot - prev <= 0 then return null; end if;
  select importe into fijo from privado.prop_mant_2025_cobros where piso = p_piso and mes = p_mes;
  aplic := coalesce(fijo, least(tot - prev, greatest(coalesce(p_disp, 0), 0)));
  lin := '[]';
  for x in select * from privado.prop_mant_2025_lineas where piso = p_piso order by orden loop
    acum := acum + x.base + x.iva;
    lin := lin || jsonb_build_object('id', x.id, 'descripcion', x.descripcion, 'minutos', x.minutos, 'mano_obra', x.mano_obra,
      'materiales', x.materiales, 'material', x.material, 'precio_cerrado', x.precio_cerrado, 'origen', x.origen, 'fecha', x.fecha_nota,
      'base', x.base, 'iva', x.iva, 'total', x.base + x.iva,
      'estado', case when acum <= prev + aplic then 'cobrado' else 'pendiente' end,
      'falta', greatest(least(acum - prev - aplic, x.base + x.iva), 0));
  end loop;
  return jsonb_build_object('tipo', 'mant2025', 'fecha', ((p_mes || '-01')::date + interval '1 month' - interval '1 day')::date,
    'concepto', 'Mantenimiento 2025' || case when aplic < tot - prev then ' (parte)' else '' end,
    'importe', aplic, 'total', tot, 'base', (select sum(base) from privado.prop_mant_2025_lineas where piso = p_piso),
    'iva', (select sum(iva) from privado.prop_mant_2025_lineas where piso = p_piso),
    'ya_descontado', prev, 'queda', tot - prev - aplic, 'lineas', lin);
end $function$;

-- La liquidación (prop_mes_json de 2 argumentos) resta el mantenimiento 2025 al final, con lo que quede disponible.
do $$
declare d text;
begin
  select pg_get_functiondef(p.oid) into d from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'privado' and p.proname = 'prop_mes_json' and p.pronargs = 2;
  if position('mant2025_cargo' in d) > 0 then return; end if;
  if position('propia boolean; v_prop numeric;' in d) = 0 or position('  neto := v_prop - coalesce((x->>''internet'')::numeric, 0)' in d) = 0 then
    raise exception 'prop_mes_json ha cambiado: revisar a mano';
  end if;
  d := replace(d, 'propia boolean; v_prop numeric;', 'propia boolean; v_prop numeric; mj jsonb;');
  d := replace(d, '  neto := v_prop - coalesce((x->>''internet'')::numeric, 0)',
    '  if p_mes >= ''2026-12'' and not propia then  -- sql/209: mantenimiento 2025, nunca deja el pago en negativo' || chr(10) ||
    '    mj := privado.mant2025_cargo(p_piso, p_mes, greatest(v_prop - coalesce((x->>''internet'')::numeric, 0) - coalesce((x->>''estancias_prop_eur'')::numeric, 0) - car_eur, 0));' || chr(10) ||
    '    if mj is not null then car := car || mj; car_eur := car_eur + (mj->>''importe'')::numeric; end if;' || chr(10) ||
    '  end if;' || chr(10) ||
    '  neto := v_prop - coalesce((x->>''internet'')::numeric, 0)');
  execute d;
end $$;

-- Al cerrarse un mes, se apunta lo descontado (queda «cobrado» con ese mes y ya no cambia).
create or replace function privado.mant2025_cerrar()
 returns int language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare p text; m text; hasta text := to_char(_hoy(), 'YYYY-MM'); c numeric; n int := 0;
begin
  for p in select distinct piso from privado.prop_mant_2025 loop
    m := '2026-12';
    while m < hasta loop
      if not exists (select 1 from privado.prop_mant_2025_cobros where piso = p and mes = m) then
        select coalesce(sum((e->>'importe')::numeric), 0) into c from jsonb_array_elements(coalesce(privado.prop_mes_json(p, m)->'cargos', '[]')) e where e->>'tipo' = 'mant2025';
        insert into privado.prop_mant_2025_cobros (piso, mes, importe) values (p, m, c) on conflict do nothing;
        n := n + 1;
      end if;
      m := to_char((m || '-01')::date + interval '1 month', 'YYYY-MM');
    end loop;
  end loop;
  return n;
end $function$;
revoke all on function privado.mant2025_cerrar() from public, anon, authenticated;
revoke all on function privado.mant2025_cargo(text, text, numeric) from public, anon, authenticated;
select cron.schedule('mant2025-cerrar', '15 3 * * *', 'select privado.mant2025_cerrar()');

-- Los 35 arreglos (on conflict: si se vuelve a ejecutar, no se duplica nada).
insert into privado.prop_mant_2025 (id, piso, orden, descripcion, minutos, mano_obra, materiales, material, precio_cerrado, origen) values
('MANT-2025-AIRE-1','Aire',1,'3 enchufes nuevos; cambio de 5 bombillas: 2 en el salón, 1 en la escalera y 2 en el baño',60,30,'[{"concepto": "3 enchufes", "precio": 15}, {"concepto": "5 bombillas LED", "precio": 20}]'::jsonb,35,false,'parte en papel'),
('MANT-2025-ALMA-1','Alma',1,'Cambio de 2 bombillas en la habitación principal',30,15,'[{"concepto": "2 bombillas LED", "precio": 8}]'::jsonb,8,false,'parte en papel'),
('MANT-2025-ALPINO-1','Alpino',1,'Arreglo del suelo del salón: sustitución de una lama de parquet',150,75,'[{"concepto": "Lama de parquet y adhesivo", "precio": 20}]'::jsonb,20,false,'parte en papel'),
('MANT-2025-ALPINO-2','Alpino',2,'Cuarto del termo: colocación de suelo nuevo de porcelánico; traslado y colocación de la lavadora nueva; pintura de todo el cuarto del termo',330,165,'[{"concepto": "Lavadora nueva (345 € con IVA)", "precio": 285.12}, {"concepto": "Suelo porcelánico (85 € con IVA)", "precio": 70.25}, {"concepto": "Pintura del cuarto (precio cerrado)", "precio": 120}]'::jsonb,475.37,false,'parte en papel'),
('MANT-2025-AMANECER-1','Amanecer',1,'Cambio de bombilla en la habitación principal',30,15,'[{"concepto": "Bombilla LED", "precio": 4}]'::jsonb,4,false,'parte en papel'),
('MANT-2025-ATLAS-1','Atlas',1,'Arreglo de la bisagra del armario',60,30,'[]'::jsonb,0,false,'parte en papel'),
('MANT-2025-BELLEVUE-1','Bellevue',1,'Arreglo de la campana extractora; sustitución de las rejillas y la bombilla de la campana',90,45,'[{"concepto": "Bombilla LED", "precio": 4}, {"concepto": "Rejillas de campana", "precio": 15}]'::jsonb,19,false,'parte en papel'),
('MANT-2025-BLESSED-1','Blessed',1,'Cambio de bombilla en el salón; cambio de las manivelas de la habitación principal; arreglo de la manivela de la primera puerta',120,60,'[{"concepto": "Bombilla LED", "precio": 4}, {"concepto": "Juego de manivelas", "precio": 18}]'::jsonb,22,false,'parte en papel'),
('MANT-2025-BLOSSOM-1','Blossom',1,'Cambio de la manivela de la puerta del baño',30,15,'[{"concepto": "Manivela", "precio": 18}]'::jsonb,18,false,'parte en papel'),
('MANT-2025-BLOSSOM-2','Blossom',2,'Arreglo del desagüe del plato de ducha',120,60,'[]'::jsonb,0,false,'parte en papel'),
('MANT-2025-CUMBRES-BLANCAS-1','Cumbres Blancas',1,'Cambio del mecanismo de la cisterna del váter',90,45,'[{"concepto": "Mecanismo de cisterna", "precio": 25}]'::jsonb,25,false,'parte en papel'),
('MANT-2025-DUPLEX-DE-VALSAIN-1','Dúplex de Valsaín',1,'Cambio de la manguera de la ducha',15,7.5,'[{"concepto": "Manguera de ducha", "precio": 10}]'::jsonb,10,false,'parte en papel'),
('MANT-2025-DUPLEX-DE-VALSAIN-2','Dúplex de Valsaín',2,'Arreglo de los cajones (estaban desanclados y hubo que pegarlos); arreglo de la litera; cambio de bombilla',120,60,'[{"concepto": "Bombilla LED", "precio": 4}]'::jsonb,4,false,'parte en papel'),
('MANT-2025-EDEN-1','Edén',1,'Arreglo de la tele de la habitación superior',30,15,'[]'::jsonb,0,false,'parte en papel'),
('MANT-2025-GANESH-1','Ganesh',1,'Arreglo de la cama y del armario; cambio de bombilla',30,15,'[{"concepto": "Bombilla LED", "precio": 4}]'::jsonb,4,false,'parte en papel'),
('MANT-2025-GANESH-2','Ganesh',2,'Cambio de la cerradura de seguridad de la puerta principal',60,30,'[{"concepto": "Cerradura de seguridad (45 € con IVA)", "precio": 37.19}]'::jsonb,37.19,false,'parte en papel'),
('MANT-2025-GUARIDA-1','Guarida',1,'Cambio del suelo del cuarto de la lavadora; pintura del cuarto entero (mano de obra a precio cerrado)',null,240,'[{"concepto": "Material de suelo y pintura (120 € con IVA)", "precio": 99.17}]'::jsonb,99.17,true,'parte en papel'),
('MANT-2025-HIMALAYA-1','Himalaya',1,'Retirada de la persiana dañada; arreglo de una fuga de agua en el cuarto de la lavadora',120,60,'[]'::jsonb,0,false,'parte en papel'),
('MANT-2025-IRIS-1','Iris',1,'Mantenimiento y limpieza de la estufa de pellets; retirada del pellet',150,75,'[]'::jsonb,0,false,'parte en papel'),
('MANT-2025-IRIS-2','Iris',2,'Cambio de la lámpara del baño; arreglo del cajetín',60,30,'[{"concepto": "Lámpara de baño", "precio": 25}]'::jsonb,25,false,'parte en papel'),
('MANT-2025-IRIS-3','Iris',3,'Cambio de la alcachofa de la ducha',30,15,'[{"concepto": "Alcachofa de ducha", "precio": 15}]'::jsonb,15,false,'parte en papel'),
('MANT-2025-LAGUNA-1','Laguna',1,'Arreglo de bombilla y enchufe en la habitación principal; apretar llave y mangueras',45,22.5,'[{"concepto": "Bombilla LED", "precio": 4}]'::jsonb,4,false,'parte en papel'),
('MANT-2025-LAGUNA-2','Laguna',2,'Arreglo de la mesa del altillo; sustitución del enchufe de la habitación; arreglo de la escalera; cambio de la bombilla del baño',90,45,'[{"concepto": "Enchufe", "precio": 5}, {"concepto": "Bombilla LED", "precio": 4}]'::jsonb,9,false,'parte en papel'),
('MANT-2025-NATURE-1','Nature',1,'Arreglo del lavabo del baño; arreglo de la puerta del armario',90,45,'[]'::jsonb,0,false,'parte en papel'),
('MANT-2025-NORDKAPP-1','Nordkapp',1,'Cambio de enchufe en el salón; arreglo de la puerta de la cocina; revisión y arreglo del termo',90,45,'[{"concepto": "Enchufe", "precio": 5}]'::jsonb,5,false,'parte en papel'),
('MANT-2025-QUEEN-1','Queen',1,'Arreglo de la manivela de la puerta; cambio de bombilla',90,45,'[{"concepto": "Bombilla LED", "precio": 4}]'::jsonb,4,false,'parte en papel'),
('MANT-2025-SIERRA-DE-MARIOLA-1','Sierra de Mariola',1,'Arreglo de la cama; arreglo del extractor de la cocina y sustitución de rejillas; arreglo de la baldosa del escalón de la escalera',120,60,'[{"concepto": "Rejillas de extractor", "precio": 15}]'::jsonb,15,false,'parte en papel'),
('MANT-2025-SIERRA-DE-MARIOLA-2','Sierra de Mariola',2,'Saneamiento de la zona a reparar en la cubierta, retirada de escombros y limpieza',null,0,'[{"concepto": "Precio cerrado del presupuesto (mano de obra y material)", "precio": 280}]'::jsonb,280,true,'presupuesto'),
('MANT-2025-SIERRA-DE-MARIOLA-3','Sierra de Mariola',3,'Tabique de macizo en la pared, sobre el cerramiento de pladur existente',null,0,'[{"concepto": "Precio cerrado del presupuesto (mano de obra y material)", "precio": 370}]'::jsonb,370,true,'presupuesto'),
('MANT-2025-SIERRA-DE-MARIOLA-4','Sierra de Mariola',4,'Reparación del forjado en la cubierta con macizo, hormigón y refuerzo de estructura metálica',null,0,'[{"concepto": "Precio cerrado del presupuesto (mano de obra y material)", "precio": 450}]'::jsonb,450,true,'presupuesto'),
('MANT-2025-SIERRA-DE-MARIOLA-5','Sierra de Mariola',5,'Impermeabilización del forjado con alquitrán y tela asfáltica nueva, cubierta con cemento de reparación',null,0,'[{"concepto": "Precio cerrado del presupuesto (mano de obra y material)", "precio": 780}]'::jsonb,780,true,'presupuesto'),
('MANT-2025-SIERRA-DE-MARIOLA-6','Sierra de Mariola',6,'Sustitución del termo de 100 l por uno de 150 l, con latiguillos y manguitos nuevos',null,0,'[{"concepto": "Precio cerrado del presupuesto (mano de obra y material)", "precio": 650}]'::jsonb,650,true,'presupuesto'),
('MANT-2025-SIERRA-DE-MARIOLA-7','Sierra de Mariola',7,'Instalación de bote sifónico en el lavabo del baño y cambio de tuberías de desagüe',null,0,'[{"concepto": "Precio cerrado del presupuesto (mano de obra y material)", "precio": 85}]'::jsonb,85,true,'presupuesto'),
('MANT-2025-SIERRA-DE-MARIOLA-8','Sierra de Mariola',8,'Sustitución del tubo de la válvula de sobrepresión del termo para evitar fugas',null,0,'[{"concepto": "Precio cerrado del presupuesto (mano de obra y material)", "precio": 75}]'::jsonb,75,true,'presupuesto'),
('MANT-2025-SUNNY-1','Sunny',1,'Arreglo de la llave del termo; cambio de la lámpara de la primera habitación',120,60,'[{"concepto": "Lámpara de techo", "precio": 25}]'::jsonb,25,false,'parte en papel')
on conflict (id) do nothing;
