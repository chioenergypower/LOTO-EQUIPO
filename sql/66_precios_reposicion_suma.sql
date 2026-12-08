-- 66 · Precios de reposición: precios nuevos de Chio y SUMA de varios objetos con su cantidad (08/12/2026)
--
-- Chio 08/12: olla 12 €; olla pequeña o cacillo (para calentar leche) 8 €; cuchara, cucharita y tenedor 0,80 €;
-- cuchillo de cocina 6 €; cuchillo de comer 0,80 €.
--
-- Qué pasaba: `_precio_repo` aplicaba UN solo precio por reposición (el del nombre más largo que reconocía).
-- «Una olla y 3 cucharitas» salía a 0 € (y con la lista nueva habría salido a 0,80 €).
-- Qué hace ahora: parte el texto por «y», comas, «+» y punto y coma; en cada trozo busca el objeto de la lista
-- (el que más letras reconoce) y lo multiplica por la cantidad escrita AL PRINCIPIO del trozo («3 …», «dos …»;
-- si no hay, 1; tope 30). Suma todo. Si no reconoce nada devuelve NULL (la reposición entra a 0 €, como antes).
-- «Una olla y 3 cucharitas» = 12 + 3 × 0,80 = 14,40 €.
--
-- CAMBIO DE ESTRUCTURA (solo añade): columna nueva `precios_reposicion.patron` (texto): cómo reconocer el objeto
-- en lo que escribe el equipo (expresión regular sobre el texto en minúsculas y sin tildes). Si está vacía se
-- busca el nombre tal cual. No se borra ni se cambia ninguna columna.
-- Supuestos míos: «cuchillo» a secas = de comer (0,80 €); «cazo», «cacito», «ollita» y «olla de/para leche»
-- cuentan como olla pequeña (8 €).
-- Para añadir un precio: insert into precios_reposicion (objeto, precio, origen, patron) values (…).
-- Deshacer: volver a crear `_precio_repo` como estaba en sql de 04/12 (un solo precio); la columna puede quedarse.

alter table public.precios_reposicion add column if not exists patron text;

update public.precios_reposicion set patron = v.patron
from (values
  ('Tostador', '\mtostador'), ('Cafetera', '\mcafetera'), ('Secador', '\msecador'), ('Sartén', '\msarten'),
  ('Plato', '\mplato'), ('Vaso', '\mvaso'), ('Tetera / hervidor', '\m(tetera|hervidor)'),
  ('Tendedero', '\mtendedero'), ('Olla', '\molla')
) as v(objeto, patron)
where precios_reposicion.objeto = v.objeto and precios_reposicion.patron is distinct from v.patron;

insert into public.precios_reposicion (objeto, precio, actualizado, origen, patron)
select v.objeto, v.precio, now(), 'Chio 08/12', v.patron
from (values
  ('Olla pequeña / cacillo', 8.00, '\m(ollas? (muy )?(peque[ñn][a-zñ]*|chic[a-z]*)|ollas? (de|para) (la )?leche|ollita[a-z]*|cacillo[a-z]*|cacito[a-z]*|cazo[a-z]*)'),
  ('Cuchara / cucharita', 0.80, '\mcuchar[a-z]*'),
  ('Tenedor', 0.80, '\mtenedor[a-z]*'),
  ('Cuchillo de comer', 0.80, '\mcuchillo[a-z]*'),
  ('Cuchillo de cocina', 6.00, '\mcuchillos? (de )?(la )?cocina')
) as v(objeto, precio, patron)
where not exists (select 1 from public.precios_reposicion p where p.objeto = v.objeto);

create or replace function public._precio_repo(p_objeto text)
returns numeric
language sql stable
set search_path to 'public'
as $fn$
with t as (
  select lower(translate(coalesce(p_objeto, ''), 'áéíóúÁÉÍÓÚüÜ', 'aeiouAEIOUuU')) as n
), seg as (
  select btrim(s) as s
  from t, regexp_split_to_table(t.n, '\s*(,|;|\+|\n|\my\M|\me\M)\s*') s
  where btrim(s) <> ''
), m as (
  select seg.s,
         (select c.precio
            from precios_reposicion c
            cross join lateral (select case
                     when c.patron is not null then length(substring(seg.s from '(' || c.patron || ')'))
                     when seg.s like '%' || lower(translate(split_part(c.objeto, ' /', 1), 'áéíóúÁÉÍÓÚ', 'aeiouAEIOU')) || '%'
                       then length(split_part(c.objeto, ' /', 1)) end as l) x
           where x.l > 0
           order by x.l desc, c.precio desc limit 1) as precio,
         least(30, greatest(1, coalesce(
           substring(seg.s from '^(\d{1,3})\M')::int,
           case substring(seg.s from '^(dos|tres|cuatro|cinco|seis|siete|ocho|nueve|diez|doce)\M')
             when 'dos' then 2 when 'tres' then 3 when 'cuatro' then 4 when 'cinco' then 5 when 'seis' then 6
             when 'siete' then 7 when 'ocho' then 8 when 'nueve' then 9 when 'diez' then 10 when 'doce' then 12 end,
           1))) as cantidad
  from seg
)
select sum(precio * cantidad) from m where precio is not null
$fn$;
