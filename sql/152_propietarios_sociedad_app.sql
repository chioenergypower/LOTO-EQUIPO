-- sql/152 · propietarios_sociedad_152_20261215 (aplicada el 15/12/2026, OK de Chio)
-- Los 7 pisos con sociedad (Alpino, Atlas, Cumbres Blancas, Estrella, Himalaya,
-- Sierra de Mariola, Dúplex de Valsaín) entran en la app de propietarios.
-- Sin facturas a huéspedes: facturas_activas=false y en propietarios_app.fac_fuera
-- hasta que cada sociedad dé su OK. Efecto: reserva_minima() = 140 € también en estos pisos.
insert into privado.prop_propietarios (id, nombre, pisos, activo, max_moviles, facturas_activas, serie)
values
 ('alpino','Alpino',array['Alpino'],true,3,false,'ALPINO'),
 ('atlas','Atlas',array['Atlas'],true,3,false,'ATLAS'),
 ('cumbres','Cumbres Blancas',array['Cumbres Blancas'],true,3,false,'CUMBRES'),
 ('estrella','Estrella',array['Estrella'],true,3,false,'ESTRELLA'),
 ('himalaya','Himalaya',array['Himalaya'],true,3,false,'HIMALAYA'),
 ('mariola','Sierra de Mariola',array['Sierra de Mariola'],true,3,false,'MARIOLA'),
 ('valsain','Dúplex de Valsaín',array['Dúplex de Valsaín'],true,3,false,'VALSAIN')
on conflict (id) do nothing;
update ajustes set valor = jsonb_set(valor, '{fac_fuera}',
  coalesce(valor->'fac_fuera','[]'::jsonb) || '["alpino","atlas","cumbres","estrella","himalaya","mariola","valsain"]'::jsonb)
where clave = 'propietarios_app';
