-- 163 · El aviso de SOLAPE no salta cuando una limpieza de OBRA la hace parte (o todo) del mismo equipo
-- que después hace otros pisos (se hacen seguidas). Nota 651 (16/12/2026).
-- Deshacer: volver a crear la vista quitando la línea «AND NOT (… 'obra' …)».
create or replace view privado.solapes_personas as
 SELECT DISTINCT a.fecha, a.id AS tarea_a, a.apartamento AS piso_a, a.personas AS equipo_a, b.id AS tarea_b, b.apartamento AS piso_b, b.personas AS equipo_b
   FROM tareas_limpieza a
   JOIN tareas_limpieza b ON a.fecha = b.fecha AND a.id < b.id AND a.personas && b.personas
    AND NOT (a.personas @> b.personas AND a.personas <@ b.personas)
    AND NOT ((a.tipo = 'obra' OR b.tipo = 'obra') AND (a.personas <@ b.personas OR b.personas <@ a.personas))
  WHERE a.tipo = ANY (ARRAY['salida','salida-entrada','obra','limpieza'])
    AND b.tipo = ANY (ARRAY['salida','salida-entrada','obra','limpieza'])
    AND a.origen IS DISTINCT FROM 'prueba' AND b.origen IS DISTINCT FROM 'prueba'
    AND a.apartamento <> 'Casa Chio' AND b.apartamento <> 'Casa Chio';
