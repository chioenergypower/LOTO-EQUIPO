-- sql/132 · Datos del huésped desde la guest app de ICNEA: aprovechar más registros (Chio 11/12/2026:
-- «en la guest app tienes los datos completos del cliente… que siempre se verifique por ahí antes de pedir nada»).
-- Cambia solo privado.fac_registro_icnea (lee los datos del registro de la guest app, sql/107):
--   1) DNI español escrito SIN la letra (8 cifras) o NIE sin la letra (X/Y/Z + 7 cifras): se le añade la letra, que se
--      calcula del número (es su dígito de control; no se inventa nada).
--   2) Se mira el país DEL DOCUMENTO (customer_tax_country) y no el de la dirección: quien vive en España con un
--      pasaporte o documento extranjero ya vale (antes se descartaba por no tener DNI español).
--   3) Sigue sin valer: DNI/NIE español con la letra que no cuadra (error al escribirlo) → hay que pedirlo.
-- Cómo deshacer: volver a aplicar la función de sql/107 (o la copia de 'ajustes' no hace falta: es solo la función).

create or replace function privado.fac_registro_icnea()
returns jsonb language plpgsql security definer set search_path to 'public', 'privado', 'extensions' as $function$
declare pares jsonb; r record; j jsonb; f jsonb; e privado.fac_estancias; p jsonb; x jsonb;
        v_nif text; v_pais text; v_pdoc text; v_tipo text; nl int := 0; np int := 0; nm int := 0; ne int := 0; hoy date := (now() at time zone 'Europe/Madrid')::date;
begin
  select jsonb_agg(distinct jsonb_build_object('l', s.icnea_alojamiento::text, 'e', e2.entrada)) into pares
    from privado.fac_estancias e2 join privado.icnea_reservas s on s.clave = e2.reserva
   where e2.estado = 'abierta' and e2.huesped is null and e2.entrada <= hoy + 3 and s.icnea_alojamiento is not null;
  if pares is null then return jsonb_build_object('ok', true, 'leidas', 0, 'puestas', 0); end if;
  perform http_set_curlopt('CURLOPT_TIMEOUT_MS', '120000');
  select * into r from http(('POST', 'https://dotjulmjnnrcijmiauis.supabase.co/functions/v1/icnea-factura',
      array[http_header('x-reloj-clave', (select decrypted_secret from vault.decrypted_secrets where name = 'reloj_clave'))],
      'application/json', jsonb_build_object('pares', pares)::text)::http_request);
  j := r.content::jsonb;
  if not coalesce((j->>'ok')::boolean, false) then return jsonb_build_object('ok', false, 'estado', r.status); end if;
  for f in select * from jsonb_array_elements(coalesce(j->'filas', '[]'::jsonb)) loop
    select * into e from privado.fac_estancias where reserva = f->>'huella' and estado = 'abierta' and huesped is null;
    if not found then continue; end if;
    nl := nl + 1;
    v_nif := upper(regexp_replace(coalesce(f->>'nif', ''), '[^A-Za-z0-9]', '', 'g'));
    v_pais := upper(coalesce(nullif(trim(f->>'pais'), ''), nullif(trim(f->>'pais_nif'), ''), ''));
    v_pdoc := upper(coalesce(nullif(trim(f->>'pais_nif'), ''), v_pais));          -- sql/132: país del documento
    if v_pais !~ '^[A-Z]{2}$' then nm := nm + 1; continue; end if;
    if v_pdoc = 'ES' and v_nif ~ '^[0-9]{8}$' then                                -- sql/132: DNI sin letra
      v_nif := v_nif || substr('TRWAGMYFPDXBNJZSQVHLCKE', (v_nif::bigint % 23)::int + 1, 1);
    elsif v_pdoc = 'ES' and v_nif ~ '^[XYZ][0-9]{7}$' then                        -- sql/132: NIE sin letra
      v_nif := v_nif || substr('TRWAGMYFPDXBNJZSQVHLCKE',
                 ((translate(left(v_nif, 1), 'XYZ', '012') || substr(v_nif, 2, 7))::bigint % 23)::int + 1, 1);
    end if;
    v_tipo := case when privado.fac_nif_ok(v_nif) then 'nif' else 'id' end;
    if v_pdoc = 'ES' and v_tipo <> 'nif' then nm := nm + 1; continue; end if;      -- DNI/NIE español mal escrito: se pide
    p := jsonb_build_object('nombre', f->>'nombre', 'doc_tipo', v_tipo, 'nif', v_nif, 'pais', v_pais,
                            'direccion', f->>'direccion', 'cp', f->>'cp', 'municipio', f->>'municipio');
    x := privado.fac_datos_huesped(e.reserva, p, 'registro');
    if coalesce((x->>'ok')::boolean, false) then np := np + 1; ne := ne + coalesce((x->>'emitidas')::int, 0); else nm := nm + 1; end if;
  end loop;
  return jsonb_build_object('ok', true, 'leidas', nl, 'puestas', np, 'incompletas', nm, 'emitidas', ne);
exception when others then
  return jsonb_build_object('ok', false, 'motivo', 'icnea-factura no contesta');
end $function$;
