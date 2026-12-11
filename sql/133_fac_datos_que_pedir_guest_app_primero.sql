-- sql/133 · Chio 11/12/2026: «siempre se verifique por la guest app antes de pedir nada».
-- Lista para Claude recepción: SOLO estas estancias necesitan que se pidan los datos de factura al huésped.
-- Una estancia entra aquí cuando: está abierta, no tiene datos, pasa de 400 € (no vale ticket) y el huésped YA LLEGÓ
-- (hasta entonces puede registrarse en la guest app de ICNEA, que se lee sola en cada pasada: privado.fac_registro_icnea).
-- Regla: R-11.12-GUEST-APP-ANTES-DE-PEDIR-DATOS. Cómo deshacer: drop view privado.fac_datos_que_pedir;
create or replace view privado.fac_datos_que_pedir as
select e.reserva as huella, e.propietario, e.piso, e.entrada, e.salida, e.total,
       'la guest app no tiene datos válidos (falta el documento o el DNI/NIE no cuadra)'::text as motivo
  from privado.fac_estancias e
 where e.estado = 'abierta' and e.huesped is null
   and e.total > coalesce((select (valor->>'fac_simplificada_max')::numeric from ajustes where clave = 'propietarios_app'), 400)
   and e.entrada <= (now() at time zone 'Europe/Madrid')::date
 order by e.entrada;
revoke all on privado.fac_datos_que_pedir from public, anon, authenticated;
comment on view privado.fac_datos_que_pedir is 'sql/133: a quién pedir datos de factura, solo después de mirar la guest app (Chio 11/12/2026).';
