// rec-reserva-icnea · Crea en ICNEA las reservas que Recepción cierra en la app (privado.rec_reservas) y apunta su pago.
// v3 (06/12, tarde; SIN DESPLEGAR hasta el OK de Chio): envía el idioma del cliente (customer_language, ISO 639-1; por defecto «es»)
// para que ICNEA no le escriba en inglés. Necesita antes la migración sql/18.
// OK de Chio del 06/12/2026. Probado antes en el piso Loto. v2 (06/12, noche): todos los pisos y cancelación sola sin pago.
//
// Quién puede llamarla: solo la base, con la clave del reloj (cabecera x-reloj-clave), igual que icnea-sync.
// Secretos: ICNEA_USER, ICNEA_PASSWORD (los mismos de icnea-sync). Nada de datos del cliente en los registros ni en las respuestas.
// Acciones:
//   mirar  {id}  → enseña qué se enviaría a ICNEA (con los datos del cliente tapados). No escribe.
//   crear  {id}  → crea ESA reserva en ICNEA, la relee para comprobar y lo apunta. Solo en los pisos de PISOS_REALES.
//   anular {id}  → solo para reservas de PRUEBA (nombre que empieza por PRUEBA): la anula en ICNEA y lo comprueba.
//   reloj        → lo mismo que «crear» para las pendientes (máx. 2 por pasada), apunta los pagos avisados (máx. 2)
//                  y CANCELA las que la base ha puesto en «cancelar» (72 h + 8 h sin pago; máx. 2).
//
// 🔴 PISOS_REALES es la lista de pisos donde se escribe de verdad. null = TODOS los pisos.
//    OK de Chio del 06/12/2026 (noche): «prográmalo para que en todos los apartamentos el programa lo apunte» y
//    «quiero que se cancele sola la reserva, a las 8 horas sin pago».
const PISOS_REALES = null as string[] | null;
const esReal = (piso: string) => PISOS_REALES === null || PISOS_REALES.includes(piso);
const PREFIJO_ICNEA = "3105";   // lodging_id de ICNEA = 3105 + el número corto del piso (Loto 1018 → 31051018)
const ICNEA = { detalle: "https://ws.icnea.net/booking_request.aspx", disp: "https://ws.icnea.net/availability_request.aspx",
  aviso: "https://ws.icnea.net/booking_notification.aspx", pagos: "https://ws.icnea.net/booking_payments_change.aspx" };
const MAX_POR_PASADA = 2;

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "content-type": "application/json; charset=utf-8" } });

const URL_BASE = Deno.env.get("SUPABASE_URL") ?? "";
function claveServidor(): string {
  try {
    const d = JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS") ?? "{}");
    const v = Object.values(d)[0];
    if (typeof v === "string" && v) return v;
  } catch { /* sigue con la antigua */ }
  return Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
}
async function rpc<T>(nombre: string, args: unknown): Promise<T> {
  const k = claveServidor();
  const cab: Record<string, string> = { "content-type": "application/json", apikey: k };
  if (k.startsWith("eyJ")) cab.authorization = `Bearer ${k}`;
  const r = await fetch(`${URL_BASE}/rest/v1/rpc/${nombre}`, { method: "POST", headers: cab, body: JSON.stringify(args ?? {}) });
  const t = await r.text();
  if (!r.ok) throw new Error(`base ${nombre}: ${r.status}`);
  return (t ? JSON.parse(t) : null) as T;
}

const esc = (s: string) => s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&apos;" }[c]!));
const VALOR = `\\s*(?:<!\\[CDATA\\[([\\s\\S]*?)\\]\\]>|([^<]*?))\\s*`;
const tag = (x: string, t: string) => { const m = x.match(new RegExp(`<${t}>${VALOR}</${t}>`, "i")); return m ? (m[1] ?? m[2] ?? "").trim() : ""; };
const todos = (x: string, t: string) => [...x.matchAll(new RegExp(`<${t}>${VALOR}</${t}>`, "gi"))].map((m) => (m[1] ?? m[2] ?? "").trim());
const seccion = (x: string, t: string) => (x.match(new RegExp(`<${t}>([\\s\\S]*?)</${t}>`, "i")) ?? [])[1] ?? "";
const masDias = (f: string, n: number) => { const x = new Date(f + "T00:00:00Z"); x.setUTCDate(x.getUTCDate() + n); return x.toISOString().slice(0, 10); };
const xml = (t: string, v: string | number | null | undefined) => (v === null || v === undefined || v === "" ? "" : `<${t}>${esc(String(v))}</${t}>`);
const nochesEntre = (entrada: string, salida: string) => { const r: string[] = []; for (let d = entrada; d < salida && r.length < 90; d = masDias(d, 1)) r.push(d); return r; };
const ahora = () => new Date().toISOString().slice(0, 19);

