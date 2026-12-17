-- 172 · Tipo de tarea «revisar» (Chio 17/12, notas 766/788: Pedro el 21/12, revisar sin limpiar).
-- No cuenta como limpieza: ni minutos, ni cuentas de externos, ni repartos.
-- Deshacer: borrar/cambiar antes las tareas 'revisar' y volver a crear la restricción sin 'revisar'.
alter table public.tareas_limpieza drop constraint tareas_limpieza_tipo_check;
alter table public.tareas_limpieza add constraint tareas_limpieza_tipo_check
  check (tipo = any (array['salida','entrada','salida-entrada','activar','apagar','obra','revisar']));
