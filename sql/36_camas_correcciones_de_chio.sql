-- 36 · Camas: correcciones de Chio · 06/12/2026 (noche). Solo datos; no cambia la estructura.
-- Antes: Copo mat 1, ind 4, literas 2 · Sunny mat 1, ind 5, literas 2 · Blossom y Edén literas 0.
-- Ojo: privado.camas_pts suma 2 puntos si el texto de «camas» contiene la palabra «litera».
update apartamentos_ficha set camas = 'Altillo: 2 camas de 90 · Habitación: 1 cama de 1,50 (Chio 06/12)',
       camas_matrimonio = 1, camas_individuales = 2, literas = 0, actualizado = now() where id = 'Copo';
update apartamentos_ficha set camas = '1 litera (2 camas de 90) · Habitación: 1 cama de 1,35 o 1,50, medida por confirmar (Chio 06/12)',
       camas_matrimonio = 1, camas_individuales = 2, literas = 1, actualizado = now() where id = 'Sunny';
update apartamentos_ficha set camas = 'D1: 1 doble · D2: 4 camas de 90, todas a ras de suelo (Chio 06/12) · salón: sofá cama', actualizado = now() where id = 'Aire';
update apartamentos_ficha set camas = camas || ' · camas grandes, algunas en litera (Chio 06/12)', literas = 1, actualizado = now()
 where id in ('Blossom', 'Edén') and camas not like '%Chio 06/12%';

-- Dificultad según Chio: las más complicadas son Alma, Alpino, Dúplex de Valsaín, Himalaya, Blossom y Edén.
-- Copo, Sunny, Atardecer y Shiva no lo son tanto: pasan a media (Copo sale media por la regla).
update ajustes set valor = valor || '{"Sunny": "media", "Atardecer": "media", "Shiva": "media"}'::jsonb where clave = 'camas_dificultad';
