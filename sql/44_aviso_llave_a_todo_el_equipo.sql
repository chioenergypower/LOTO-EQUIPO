-- 44 · El aviso de «No está la llave» llega a TODO el equipo de limpieza en su app · 07/12/2026 (pedido de Chio)
-- «El aviso de la llave lo tienen que tener todos los trabajadores en su aplicación de limpieza.»
-- Antes solo lo recibían dos personas. Ahora: todo el equipo de limpieza activo, menos quien avisa.
-- A quién más se avisa no cambia (ver 43): llave del cliente -> Recepción (llamar) + Claude recepción (escribir al cliente);
-- llave de limpieza -> solo Claude recepción (pregunta a todo el equipo por WhatsApp). Sin cambios de estructura.
-- Migración aplicada: aviso_llave_a_todo_el_equipo_20261207

create or replace function privado.aviso_llave() returns trigger
language plpgsql security definer set search_path to 'public', 'privado' as $function$
declare r record; quien text; cli text; esc text; k record; reg text; v_cliente boolean; v_nom text;
begin
  if new.texto !~ 'URGENTE LLAVE' or coalesce(new.de,'') in ('recepcion','sistema') then return new; end if;
  v_cliente := new.texto ~ 'cliente';
  select nombre into v_nom from equipo where id = new.de;
  select fecha, personas, fin into r from tareas_limpieza
   where apartamento=new.apartamento and origen is distinct from 'prueba' and fecha<current_date
   order by (fin is not null) desc, fecha desc, fin desc nulls last limit 1;
  quien := case when r.fecha is null then 'no consta'
                else coalesce((select string_agg(e.nombre, ', ' order by e.nombre) from equipo e where e.id = any(r.personas)), array_to_string(r.personas,', '))
                     ||' el '||to_char(r.fecha,'DD/MM')||case when r.fin is null then ' (sin marcar terminado)' else '' end end;
  esc := case when v_cliente then 'el cliente no ha dejado la llave' else 'no está la llave de limpieza' end;
  -- A todo el equipo de limpieza, en su app (menos a quien avisa).
  insert into mensajes(de,para,apartamento,texto)
  select 'recepcion', e.id, new.apartamento,
         '🔑 '||new.apartamento||': '||esc||' (avisa '||coalesce(v_nom,new.de)||'). Última vez que se hizo: '||quien||'. '
         ||case when v_cliente then 'Si la has visto o la tienes tú, dilo ya.' else 'Si la tienes tú o sabes quién la tiene, dilo ya: hay que saber dónde está.' end
    from equipo e where e.activo and e.rol = 'limpieza' and e.id is distinct from new.de;
  if v_cliente then
    -- (el aviso a Recepción lleva el último cliente del piso; ese dato vive solo en la base)
    select cliente||' (reserva '||reserva||')' into cli from estancias where apartamento=new.apartamento and salida<=current_date order by salida desc limit 1;
    insert into mensajes(de,para,apartamento,texto) values
     ('sistema','recepcion',new.apartamento,'🔑 LLAVE '||new.apartamento||': '||esc||' (avisa '||coalesce(v_nom,new.de)||'). Última limpieza: '||quien||'. Ya avisado todo el equipo de limpieza. Último cliente: '||coalesce(cli,'no consta')||' → llamarle.'),
     ('sistema','claude',new.apartamento,'🔑 LLAVE DEL CLIENTE · '||new.apartamento||': el cliente no ha dejado la llave (avisa '||coalesce(v_nom,new.de)||'). Recepción le llama. ESCRIBIR AL CLIENTE para saber dónde está la llave.');
  else
    select l.fecha, l.dejada, l.la_tiene, (select e.nombre from equipo e where e.id = l.dejada_por) dejo, (select e.nombre from equipo e where e.id = l.la_tiene) tiene
      into k from llaves_limpieza l where l.apartamento = new.apartamento order by l.fecha desc limit 1;
    reg := case when k.fecha is null then 'sin apuntes'
                when k.dejada is not null then 'la dejó '||coalesce(k.dejo,'?')||' el '||to_char(k.dejada at time zone 'Europe/Madrid','DD/MM HH24:MI')
                when k.la_tiene = 'no_se' then 'el '||to_char(k.fecha,'DD/MM')||' nadie sabía quién la tenía'
                else 'el '||to_char(k.fecha,'DD/MM')||' decían que la tenía '||coalesce(k.tiene,'?')||' y no consta que la dejara' end;
    insert into mensajes(de,para,apartamento,texto) values
     ('sistema','claude',new.apartamento,'🔑 FALTA LLAVE DE LIMPIEZA: '||new.apartamento||'. '||coalesce(v_nom,new.de)||' no la encuentra. Última limpieza: '||quien||'. Último apunte de la llave: '||reg||'. Ya lo tiene todo el equipo de limpieza en su app. PREGUNTAR A TODO EL EQUIPO POR WHATSAPP hasta que aparezca quién la tiene.');
  end if;
  return new;
end $function$;
