-- 88 · Reservas que NO cuentan en Admin ni en el rendimiento
-- Aplicado en real el 09/12/2026 ~20:15 (revisión automática de Code).
-- Regla de Chio R-09.12-HIMALAYA-NOV-NO-CONTABILIZA: la reserva de Himalaya del 20 al 21/11/2026
-- no es de Himalaya ni de su propietaria; no se cobra nada. Himalaya en noviembre = 0 reservas, 0 €.
--
-- Qué hace:
--   · tabla privado.reservas_no_cuentan (clave de la reserva + motivo);
--   · vista privado.icnea_reservas_cuentan = icnea_reservas sin las de esa tabla;
--   · public.chio_admin, public.chio_admin_grupo y public.chio_rendimiento leen la vista
--     en vez de la tabla (único cambio: el nombre detrás de «from»).
-- No se toca privado.icnea_reservas ni nada de ICNEA. El calendario y las limpiezas siguen igual.
--
-- Probado: copias de las tres funciones sin la comprobación de la llave, 62 resultados
-- (Admin general, Admin de cada piso, 6 grupos, rendimiento de sep–dic) antes y después de
-- apuntar la reserva: solo cambian «Admin · Himalaya» (noviembre: 1 estancia de propietario → 0)
-- y «Rendimiento · noviembre» (Himalaya deja de salir con 140 € pendientes). El resto, idéntico.
--
-- Para excluir otra reserva:
--   insert into privado.reservas_no_cuentan(clave, motivo)
--     select clave, '<quién lo dijo, cuándo y por qué>' from privado.icnea_reservas where apartamento = '…' and entrada = '…';
-- Para que una vuelva a contar: delete from privado.reservas_no_cuentan where clave = '…';
--
-- CÓMO DESHACERLO TODO: repetir el bloque «do» de abajo cambiando el orden del replace
-- ('from privado.icnea_reservas_cuentan ' → 'from privado.icnea_reservas '), y después
--   drop view privado.icnea_reservas_cuentan; drop table privado.reservas_no_cuentan;
-- Ojo: la vista usa «r.*»; antes de borrar o cambiar de tipo una columna de icnea_reservas hay que rehacer la vista.

create table if not exists privado.reservas_no_cuentan (
  clave text primary key,
  motivo text not null,
  creado timestamptz not null default now()
);
alter table privado.reservas_no_cuentan enable row level security;
comment on table privado.reservas_no_cuentan is 'Reservas de ICNEA que NO cuentan en Admin ni en el rendimiento (sql/88). clave = privado.icnea_reservas.clave. Para que vuelva a contar: borrar su fila.';

create or replace view privado.icnea_reservas_cuentan with (security_invoker = true) as
  select r.* from privado.icnea_reservas r
   where not exists (select 1 from privado.reservas_no_cuentan e where e.clave = r.clave);
comment on view privado.icnea_reservas_cuentan is 'icnea_reservas sin las de privado.reservas_no_cuentan. La usan chio_admin, chio_admin_grupo y chio_rendimiento (sql/88).';

do $$
declare f record; d text; n int;
begin
  for f in select p.oid, p.proname from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
            where ns.nspname = 'public' and p.proname in ('chio_admin', 'chio_admin_grupo', 'chio_rendimiento') loop
    d := pg_get_functiondef(f.oid);
    n := (length(d) - length(replace(d, 'from privado.icnea_reservas ', ''))) / length('from privado.icnea_reservas ');
    if n = 0 then raise exception 'sin cambios en %', f.proname; end if;
    execute replace(d, 'from privado.icnea_reservas ', 'from privado.icnea_reservas_cuentan ');
  end loop;
end $$;

insert into privado.reservas_no_cuentan(clave, motivo)
  select r.clave, 'Chio 09/12/2026: Himalaya 20–21/11/2026 no es de Himalaya ni de su propietaria; no se cobra nada (regla R-09.12-HIMALAYA-NOV-NO-CONTABILIZA)'
    from privado.icnea_reservas r
   where r.apartamento = 'Himalaya' and r.entrada = date '2026-11-20' and r.salida = date '2026-11-21' and r.icnea_alojamiento = 31051015
  on conflict do nothing;
