-- 164 · Router principal en la lista de «Activar pisos» (Chio 15/12, R-15.12-ROUTER-PRINCIPAL-SIEMPRE-CONECTADO).
-- Deshacer: update checklist_activacion set activo=false where texto like '📶 Router encendido%';
insert into checklist_activacion(apartamento, orden, texto)
select v.a, 9, '📶 Router encendido y cuadro de luz conectado (da WiFi a: '||v.f||')'
from (values ('Edén','Atardecer'),('Horizonte','Alpino, Hamsa, Sierra de Mariola, Terralta'),('Loto','Alma, Ganesh, Lakhasmi, Luz, Valle'),('Nieve','Blessed, Cielo, Laguna, Montaña, Nordkapp, Sunset'),('Nirvana','Copo, Luna'),('Luna','Sol'),('Silencio','Amanecer')) v(a,f)
where not exists (select 1 from checklist_activacion c where c.apartamento=v.a and c.texto like '📶 Router encendido%');
