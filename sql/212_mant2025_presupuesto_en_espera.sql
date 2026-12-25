-- 212 · 25/12/2026: antes de cobrar un PRESUPUESTO al propietario hay que preguntarle si quiere factura o no.
-- Las líneas en espera no se restan en la liquidación. Aplicado en producción con apply_migration.
alter table privado.prop_mant_2025 add column if not exists en_espera boolean not null default false;
alter table privado.prop_mant_2025 add column if not exists factura text;  -- null = sin preguntar; 'si' | 'no'
drop view if exists privado.prop_mant_2025_lineas;  -- vista (no datos): se rehace con las columnas nuevas
create view privado.prop_mant_2025_lineas as
with b as (
  select m.*, m.mano_obra + m.material as base,
         round(sum(m.mano_obra + m.material) over (partition by m.piso) * 0.21, 2) as iva_piso,
         row_number() over (partition by m.piso order by m.orden desc) = 1 as ultima
    from privado.prop_mant_2025 m where not m.en_espera)
select b.*, case when b.ultima then b.iva_piso - coalesce(sum(round(b.base * 0.21, 2)) over (partition by b.piso) - round(b.base * 0.21, 2), 0)
                 else round(b.base * 0.21, 2) end as iva
  from b;
-- (en producción se marcaron en espera las partidas del presupuesto pendiente)
update privado.prop_mant_2025 set en_espera = true where origen = 'presupuesto' and factura is null;
