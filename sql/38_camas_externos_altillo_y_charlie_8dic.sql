-- 38 · Camas de Emilio, Pedro, Belén y Estrella; altillo desde la ficha · 06/12/2026 (Chio, por voz). Solo datos y la vista.
update apartamentos_ficha set camas = '1 cama de matrimonio · 1 litera (abajo cama de matrimonio, arriba 1 de 90) · sofá cama (Chio 06/12)',
       camas_matrimonio = 2, camas_individuales = 1, literas = 1, sofas_cama = 1, sofa_cama = true, actualizado = now() where id = 'Emilio';
insert into apartamentos_ficha(id, camas, camas_matrimonio, camas_individuales, literas, sofas_cama, sofa_cama)
values ('Pedro', '1 cama de 1,35 · 1 sofá cama grande · 1 sofá cama de 90 (Chio 06/12)', 1, 0, 0, 2, true)
on conflict (id) do update set camas = excluded.camas, camas_matrimonio = 1, camas_individuales = 0, literas = 0, sofas_cama = 2, sofa_cama = true, actualizado = now();
-- Belén: sin confirmar (Chio: «preguntémoselo a Yudi»). El sofá cama NO se marca hasta que Yudi conteste.
insert into apartamentos_ficha(id, camas, camas_matrimonio, camas_individuales, literas)
values ('Belén', '4 camas de 90 y quizá sofá cama: por confirmar con Yudi (Chio 06/12)', 0, 4, 0)
on conflict (id) do update set camas = excluded.camas, camas_matrimonio = 0, camas_individuales = 4, literas = 0, actualizado = now();
update apartamentos_ficha set sofa_cama = true, camas = camas || ' · + sofá cama (Chio 06/12)', actualizado = now() where id = 'Estrella' and camas not like '%Chio 06/12%';

-- Altillo: manda la ficha (Sky Fall no tiene: está cerrado); si la ficha no lo dice, Alpes planta 2ª.
create or replace view privado.apartamentos_camas as
select a.id as apartamento, a.edificio, f.camas,
       coalesce(f.camas_matrimonio, 0) + coalesce(f.camas_individuales, 0) as n_camas,
       coalesce(f.literas, 0) as n_literas,
       coalesce(f.sofas_cama, 0) as n_sofa_cama,
       coalesce(f.altillo, a.edificio ~ '^Alpes' and a.planta = '2ª') as tiene_altillo,
       coalesce((select valor ->> a.id from ajustes where clave = 'camas_dificultad'),
         case when f.camas_matrimonio is null and f.camas_individuales is null then null
              when coalesce(f.literas, 0) >= 1 or coalesce(f.camas_matrimonio, 0) + coalesce(f.camas_individuales, 0) >= 5 then 'alta'
              when coalesce(f.altillo, a.edificio ~ '^Alpes' and a.planta = '2ª') or coalesce(f.sofas_cama, 0) >= 1
                   or coalesce(f.camas_matrimonio, 0) + coalesce(f.camas_individuales, 0) >= 4 then 'media'
              else 'baja' end) as dificultad_camas,
       coalesce(f.sofas_cama, 0) >= 1 as ropa_sofa_cama,
       privado.camas_pts(a.id) as puntos
from apartamentos a left join apartamentos_ficha f on f.id = a.id
where a.id <> 'KOMODIN';

-- Martes 08/12: Charlie trabaja (Chio: «si hace falta para el martes 8, mete a Charlie»). Puesto a mano en las tareas de ese día:
-- grupo de 3 Yudi + Denzel + Charlie con Atardecer, Bellevue, Emilio, Hamsa, Shiva y Mulhacén (este venía de José Luis + Seba).
