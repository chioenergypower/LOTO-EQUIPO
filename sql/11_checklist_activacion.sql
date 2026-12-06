-- 11 · Checklist de activación por apartamento (Chio 06/12/2026)
-- Al ir a marcar un piso como «Activado» (app de Limpieza y pestaña «Activar pisos» de Recepción),
-- si el piso tiene comprobaciones apuntadas aquí, la app las enseña con casillas y no deja
-- terminar hasta marcarlas todas.
--
-- Solo AÑADE una tabla y una función. No cambia ni borra nada de lo que ya existe.
-- Sin datos personales ni códigos: solo el nombre del piso y el texto de cada comprobación.
-- Para añadir un piso nuevo o cambiar un texto no hace falta tocar las apps: basta una fila aquí.

create table if not exists public.checklist_activacion (
  id          bigint generated always as identity primary key,
  apartamento text        not null,              -- igual que en tareas_limpieza.apartamento (p. ej. 'Mulhacén')
  orden       int         not null default 1,    -- en qué orden sale
  texto       text        not null check (length(btrim(texto)) between 3 and 200),
  activo      boolean     not null default true, -- para quitar una comprobación sin borrarla
  creado      timestamptz not null default now(),
  unique (apartamento, texto)
);

comment on table public.checklist_activacion is
  'Comprobaciones que la app pide marcar antes de dar un piso por activado. Una fila por comprobación.';

-- Nadie lee la tabla directamente: solo a través de la función, con el enlace personal.
alter table public.checklist_activacion enable row level security;
revoke all on public.checklist_activacion from anon, authenticated;

-- Devuelve { "Mulhacén": ["texto 1", "texto 2", …], … } a cualquier persona del equipo con enlace válido.
create or replace function public.checklist_activar(p_k text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  perform _quien(p_k);   -- lanza «enlace_no_valido» si la clave no es de alguien activo
  return coalesce((
    select jsonb_object_agg(s.apartamento, s.items)
    from (select apartamento, jsonb_agg(texto order by orden, id) as items
          from checklist_activacion where activo group by apartamento) s
  ), '{}'::jsonb);
end $$;

revoke all on function public.checklist_activar(text) from public, authenticated;
grant execute on function public.checklist_activar(text) to anon;

-- Contenido inicial: Mulhacén
insert into public.checklist_activacion (apartamento, orden, texto) values
  ('Mulhacén', 1, 'Cuadro de luz general subido (detrás de la puerta de entrada)'),
  ('Mulhacén', 2, 'Calefacción encendida'),
  ('Mulhacén', 3, '🔒 Termo SIN candado en la pantalla táctil (si tiene candado, no calienta el agua)')
on conflict (apartamento, texto) do nothing;

-- Para añadir otro piso más adelante (ejemplo):
--   insert into public.checklist_activacion (apartamento, orden, texto) values ('Veleta', 1, 'Lo que haya que comprobar');
-- Para quitar una comprobación sin borrarla:
--   update public.checklist_activacion set activo = false where apartamento = 'Mulhacén' and texto like 'Calefacción%';
