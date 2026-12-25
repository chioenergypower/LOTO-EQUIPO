-- 210 · Precio de la hora de limpieza por persona y por fecha (25/12/2026). Quien no tenga precio propio cobra ajustes.tarifa_limpieza.
-- El mes se parte en cada cambio de precio.
-- Los precios de cada persona están en ajustes.tarifa_limpieza_persona = {"<id>": [{"desde": "AAAA-MM-DD", "precio": N}]}
-- (se ponen directamente en la base; aquí no van nombres ni importes).

create or replace function privado.tarifa_limpieza_de(p text, f date)
 returns numeric language sql stable security definer set search_path to 'public', 'privado'
as $function$
  select coalesce(
    (select (x->>'precio')::numeric from ajustes a, jsonb_array_elements(a.valor->p) x
      where a.clave = 'tarifa_limpieza_persona' and jsonb_typeof(a.valor->p) = 'array' and (x->>'desde')::date <= f
      order by (x->>'desde')::date desc limit 1),
    nullif(privado._aj('tarifa_limpieza', ''), '')::numeric, 9);
$function$;

-- Euros de limpieza de una persona entre d1 (incluido) y d2 (excluido), partiendo en cada cambio de precio.
create or replace function privado.euros_limpieza(p text, d1 date, d2 date)
 returns numeric language plpgsql stable security definer set search_path to 'public', 'privado'
as $function$
declare cortes date[]; i int; a date; b date; tot numeric := 0;
begin
  if d2 <= d1 then return 0; end if;
  select array_agg(distinct c order by c) into cortes from (
    select d1 c union select d2
    union select (x->>'desde')::date from ajustes s, jsonb_array_elements(s.valor->p) x
     where s.clave = 'tarifa_limpieza_persona' and jsonb_typeof(s.valor->p) = 'array' and (x->>'desde')::date > d1 and (x->>'desde')::date < d2) q;
  for i in 1 .. array_length(cortes, 1) - 1 loop
    a := cortes[i]; b := cortes[i + 1];
    tot := tot + privado._minutos_hechos(p, a, b) / 60.0 * privado.tarifa_limpieza_de(p, a);
  end loop;
  return round(tot, 2);
end $function$;
revoke all on function privado.tarifa_limpieza_de(text, date) from public, anon, authenticated;
revoke all on function privado.euros_limpieza(text, date, date) from public, anon, authenticated;

do $$
declare d text; f text;
begin
  -- resumen del mes (Recepción › Control y panel de Chio)
  d := pg_get_functiondef('privado.resumen_mes(date)'::regprocedure);
  if position('euros_limpieza' in d) = 0 then
    f := '''euros'', round(mh.m / 60.0 * tar, 2) + mv.euros,';
    if position(f in d) = 0 then raise exception 'resumen_mes cambió'; end if;
    d := replace(d, f, '''euros'', privado.euros_limpieza(e.id, d1, tope) + mv.euros, ''precio'', privado.tarifa_limpieza_de(e.id, least(tope - 1, h)),');
    execute d;
  end if;
  -- panel de Chio: precio de cada persona
  d := pg_get_functiondef('privado.chio_equipo_mes(date)'::regprocedure);
  f := '''precio'', (r->>''tarifa_limpieza'')::numeric, ''movil''';
  if position(f in d) > 0 then
    d := replace(d, f, '''precio'', coalesce((l->>''precio'')::numeric, (r->>''tarifa_limpieza'')::numeric), ''movil''');
    execute d;
  end if;
  -- app de Limpieza: su precio y sus cambios
  d := pg_get_functiondef('public.mi_dia(text)'::regprocedure);
  f := '''tarifa'', (select valor from ajustes where clave = ''tarifa_limpieza''),';
  if position(f in d) > 0 then
    d := replace(d, f, '''tarifa'', to_jsonb(privado.tarifa_limpieza_de(yo.id, h)), ''tarifa_base'', (select valor from ajustes where clave = ''tarifa_limpieza''), ''tarifas'', coalesce((select valor->yo.id from ajustes where clave = ''tarifa_limpieza_persona''), ''[]''::jsonb),');
    execute d;
  end if;
  -- partes que hace José Luis
  d := pg_get_functiondef('public._tarifa_parte(text)'::regprocedure);
  f := 'then coalesce((select (valor#>>''{}'')::numeric from ajustes where clave = ''tarifa_limpieza''), 9)';
  if position(f in d) > 0 then
    d := replace(d, f, 'then privado.tarifa_limpieza_de(p_persona, public._hoy())');
    execute d;
  end if;
  -- partes urgentes que hace alguien de limpieza
  d := pg_get_functiondef('public.mant_responder(text, bigint, text, text)'::regprocedure);
  f := '(select (valor #>> ''{}'')::numeric from ajustes where clave = ''tarifa_limpieza''), 9);';
  if position(f in d) > 0 then
    d := replace(d, f, 'privado.tarifa_limpieza_de(yo.id, public._hoy()));');
    execute d;
  end if;
end $$;