async function icnea(url: string, body: string) {
  if (!Object.values(ICNEA).includes(url)) throw new Error("llamada a ICNEA no permitida");
  const corte = new AbortController();
  const reloj = setTimeout(() => corte.abort(), 25_000);
  try {
    const r = await fetch(url, { method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" }, body, signal: corte.signal });
    return await r.text();
  } finally { clearTimeout(reloj); }
}

type Noche = { day: string; price: string };
type Reserva = { id: number; estado: string; apartamento: string; icnea: number | null; llegada: string; salida: string; adultos: number; ninos: number; bebes: number;
  nombre: string; email: string; telefono: string; precio_total: number; notas: string | null; creado_por: string; icnea_id: string | null; idioma?: string | null; no?: string };

// El total acordado repartido entre las noches; el pico va a la última para que sume exacto.
const repartir = (noches: string[], centimos: number): Noche[] => { const n = noches.length, base = Math.floor(centimos / n);
  return noches.map((d, i) => ({ day: d, price: ((i === n - 1 ? centimos - base * (n - 1) : base) / 100).toFixed(2) })); };
function nochesDeFicha(x: string): Noche[] {
  const sec = seccion(x, "dates");
  let r = [...sec.matchAll(/<date>([\s\S]*?)<\/date>/gi)].map((m) => ({ day: tag(m[1], "day").slice(0, 10), price: tag(m[1], "price") }));
  if (!r.length) { const ps = todos(sec, "price"); r = todos(sec, "day").map((d, i) => ({ day: d.slice(0, 10), price: ps[i] ?? "" })); }
  return r.filter((d) => /^\d{4}-\d{2}-\d{2}$/.test(d.day)).map((d) => ({ day: d.day, price: (Number(d.price.replace(",", ".")) || 0).toFixed(2) }))
    .sort((a, b) => a.day.localeCompare(b.day));
}
function cuerpo(accion: "add" | "cancel", lodging: string, o: { ref: string; fecha: string; notas: string; nombre: string; telefono?: string; email?: string; idioma?: string;
  agencia: string; numero: string; tarifa: string; adultos: number; ninos: number; bebes: number; noches: Noche[] }): string {
  return `<lodgings><lodging><lodging_id>${lodging}</lodging_id><action>${accion}</action>` + xml("reservation", o.ref) + xml("reservation_date", o.fecha) +
    xml("reservation_remarks", o.notas) + xml("customer_email", o.email) + xml("customer_name", o.nombre) + xml("customer_telephone", o.telefono) + xml("customer_language", o.idioma) +
    `<currency>EUR</currency>` + xml("agency_name", o.agencia) + xml("agency_reservation", o.numero) +
    `<rooms><room><room_id>1</room_id>` + xml("rate_id", o.tarifa) + `<people>${o.adultos}</people><children>${o.ninos}</children><babies>${o.bebes}</babies>` +
    `<dates>${o.noches.map((d) => `<date><day>${d.day}</day><price>${d.price}</price></date>`).join("")}</dates></room></rooms></lodging></lodgings>`;
}
// Para enseñar el plan sin datos del cliente: letras → x, cifras → 9.
const tapar = (c: string) => c.replace(/<(customer_\w+|reservation_remarks)>([^<]*)<\//g,
  (_m, t: string, v: string) => `<${t}>${v.replace(/\p{L}/gu, "x").replace(/\d/g, "9")}</`);

async function disponible(link: string, lodging: string, entrada: string, salida: string): Promise<{ libre: boolean; tarifa: string; ko: string }> {
  const x = await icnea(ICNEA.disp, `<availability_request>${link}<lodging><lodging_id>${lodging}</lodging_id><date_from>${entrada}</date_from><date_to>${masDias(salida, -1)}</date_to></lodging></availability_request>`);
  const ko = tag(x, "ko");
  if (ko) return { libre: false, tarifa: "", ko };
  const dias = new Map<string, number>();
  let tarifa = "";
  for (const m of x.matchAll(/<date>([\s\S]*?)<\/date>/gi)) {
    const d = tag(m[1], "day").slice(0, 10);
    const a = m[1].match(/<availability>\s*(-?\d+)\s*<\/availability>/i);
    if (d) dias.set(d, a ? parseInt(a[1], 10) : 0);
    if (!tarifa) tarifa = tag(m[1], "rate_id");
  }
  const noches = nochesEntre(entrada, salida);
  return { libre: noches.length > 0 && noches.every((n) => (dias.get(n) ?? 0) >= 1), tarifa, ko: "" };
}
type Ficha = { x: string; entrada: string; salida: string; estado: string; activa: boolean; total: number; prepago: number };
async function ficha(link: string, id: string): Promise<Ficha | null> {
  const x = await icnea(ICNEA.detalle, `<booking_request>${link}<booking><booking_id>${id}</booking_id></booking></booking_request>`);
  const dias = todos(seccion(x, "dates"), "day").map((v) => v.slice(0, 10)).filter((v) => /^\d{4}-\d{2}-\d{2}$/.test(v)).sort();
  if (!dias.length) return null;
  const estado = (tag(x, "booking_status") || tag(x, "reservation_status") || "desconocido").slice(0, 30);
  return { x, entrada: dias[0], salida: masDias(dias[dias.length - 1], 1), estado, activa: !/cancel|anul/i.test(estado),
    total: Number(tag(x, "total_amount").replace(",", ".")) || 0, prepago: Number(tag(x, "prepayment").replace(",", ".")) || 0 };
}

// Lo que se enviaría para crear la reserva, o por qué no se puede.
async function plan(link: string, r: Reserva): Promise<{ cuerpo: string; lodging: string; centimos: number } | { no: string }> {
  if (!r.icnea) return { no: "el piso no tiene número de ICNEA" };
  const lodging = PREFIJO_ICNEA + String(r.icnea);
  const noches = nochesEntre(r.llegada, r.salida);
  if (noches.length < 1 || noches.length > 60) return { no: "fechas raras" };
  const centimos = Math.round(Number(r.precio_total) * 100);
  if (!(centimos > 0)) return { no: "sin precio total" };
  if (!/^\S+@\S+\.\S+$/.test(r.email ?? "")) return { no: "sin email" };
  const d = await disponible(link, lodging, r.llegada, r.salida);
  if (d.ko) return { no: "ICNEA no responde bien a la disponibilidad" };
  if (!d.libre) return { no: "ICNEA no da libres todas las noches" };
  if (!/^[\w-]{1,10}$/.test(d.tarifa)) return { no: "ICNEA no da tarifa para esas noches" };
  const notas = [r.notas?.trim(), `Reserva directa · recepción #${r.id} (${r.creado_por})`].filter(Boolean).join(" · ");
  return { lodging, centimos, cuerpo: cuerpo("add", lodging, { ref: "RC" + String(r.id).padStart(8, "0"), fecha: ahora(), notas,
    nombre: r.nombre, telefono: r.telefono, email: r.email, idioma: /^[a-z]{2}$/.test(r.idioma ?? "") ? r.idioma! : "es", agencia: "Página web", numero: "Claudia", tarifa: d.tarifa,
    adultos: Math.max(1, r.adultos ?? 1), ninos: r.ninos ?? 0, bebes: r.bebes ?? 0, noches: repartir(noches, centimos) }) };
}

async function crear(link: string, r: Reserva, limpiar: (t: string) => string): Promise<{ ok: boolean; icnea: string | null; nota: string }> {
  const pl = await plan(link, r);
  if ("no" in pl) return { ok: false, icnea: null, nota: pl.no };
  const resp = await icnea(ICNEA.aviso, `<booking_notification>${link}${pl.cuerpo}</booking_notification>`);
  const num = tag(resp, "ok");
  if (!/^\d+$/.test(num)) return { ok: false, icnea: null, nota: "ICNEA no devolvió el número de la reserva: " + limpiar(tag(resp, "ko")).slice(0, 80) };
  const g = await ficha(link, num);   // la respuesta de ICNEA no es de fiar: siempre se relee
  const bien = !!g && g.activa && g.entrada === r.llegada && g.salida === r.salida && Math.abs(Math.round(g.total * 100) - pl.centimos) < 1;
  return { ok: bien, icnea: num, nota: bien ? `creada y comprobada (estado en ICNEA: ${g!.estado})`
    : `ICNEA la creó con el nº ${num}, pero al releerla no cuadra: ` + (g ? `${g.entrada} → ${g.salida}, ${g.total} €, ${g.estado}` : "no la encuentro") };
}

// Cancela en ICNEA una reserva creada desde recepción y lo comprueba releyendo. Nunca cancela si las fechas no
// coinciden con las de la app ni (con mirarPago) si en ICNEA figura algún pago.
async function cancelar(link: string, r: Reserva, mirarPago: boolean): Promise<{ ok: boolean; nota: string }> {
  if (!r.icnea || !/^\d+$/.test(r.icnea_id ?? "")) return { ok: false, nota: "la reserva no tiene número de ICNEA" };
  const f = await ficha(link, r.icnea_id!);
  if (!f) return { ok: false, nota: "no la encuentro en ICNEA" };
  if (!f.activa) return { ok: true, nota: "ya estaba anulada en ICNEA" };
  if (f.entrada !== r.llegada || f.salida !== r.salida) return { ok: false, nota: `las fechas de ICNEA (${f.entrada} → ${f.salida}) no coinciden con las de la app` };
  if (mirarPago && (f.prepago > 0 || /paid/i.test(f.estado))) return { ok: false, nota: `en ICNEA figura un pago (${f.prepago} €, estado ${f.estado})` };
  const lodging = PREFIJO_ICNEA + String(r.icnea);
  const c = cuerpo("cancel", lodging, { ref: r.icnea_id!, fecha: tag(f.x, "reservation_date").slice(0, 19) || ahora(), notas: tag(f.x, "reservation_remarks"),
    nombre: tag(f.x, "customer_name") || r.nombre, agencia: tag(f.x, "agency_name") || "Página web", numero: "", tarifa: tag(f.x, "rate_id") || "1",
    adultos: Math.max(1, parseInt(tag(f.x, "people"), 10) || 1), ninos: parseInt(tag(f.x, "children"), 10) || 0, bebes: parseInt(tag(f.x, "babies"), 10) || 0,
    noches: nochesDeFicha(f.x) });
  await icnea(ICNEA.aviso, `<booking_notification>${link}${c}</booking_notification>`);
  const g = await ficha(link, r.icnea_id!);
  return !!g && !g.activa ? { ok: true, nota: "cancelada en ICNEA y comprobada" } : { ok: false, nota: "ICNEA no la ha cancelado" };
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "método no permitido" }, 405);
  const relojClave = req.headers.get("x-reloj-clave") ?? "";
  let permitido = false;
  try { permitido = relojClave.length >= 20 && (await rpc<boolean>("reloj_ok", { p_clave: relojClave })) === true; } catch { permitido = false; }
  if (!permitido) return json({ error: "sin permiso" }, 403);

  let pide: { accion?: string; id?: number } = {};
  try { pide = await req.json(); } catch { /* sin cuerpo */ }
  const accion = pide.accion ?? "reloj";
  if (!["mirar", "crear", "anular", "reloj"].includes(accion)) return json({ error: "acción desconocida" }, 400);
  const u = (Deno.env.get("ICNEA_USER") ?? "").trim(), p = (Deno.env.get("ICNEA_PASSWORD") ?? "").trim();
  if (!u || !p) return json({ error: "faltan las credenciales de ICNEA" }, 500);
  const limpiar = (t: string) => t.split(u).join("***").split(p).join("***");
  const link = `<link><user>${esc(u)}</user><password>${esc(p)}</password></link>`;

  try {
    if (accion === "mirar") {
      const r = await rpc<Reserva | null>("rec_reserva_icnea_tomar", { p_id: pide.id ?? null, p_pisos: null, p_marcar: false });
      if (!r) return json({ ok: true, nada: "no hay ninguna reserva así" });
      if (/^\d+$/.test(r.icnea_id ?? "")) {   // ya creada: enseña cómo está en ICNEA (solo estado y cifras)
        const f = await ficha(link, r.icnea_id!);
        return json({ ok: true, id: r.id, estado: r.estado, apartamento: r.apartamento, llegada: r.llegada, salida: r.salida, total: r.precio_total, icnea: r.icnea_id,
          en_icnea: f ? { estado: f.estado, activa: f.activa, entrada: f.entrada, salida: f.salida, total: f.total, prepago: f.prepago } : "no la encuentro" });
      }
      const pl = await plan(link, r);
      return json({ ok: true, id: r.id, estado: r.estado, apartamento: r.apartamento, llegada: r.llegada, salida: r.salida, total: r.precio_total,
        se_escribiria_de_verdad: esReal(r.apartamento), ...("no" in pl ? { no_se_puede: pl.no } : { lodging: pl.lodging, enviaria: tapar(pl.cuerpo) }) });
    }

    if (accion === "crear") {
      if (!pide.id) return json({ error: "falta el id" }, 400);
      const antes = await rpc<Reserva | null>("rec_reserva_icnea_tomar", { p_id: pide.id, p_pisos: null, p_marcar: false });
      if (!antes) return json({ ok: false, nota: "no existe" });
      if (!esReal(antes.apartamento)) return json({ ok: false, ensayo: true, nota: "ese piso todavía no está abierto para escribir de verdad" });
      const r = await rpc<Reserva | null>("rec_reserva_icnea_tomar", { p_id: pide.id, p_pisos: null, p_marcar: true });
      if (!r || r.no) return json({ ok: false, nota: r?.no ?? "no existe" });
      let res: { ok: boolean; icnea: string | null; nota: string };
      try { res = await crear(link, r, limpiar); } catch (e) { res = { ok: false, icnea: null, nota: "error: " + limpiar(e instanceof Error ? e.message : "desconocido").slice(0, 80) }; }
      await rpc("rec_reserva_icnea_fin", { p_id: r.id, p_ok: res.ok, p_icnea: res.icnea, p_nota: res.nota });
      return json({ ok: res.ok, id: r.id, icnea: res.icnea, nota: res.nota });
    }

    if (accion === "anular") {
      const r = await rpc<Reserva | null>("rec_reserva_icnea_tomar", { p_id: pide.id ?? null, p_pisos: null, p_marcar: false });
      if (!r || !pide.id) return json({ ok: false, nota: "no existe" });
      if (!/^PRUEBA/i.test(r.nombre) || !/^\d+$/.test(r.icnea_id ?? "")) return json({ ok: false, nota: "solo anulo a mano reservas de PRUEBA" });
      const res = await cancelar(link, r, false);
      return json({ ok: res.ok, icnea: r.icnea_id, nota: res.nota });
    }

    // reloj
    const hecho: Record<string, number> = {};
    const suma = (k: string) => { hecho[k] = (hecho[k] ?? 0) + 1; };
    hecho.bloqueos_quitados = (await rpc<number>("rec_reserva_icnea_limpiar", {})) ?? 0;
    for (let i = 0; i < MAX_POR_PASADA; i++) {
      const r = await rpc<Reserva | null>("rec_reserva_icnea_tomar", { p_id: null, p_pisos: PISOS_REALES, p_marcar: true });
      if (!r || r.no) break;
      let res: { ok: boolean; icnea: string | null; nota: string };
      try { res = await crear(link, r, limpiar); } catch (e) { res = { ok: false, icnea: null, nota: "error: " + limpiar(e instanceof Error ? e.message : "desconocido").slice(0, 80) }; }
      await rpc("rec_reserva_icnea_fin", { p_id: r.id, p_ok: res.ok, p_icnea: res.icnea, p_nota: res.nota });
      suma(res.ok ? "creadas" : "fallos_al_crear");
    }
    for (let i = 0; i < MAX_POR_PASADA; i++) {
      const g = await rpc<{ id: number; icnea_id: string; precio_total: number } | null>("rec_reserva_pago_tomar", { p_pisos: PISOS_REALES });
      if (!g) break;
      let ok = false, nota = "";
      try {
        const rp = await icnea(ICNEA.pagos, `<booking_payments_change>${link}<booking><booking_id>${g.icnea_id}</booking_id><reservation>${g.icnea_id}</reservation>` +
          `<payment_date>${ahora()}</payment_date><payment_import>${Number(g.precio_total).toFixed(2)}</payment_import><payment_type>wiretransfer</payment_type></booking></booking_payments_change>`);
        const ko = tag(rp, "ko");
        ok = !ko; nota = ko ? limpiar(ko).slice(0, 80) : "pago apuntado";
      } catch (e) { nota = "error: " + limpiar(e instanceof Error ? e.message : "desconocido").slice(0, 80); }
      await rpc("rec_reserva_pago_fin", { p_id: g.id, p_ok: ok, p_nota: nota });
      suma(ok ? "pagos_apuntados" : "fallos_de_pago");
    }
    // Cancelaciones por falta de pago: la base decide cuáles (72 h + 8 h desde el último aviso enviado); aquí solo se ejecutan.
    for (let i = 0; i < MAX_POR_PASADA; i++) {
      const r = await rpc<Reserva | null>("rec_reserva_cancelar_tomar", { p_id: null, p_marcar: true });
      if (!r || r.no) break;
      let res: { ok: boolean; nota: string };
      try { res = await cancelar(link, r, true); } catch (e) { res = { ok: false, nota: "error: " + limpiar(e instanceof Error ? e.message : "desconocido").slice(0, 80) }; }
      await rpc("rec_reserva_cancelar_fin", { p_id: r.id, p_ok: res.ok, p_nota: res.nota });
      suma(res.ok ? "canceladas_sin_pago" : "fallos_al_cancelar");
    }
    return json({ ok: true, pisos_reales: PISOS_REALES ?? "todos", ...hecho });
  } catch (e) {
    return json({ ok: false, error: limpiar(e instanceof Error ? e.message : "desconocido").slice(0, 120) }, 500);
  }
});
