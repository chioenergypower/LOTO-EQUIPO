-- 216 · «Mi práctica»: pedido 6 de Alejandro (26/12): ejercicios contados en SETS × repeticiones por set.
-- pra_ejercicios.sets_obj / reps_set_obj = objetivo; pra_registro.sets / reps_set = lo hecho ese día.
-- La cantidad del día (cantidad) y el objetivo (objetivo) se calculan = sets × reps, así energía, historial, mes y año ya funcionan.
-- Solo AÑADE columnas y funciones. pra_anota pasa a 9 parámetros. Deshacer: volver a pra_anota de sql/207 y soltar pra_sets_objetivo.
alter table privado.pra_ejercicios add column if not exists sets_obj numeric;
alter table privado.pra_ejercicios add column if not exists reps_set_obj numeric;
alter table privado.pra_registro add column if not exists sets numeric;
alter table privado.pra_registro add column if not exists reps_set numeric;

create or replace function public.pra_sets_objetivo(p_k text, p_id bigint, p_sets numeric, p_reps numeric)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare v_p text := _pra(p_k);
begin
  if not exists (select 1 from privado.pra_ejercicios where id = p_id and persona = v_p) then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  if coalesce(p_sets, 0) < 0 or coalesce(p_sets, 0) > 1000 or coalesce(p_reps, 0) < 0 or coalesce(p_reps, 0) > 100000 then return jsonb_build_object('ok', false, 'motivo', 'cantidad'); end if;
  update privado.pra_ejercicios set
    sets_obj = case when p_sets > 0 then p_sets end,
    reps_set_obj = case when p_sets > 0 and p_reps > 0 then p_reps end,
    objetivo = case when p_sets > 0 then p_sets * coalesce(nullif(p_reps, 0), 1) else objetivo end
   where id = p_id;
  return jsonb_build_object('ok', true, 'id', p_id);
end $function$;
revoke all on function public.pra_sets_objetivo(text, bigint, numeric, numeric) from public;
grant execute on function public.pra_sets_objetivo(text, bigint, numeric, numeric) to anon, authenticated, service_role;

drop function if exists public.pra_anota(text, date, bigint, numeric, boolean, text, numeric);
create function public.pra_anota(p_k text, p_dia date, p_ejercicio bigint, p_cantidad numeric default null, p_hecho boolean default null,
                                 p_nota text default null, p_segundos numeric default null, p_sets numeric default null, p_reps_set numeric default null)
 returns jsonb language plpgsql security definer set search_path to 'public', 'privado'
as $function$
declare v_p text := _pra(p_k); h date := _hoy(); v_c numeric; v_h boolean; v_s numeric; v_st numeric; v_rs numeric; g0 privado.pra_registro; eo privado.pra_ejercicios;
begin
  if p_dia is null or p_dia > h then return jsonb_build_object('ok', false, 'motivo', 'futuro'); end if;
  select * into eo from privado.pra_ejercicios where id = p_ejercicio and persona = v_p;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'no_existe'); end if;
  if p_cantidad is not null and (p_cantidad < 0 or p_cantidad > 100000) then return jsonb_build_object('ok', false, 'motivo', 'cantidad'); end if;
  if p_segundos is not null and (p_segundos < 0 or p_segundos > 86400) then return jsonb_build_object('ok', false, 'motivo', 'cantidad'); end if;
  if (p_sets is not null and (p_sets < 0 or p_sets > 1000)) or (p_reps_set is not null and (p_reps_set < 0 or p_reps_set > 100000)) then
    return jsonb_build_object('ok', false, 'motivo', 'cantidad'); end if;
  if p_sets is not null or p_reps_set is not null then
    select * into g0 from privado.pra_registro where persona = v_p and dia = p_dia and ejercicio = p_ejercicio;
    v_st := coalesce(p_sets, g0.sets, 0);
    v_rs := coalesce(p_reps_set, g0.reps_set, eo.reps_set_obj);
    p_cantidad := v_st * coalesce(nullif(v_rs, 0), 1);
    if v_st = 0 then p_cantidad := 0; end if;
  end if;
  insert into privado.pra_registro as g (persona, dia, ejercicio, cantidad, hecho, nota, segundos, sets, reps_set)
  values (v_p, p_dia, p_ejercicio, coalesce(p_cantidad, 0),
          coalesce(p_hecho, coalesce(p_cantidad, 0) > 0 or coalesce(p_segundos, 0) > 0), privado.pra_txt(p_nota, 1000), p_segundos, p_sets, v_rs)
  on conflict (persona, dia, ejercicio) do update set
    cantidad = coalesce(p_cantidad, g.cantidad),
    segundos = coalesce(p_segundos, g.segundos),
    sets = coalesce(p_sets, g.sets),
    reps_set = coalesce(v_rs, g.reps_set),
    hecho = coalesce(p_hecho,
                     case when p_cantidad is not null then p_cantidad > 0 or coalesce(coalesce(p_segundos, g.segundos), 0) > 0
                          when coalesce(p_segundos, 0) > 0 then true
                          else g.hecho end),
    nota = case when p_nota is null then g.nota else privado.pra_txt(p_nota, 1000) end, ts = now()
  returning g.cantidad, g.hecho, g.segundos, g.sets, g.reps_set into v_c, v_h, v_s, v_st, v_rs;
  return jsonb_build_object('ok', true, 'cantidad', v_c, 'hecho', v_h, 'segundos', v_s, 'sets', v_st, 'reps_set', v_rs);
