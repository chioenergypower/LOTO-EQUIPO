-- 65 · Control de Recepción: los relojes que van UNA VEZ AL DÍA salían en rojo «sin datos» (08/12/2026)
--
-- Qué pasaba: `rec_control` solo miraba las 2 últimas horas de cada reloj. Los diarios
-- (compra-recordatorio-diario, llaves-limpieza-revision, prevision-personal-diaria) funcionan bien, pero casi
-- todo el día salían como «🔴 sin datos» y el título decía «3 con fallo». Era una falsa alarma de la pantalla.
-- Qué hace: mira las últimas 26 horas (12 ms). Un reloj sigue saliendo en rojo si está apagado, si su última
-- pasada falló o si lleva más de 26 h sin pasar.
-- No toca tablas, ni relojes, ni permisos. Si ya está aplicado, no hace nada.
-- Deshacer: el mismo bloque cambiando «26 hours» por «2 hours».

do $$
declare d text; viejo text := 'x.start_time > ahora - interval ''2 hours'''; nuevo text := 'x.start_time > ahora - interval ''26 hours'''; n int;
begin
  select pg_get_functiondef('public.rec_control(text,text)'::regprocedure) into d;
  if position(nuevo in d) > 0 then return; end if;
  n := (length(d) - length(replace(d, viejo, ''))) / length(viejo);
  if n <> 1 then raise exception 'sql/65: el trozo aparece % veces; no toco nada', n; end if;
  execute replace(d, viejo, nuevo);
end $$;
