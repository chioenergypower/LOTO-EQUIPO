-- 67 · Los pisos de SALIDA Y ENTRADA no se activan: quedan listos al terminar la limpieza (08/12/2026)
--
-- Regla de Chio (repetida el 08/12): «cuando sea salida y entrada no hay que activar los pisos… nadie pasa a
-- activar esos pisos. Simplemente se dejan activos». Limpieza los deja activos al terminar.
--
-- Qué pasaba: el programa ya mandaba el aviso «✅ X ya está listo para entrar» al terminar la limpieza
-- (privado.vigia_limpieza), pero en tres sitios seguía esperando a que Recepción pulsara «Activado»:
--   · Control › «Hoy de un vistazo»: «Activados 1 de 2 · Sin activar: Copo».
--   · Aviso de las 16:30 «Entra HOY y sigue sin activar».
--   · La lista que lee Claude (privado.icnea_claude) solo decía «activado sí/no».
-- (La pestaña «Activar pisos» de Recepción se arregla en la app: versión 2026-12-08-listo.)
--
-- Qué hace (solo cambia la CUENTA; no toca tablas ni datos):
--   · rec_control: un piso con entrada hoy cuenta como listo si está activado O si es salida-entrada y la
--     limpieza está terminada. «sin_activar» ya no incluye los de salida-entrada; van aparte en «sin_limpiar».
--   · avisos_reloj: a las 16:30, si es salida-entrada dice «la limpieza sigue sin terminar» (no «sin activar»),
--     y no avisa si ya está limpio. Los avisos abiertos se dan por atendidos al terminar la limpieza.
--   · icnea_claude: añade «listo_para_entrar» y «hay_que_activar» a cada tarea.
-- Si ya está aplicado, no hace nada. Deshacer: el mismo bloque con los textos al revés.

do $$
declare
  f regprocedure; d text; n int; i int; hechos int := 0;
  cambios text[][] := array[
    -- función, texto viejo, texto nuevo, veces que debe aparecer
    array['public.rec_control(text,text)',
          $v$'sin_activar', (select coalesce(jsonb_agg(distinct s.apartamento), '[]') from estancias s where s.llegada = h and s.llegado is null$v$,
          $n$'sin_activar', (select coalesce(jsonb_agg(distinct s.apartamento), '[]') from estancias s where s.llegada = h and s.llegado is null and not exists (select 1 from tareas_limpieza t9 where t9.apartamento = s.apartamento and t9.fecha = h and t9.tipo = 'salida-entrada')$n$, '1'],
    array['public.rec_control(text,text)',
          $v$t.fecha = h and t.activado is not null)$v$,
          $n$t.fecha = h and (t.activado is not null or (t.tipo = 'salida-entrada' and t.fin is not null)))$n$, '2'],
    array['public.rec_control(text,text)',
          $v$'partes_urgentes', (select$v$,
          $n$'sin_limpiar', (select coalesce(jsonb_agg(distinct t9.apartamento), '[]') from tareas_limpieza t9 where t9.fecha = h and t9.tipo = 'salida-entrada' and t9.fin is null and t9.origen is distinct from 'prueba' and exists (select 1 from estancias s where s.apartamento = t9.apartamento and s.llegada = h and s.llegado is null)),
       'partes_urgentes', (select$n$, '1'],
    array['privado.avisos_reloj(timestamptz)',
          $v$and t.fecha = h and t.activado is not null)$v$,
          $n$and t.fecha = h and (t.activado is not null or (t.tipo = 'salida-entrada' and t.fin is not null)))$n$, '1'],
    array['privado.avisos_reloj(timestamptz)',
          $v$': ⚠️ Entra HOY y a las 16:30 sigue sin activar.'$v$,
          $n$case when exists (select 1 from tareas_limpieza t9 where t9.apartamento = r.apartamento and t9.fecha = h and t9.tipo = 'salida-entrada') then ': ⚠️ Entra HOY y a las 16:30 la limpieza sigue sin terminar (salida y entrada: no hay que activarlo).' else ': ⚠️ Entra HOY y a las 16:30 sigue sin activar.' end$n$, '1'],
    array['privado.avisos_reloj(timestamptz)',
          $v$(t.activado is not null or (a.tipo = 'entra_hoy'$v$,
          $n$(t.activado is not null or (t.tipo = 'salida-entrada' and t.fin is not null) or (a.tipo = 'entra_hoy'$n$, '1'],
    array['privado.icnea_claude(text,jsonb)',
          $v$t.activado is not null activado,$v$,
          $n$t.activado is not null activado, (t.activado is not null or (t.tipo = 'salida-entrada' and t.fin is not null)) listo_para_entrar, (t.tipo = 'activar') hay_que_activar,$n$, '1']
  ];
begin
  for i in 1 .. array_length(cambios, 1) loop
    f := cambios[i][1]::regprocedure;
    d := pg_get_functiondef(f);
    if position(cambios[i][3] in d) > 0 then continue; end if;          -- ya aplicado
    n := (length(d) - length(replace(d, cambios[i][2], ''))) / length(cambios[i][2]);
    if n <> cambios[i][4]::int then
      raise exception 'sql/67: en % el trozo % aparece % veces (esperaba %); no toco nada', cambios[i][1], i, n, cambios[i][4];
    end if;
    execute replace(d, cambios[i][2], cambios[i][3]);
    hechos := hechos + 1;
  end loop;
  raise notice 'sql/67: % cambios aplicados', hechos;
end $$;