end $function$;
revoke all on function public.pra_anota(text, date, bigint, numeric, boolean, text, numeric, numeric, numeric) from public;
grant execute on function public.pra_anota(text, date, bigint, numeric, boolean, text, numeric, numeric, numeric) to anon, authenticated, service_role;

do $$
declare d text; n text;
begin
  -- pra_hoy: el ejercicio trae su objetivo de sets/reps y lo apuntado ese día
  d := pg_get_functiondef('public.pra_hoy(text,date)'::regprocedure);
  if position($q$'mantener', e.mantener, 'elegido', e.elegido,$q$ in d) = 0 then raise exception 'pra_hoy marcador'; end if;
  d := replace(d, $q$'mantener', e.mantener, 'elegido', e.elegido,$q$, $q$'mantener', e.mantener, 'elegido', e.elegido, 'sets_obj', e.sets_obj, 'reps_obj', e.reps_set_obj, 'sets', r.sets, 'reps_set', r.reps_set,$q$);
  execute d;
  -- pra_mes: celdas con sets y reps; tabla con sets
  d := pg_get_functiondef('public.pra_mes(text,text)'::regprocedure);
  if position($q$jsonb_build_array(r.cantidad, r.hecho, r.segundos)$q$ in d) = 0 or position($q$select sum(r.cantidad) total, sum(r.segundos) seg,$q$ in d) = 0
     or position($q$'total', coalesce(t.total, 0), 'seg', t.seg,$q$ in d) = 0 then raise exception 'pra_mes marcador'; end if;
  d := replace(d, $q$jsonb_build_array(r.cantidad, r.hecho, r.segundos)$q$, $q$jsonb_build_array(r.cantidad, r.hecho, r.segundos, r.sets, r.reps_set)$q$);
  d := replace(d, $q$select sum(r.cantidad) total, sum(r.segundos) seg,$q$, $q$select sum(r.cantidad) total, sum(r.segundos) seg, sum(r.sets) sets,$q$);
  d := replace(d, $q$'total', coalesce(t.total, 0), 'seg', t.seg,$q$, $q$'total', coalesce(t.total, 0), 'seg', t.seg, 'sets_obj', e.sets_obj, 'reps_obj', e.reps_set_obj, 'sets', t.sets,$q$);
  execute d;
  -- pra_cuentas: total de sets del año y por mes
  d := pg_get_functiondef('public.pra_cuentas(text,integer)'::regprocedure);
  if position($q$select sum(s.c) total, sum(s.sg) seg,$q$ in d) = 0 or position($q$sum(r.cantidad) c, sum(r.segundos) sg,$q$ in d) = 0
     or position($q$'total', coalesce(t.total, 0), 'seg', t.seg,$q$ in d) = 0 then raise exception 'pra_cuentas marcador'; end if;
  d := replace(d, $q$select sum(s.c) total, sum(s.sg) seg,$q$, $q$select sum(s.c) total, sum(s.sg) seg, sum(s.st) sets,$q$);
  d := replace(d, $q$sum(r.cantidad) c, sum(r.segundos) sg,$q$, $q$sum(r.cantidad) c, sum(r.segundos) sg, sum(r.sets) st,$q$);
  d := replace(d, $q$'total', coalesce(t.total, 0), 'seg', t.seg,$q$, $q$'total', coalesce(t.total, 0), 'seg', t.seg, 'sets_obj', e.sets_obj, 'reps_obj', e.reps_set_obj, 'sets', t.sets,$q$);
  execute d;
end $$;
notify pgrst, 'reload schema';
