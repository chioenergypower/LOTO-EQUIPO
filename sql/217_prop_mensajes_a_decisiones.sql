-- 217 · Mensajes de propietarios que «se le pasan a Chio» → SIEMPRE a «Decisiones» de su panel
-- Chio 27/12: «ella dice muchas veces "se lo paso a Chio", pero eso ¿dónde está?»
-- Revisado: de 5 respuestas así en diciembre solo 1 (Blossom) llegó al panel.
-- Ahora la base lo hace sola: si la respuesta al propietario nombra a Chio, se crea la decisión
-- (una por mensaje; enlace = 'prop_mensaje:<id>' para no repetirla; el panel no lo enseña como enlace).

create or replace function privado.prop_mensaje_a_chio()
returns trigger language plpgsql security definer set search_path = public, privado as $$
begin
  if new.respuesta is null or new.respuesta !~* '\mchio\M' then return new; end if;
  if exists (select 1 from privado.chio_pendientes where enlace = 'prop_mensaje:' || new.id) then return new; end if;
  insert into privado.chio_pendientes (tipo, origen, titulo, detalle, piso, enlace)
  values ('decision', 'propietario',
          'Propietario ' || coalesce(new.piso, '') || ': ' || left(regexp_replace(coalesce(new.texto, ''), '\s+', ' ', 'g'), 80),
          'Escribió el ' || to_char(new.creado at time zone 'Europe/Madrid', 'DD/MM') || ': «' || left(coalesce(new.texto, ''), 700) || '»'
            || E'\n\nLe contestamos: «' || left(new.respuesta, 500) || '»'
            || E'\n\nTu respuesta le llega a Claude recepción, que se la contesta al propietario en su app.',
          new.piso, 'prop_mensaje:' || new.id);
  return new;
end $$;

drop trigger if exists prop_mensaje_a_chio on privado.prop_mensajes;
create trigger prop_mensaje_a_chio after insert or update of respuesta on privado.prop_mensajes
  for each row execute function privado.prop_mensaje_a_chio();

-- Los que se quedaron sin llegar (Alpino 17/12, Nordkapp 17/12, Amanecer 23/12, Alpino 25/12)
update privado.prop_mensajes set respuesta = respuesta where id in (21, 23, 37, 51);
-- Blossom (27) ya llegó a mano y Chio la contestó el 21/12: no se toca.
