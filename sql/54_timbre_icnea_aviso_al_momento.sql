-- 54 · «Timbre» de ICNEA: aviso al momento de reservas nuevas / cambios / cancelaciones (Chio 07/12/2026: «el aviso al momento de INEA también. Hazlo.»)
-- Cómo funciona: ICNEA (booking_notification) llama a https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/icnea-aviso
-- cada vez que entra, cambia o se cancela una reserva. La función NO se fía del contenido: solo apunta los números de
-- reserva (cifras) en privado.icnea_avisos y, como mucho una vez por minuto, lanza en el acto la sincronización de ICNEA
-- (icnea-sync, la misma que ya corre cada 3 min) y, 2 minutos después, el paso a limpieza. Así lo nuevo llega en 1-2 min.
-- Si alguien que no es ICNEA llama al timbre, lo único que consigue es adelantar una sincronización normal.
-- Falta: que ICNEA configure esa dirección (borrador de correo preparado en Outlook de lotogroupsl, sin enviar).
-- Deshacer: borrar la función icnea-aviso o pedir a ICNEA que quite la dirección; la tabla no molesta.

create table if not exists privado.icnea_avisos (
  id bigserial primary key,
  ts timestamptz not null default now(),
  reservas text[] not null default '{}',   -- solo cifras (números de reserva de ICNEA)
  tipo text,                                -- lo que diga ICNEA (new / modify / cancel…), recortado
  lanzado boolean not null default false    -- si este aviso lanzó la sincronización
);
alter table privado.icnea_avisos enable row level security;
comment on table privado.icnea_avisos is 'Timbre de ICNEA (sql/54, 07/12/2026): avisos al momento de reservas. Solo números de reserva. Privada.';

create or replace function public.icnea_aviso_recibido(p jsonb)
returns jsonb language plpgsql security definer set search_path = public, privado as $$
declare v_res text[]; v_lanzar boolean; v_n int;
begin
  -- freno: como mucho 300 avisos guardados por hora
  select count(*) into v_n from privado.icnea_avisos where ts > now() - interval '1 hour';
  if v_n >= 300 then return jsonb_build_object('ok', true, 'guardado', false); end if;

  select coalesce(array_agg(distinct x), '{}') into v_res
    from (select jsonb_array_elements_text(coalesce(p->'reservas', '[]'::jsonb)) x) s
   where x ~ '^\d{3,9}$';
  v_res := v_res[1:20];
  v_lanzar := not exists (select 1 from privado.icnea_avisos where lanzado and ts > now() - interval '60 seconds');

  insert into privado.icnea_avisos(reservas, tipo, lanzado) values (v_res, left(p->>'tipo', 30), v_lanzar);

  if v_lanzar then
    perform net.http_post(url := 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/icnea-sync',
      headers := jsonb_build_object('content-type', 'application/json',
        'x-reloj-clave', (select decrypted_secret from vault.decrypted_secrets where name = 'reloj_clave')),
      body := '{}'::jsonb, timeout_milliseconds := 140000);
  end if;
  return jsonb_build_object('ok', true, 'guardado', true, 'lanzado', v_lanzar);
end $$;
revoke all on function public.icnea_aviso_recibido(jsonb) from public, anon, authenticated;
grant execute on function public.icnea_aviso_recibido(jsonb) to service_role;

-- Paso a limpieza tras un timbre: cada minuto mira si hubo un timbre que lanzó la sincronización hace 1-3 min
-- y no se ha hecho aún el paso a limpieza desde entonces (el reloj normal de cada 5 min sigue igual).
create table if not exists privado.icnea_avisos_paso (id int primary key default 1, ultimo timestamptz);
insert into privado.icnea_avisos_paso(id, ultimo) values (1, now()) on conflict (id) do nothing;
alter table privado.icnea_avisos_paso enable row level security;

create or replace function privado.icnea_aviso_a_limpieza()
returns void language plpgsql security definer set search_path = public, privado as $$
declare v_t timestamptz;
begin
  select max(ts) into v_t from privado.icnea_avisos where lanzado and ts between now() - interval '5 minutes' and now() - interval '90 seconds';
  if v_t is null then return; end if;
  -- en los minutos múltiplos de 5 ya corre el reloj normal: no se pisan
  if extract(minute from now())::int % 5 = 0 then return; end if;
  if exists (select 1 from privado.icnea_avisos_paso where ultimo >= v_t) then return; end if;
  update privado.icnea_avisos_paso set ultimo = now() where id = 1;
  perform privado.icnea_a_limpieza(true);
end $$;

select cron.schedule('icnea-aviso-a-limpieza', '* * * * *', $c$ select privado.icnea_aviso_a_limpieza(); $c$);
