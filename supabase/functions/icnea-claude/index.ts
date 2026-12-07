// icnea-claude · Puerta de ICNEA para Claude recepción. Hecha el 06/12/2026 con el OK de Chio («1. Sí», «2. Sí»).
//
// Para qué: que Claude recepción pueda consultar ICNEA aunque el navegador o el ordenador estén apagados.
// Cómo se usa: SIEMPRE a través de la base → select privado.icnea_claude('accion', '{…}'::jsonb).
//              La base decide los pisos (nunca vienen de fuera), apunta el registro y limita las llamadas.
//
// LISTA CERRADA de acciones. Todo lo que no esté aquí se rechaza.
//   Leer:     reserva · ultimas_reservas · disponibilidad · calendario · buscar
//   Escribir: obs_reserva · hora_llegada · hora_salida (booking_header_change; solo esos campos).
//             Cada escritura relee la ficha y comprueba que quedó guardada y que no cambió nada más.
//             Probado el 06/12/2026 en el piso Loto: la observación de LIMPIEZA no se puede escribir por la API
//             (ICNEA contesta bien y no la guarda), y si no se reenvía el idioma del cliente, ICNEA lo pone en inglés.
//             Mientras la base diga «prueba», solo deja escribir en la reserva de prueba del piso Loto.
//   Escribir (SQL 53, Chio 07/12): noche_extra (booking_dates_change «update»: solo AÑADE noches al final).
//   NUNCA:    cancelar, pagos, precios, crear reservas, cambiar de piso, desbloquear, no-show. No están programadas.
//
// Seguridad: la clave de ICNEA solo vive en los secretos (ICNEA_USER, ICNEA_PASSWORD) y se borra de cualquier
//            respuesta; no se devuelven llaves de cerradura, códigos ni wifi; no guarda nada en la base.
// Quién puede llamarla: solo quien tenga la clave del reloj (Vault «reloj_clave»), es decir, la propia base.

const ICNEA = {
  indice: "https://ws.icnea.net/booking_request_index.aspx",
  detalle: "https://ws.icnea.net/booking_request.aspx",
  disp: "https://ws.icnea.net/availability_request.aspx",
  cabecera: "https://ws.icnea.net/booking_header_change.aspx",
  fechas: "https://ws.icnea.net/booking_dates_change.aspx",   // SQL 53 (Chio 07/12): solo para AÑADIR noches (noche_extra)
};
// Qué etiqueta escribe cada acción
const CAMPO: Record<string, string> = {
  obs_reserva: "reservation_remarks", hora_llegada: "arrival_time", hora_salida: "departure_time",
};
// Lo que se vigila que NO cambie al escribir otra cosa
const VIGILADAS = ["customer_name", "customer_email", "customer_telephone", "customer_language", "customer_country", "reservation_remarks",
  "reservation_remarks_cleaning", "reservation_remarks_arrival", "reservation_remarks_departure", "arrival_time", "departure_time",
  "total_amount", "prepayment", "booking_status", "reservation_status", "people", "children", "agency_name", "agency_reservation", "lodging_id",
  "customer_first_name", "customer_last_name", "customer_address", "customer_city", "customer_zip", "customer_tax_code", "flight_number"];
// Datos de la cabecera que se pueden reenviar tal cual están para que ICNEA no los cambie (la base dice cuáles)
const REENVIABLES = ["customer_language", "customer_email", "customer_telephone", "customer_address", "customer_city", "customer_zip", "customer_country", "flight_number"];
const PERMITIDAS = new Set<string>(Object.values(ICNEA));
const LOTE = 6;               // peticiones a ICNEA a la vez
const MAX_FICHAS = 150;       // fichas que se leen como mucho en una llamada

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "content-type": "application/json; charset=utf-8" } });
const esc = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&apos;" }[c]!));
const VALOR = `\\s*(?:<!\\[CDATA\\[([\\s\\S]*?)\\]\\]>|([^<]*?))\\s*`;
const tag = (x: string, t: string) => { const m = x.match(new RegExp(`<${t}>${VALOR}</${t}>`, "i")); return m ? (m[1] ?? m[2] ?? "").trim() : ""; };
const todos = (x: string, t: string) => [...x.matchAll(new RegExp(`<${t}>${VALOR}</${t}>`, "gi"))].map((m) => (m[1] ?? m[2] ?? "").trim());
const seccion = (x: string, t: string) => (x.match(new RegExp(`<${t}>([\\s\\S]*?)</${t}>`, "i")) ?? [])[1] ?? "";
const bloques = (x: string, t: string) => [...x.matchAll(new RegExp(`<${t}>([\\s\\S]*?)</${t}>`, "gi"))].map((m) => m[1]);
const esFecha = (v: unknown): v is string => typeof v === "string" && /^\d{4}-\d{2}-\d{2}$/.test(v);
const dia = (f: string, n: number) => { const x = new Date(f + "T00:00:00Z"); x.setUTCDate(x.getUTCDate() + n); return x.toISOString().slice(0, 10); };
const num = (v: string) => { const n = Number(String(v).replace(",", ".")); return Number.isFinite(n) && v !== "" ? Math.round(n * 100) / 100 : null; };
const plano = (s: string) => s.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();

// Precio de la NOCHE EXTRA según la regla de Chio (R-06.12-NOCHE-EXTRA-PRECIO, confirmada el 07/12):
// lo que ha pagado el cliente por noche en su reserva de ICNEA − 20 €. Si el TOTAL lleva los 45 € de limpieza
// (Total − Suma de noches = 45 €), se restan antes de dividir.
// Ejemplo de Chio: MULHACÉN total 393,39 = 348,39 noches + 45 limpieza → 174,20 €/noche → noche extra 154 €.
export function precioReglaChio(total: number | null, precios: number[]): { precio: number; calculo: string; revisar: string | null } {
  const r2 = (v: number) => Math.round(v * 100) / 100;
  const n = Math.max(1, precios.length);
  const suma = r2(precios.reduce((s, p) => s + p, 0));
  const resto = total !== null ? r2(total - suma) : null;
  let base: number, como: string, revisar: string | null = null;
  if (total === null || resto === null) { base = suma; como = `suma de las noches ${suma}`; revisar = "ICNEA no da el total de la reserva: compruébalo"; }
  else if (Math.abs(resto - 45) <= 0.5) { base = r2(total - 45); como = `total ${total} − 45 € de limpieza`; }
  else if (Math.abs(resto) <= 0.5) { base = total; como = `total ${total} (no lleva limpieza)`; }
  else { base = suma; como = `suma de las noches ${suma}`; revisar = `el total (${total}) lleva ${resto} € que no son noches ni los 45 € de limpieza: compruébalo en ICNEA › Transacciones antes de ofrecerlo`; }
  const media = r2(base / n);
  const precio = Math.max(1, Math.round(media - 20));
  return { precio, calculo: `${como} = ${base} ÷ ${n} noches = ${media} €/noche − 20 € = ${precio} €`, revisar };
}

// Textos libres: fuera códigos y contraseñas que alguien haya podido escribir en una observación.
const sinSecretos = (t: string) => t
  .replace(/((?:cajet[ií]n|candado|c[oó]digo|pin|caja)\D{0,25})\d{3,8}/gi, "$1[oculto]")
  .replace(/((?:wifi|wi-fi|contrase[ñn]a|password|clave)\s*(?:es|:|=)?\s*)\S{4,}/gi, "$1[oculto]");
// Etiquetas que nunca se devuelven (llaves de cerradura, códigos, tarjetas…)
const VETADA = /^(link|user|password)$|lock|door|key|pin|wifi|card|cvv|iban|passw|token|secret/i;

async function icnea(url: string, body: string): Promise<string> {
  if (!PERMITIDAS.has(url)) throw new Error("llamada a ICNEA no permitida");
  for (let intento = 1; ; intento++) {
    const corte = new AbortController();
    const reloj = setTimeout(() => corte.abort(), 20_000);
    try {
      const r = await fetch(url, { method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" }, body, signal: corte.signal });
      const t = await r.text();
      if (r.status >= 500 && intento < 2) continue;      // un reintento si ICNEA falla
      return t;
    } catch (e) {
      if (intento >= 2) throw e;
      await new Promise((ok) => setTimeout(ok, 700));
    } finally { clearTimeout(reloj); }
  }
}
async function porLotes<T>(xs: T[], n: number, f: (x: T) => Promise<void>) {
  for (let i = 0; i < xs.length; i += n) await Promise.all(xs.slice(i, i + n).map(f));
}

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
async function hmac(sal: string, texto: string) {
  const k = await crypto.subtle.importKey("raw", new TextEncoder().encode(sal), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const f = new Uint8Array(await crypto.subtle.sign("HMAC", k, new TextEncoder().encode(texto)));
  return Array.from(f, (b) => b.toString(16).padStart(2, "0")).join("");
}

type Pisos = Record<string, string>;   // lodging_id → nombre del piso (lo manda la base)

// Ficha completa de una reserva, ordenada para leerla de un vistazo
// deno-lint-ignore no-explicit-any
function ficha(x: string, id: string, pisos: Pisos): any {
  const ko = tag(x, "ko");
  const ds = todos(seccion(x, "dates"), "day").map((v) => v.slice(0, 10)).filter(esFecha).sort();
  if (ko || !ds.length) return { numero: id, encontrada: false, motivo: ko ? ko.slice(0, 120) : "ICNEA no devuelve esa reserva" };
  const lodging = tag(x, "lodging_id");
  const total = num(tag(x, "total_amount")), prepago = num(tag(x, "prepayment"));
  return {
    numero: id,
    encontrada: true,
    apartamento: pisos[lodging] ?? null,
    estado: tag(x, "booking_status") || tag(x, "reservation_status") || "desconocido",
    entrada: ds[0],
    salida: dia(ds[ds.length - 1], 1),
    noches: ds.length,
    hora_llegada: tag(x, "arrival_time") || null,
    hora_salida: tag(x, "departure_time") || null,
    personas: { adultos: num(tag(x, "people")), ninos: num(tag(x, "children")), bebes: num(tag(x, "babies")) },
    canal: tag(x, "agency_name") || "directa/web",
    referencia_canal: tag(x, "agency_reservation") || null,
    fecha_reserva: tag(x, "booking_date") || tag(x, "reservation_date") || null,
    cliente: {
      nombre: (tag(x, "customer_name") || `${tag(x, "customer_first_name")} ${tag(x, "customer_last_name")}`).trim() || null,
      email: tag(x, "customer_email") || null,
      telefono: tag(x, "customer_telephone") || null,
      idioma: tag(x, "customer_language") || null,
      pais: tag(x, "customer_country") || null,
    },
    dinero: {
      moneda: tag(x, "currency") || null,
      total, pagado: prepago, pendiente: total !== null && prepago !== null ? Math.round((total - prepago) * 100) / 100 : null,
      nota: "«pagado» es el campo prepayment de ICNEA. La API no da la lista de pagos uno a uno.",
      comision: num(tag(x, "commission_amount")), gestor: num(tag(x, "manager_amount")), fianza: num(tag(x, "security_deposit")), descuento: num(tag(x, "reservation_reduction")),
      noches: [...seccion(x, "dates").matchAll(/<date>([\s\S]*?)<\/date>/gi)].map((m) => ({ dia: tag(m[1], "day").slice(0, 10), precio: num(tag(m[1], "price")) })).slice(0, 60),
      extras: bloques(seccion(x, "adds_on_stay"), "add_on_stay").map((b) => ({ id: tag(b, "add_on_stay_id"), texto: tag(b, "text"), importe: num(tag(b, "price")) })),
    },
    observaciones: {
      reserva: sinSecretos(tag(x, "reservation_remarks") || tag(x, "booking_remarks")) || null,
      limpieza: sinSecretos(tag(x, "reservation_remarks_cleaning")) || null,
      llegada: sinSecretos(tag(x, "reservation_remarks_arrival")) || null,
      salida: sinSecretos(tag(x, "reservation_remarks_departure")) || null,
    },
    guest_app: tag(x, "guest_app") || null,
  };
}
// Lo justo de una ficha para una lista
// deno-lint-ignore no-explicit-any
function resumen(f: any) {
  if (!f.encontrada) return f;
  const g = f;
  return {
    numero: g.numero, apartamento: g.apartamento, estado: g.estado, entrada: g.entrada, salida: g.salida, noches: g.noches,
    hora_llegada: g.hora_llegada, personas: g.personas, canal: g.canal, fecha_reserva: g.fecha_reserva,
    cliente: g.cliente.nombre, idioma: g.cliente.idioma, total: g.dinero.total, pagado: g.dinero.pagado, pendiente: g.dinero.pendiente,
    obs_limpieza: g.observaciones.limpieza, obs_reserva: g.observaciones.reserva,
  };
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "método no permitido" }, 405);
  const relojClave = req.headers.get("x-reloj-clave") ?? "";
  let permitido = false;
  try { permitido = relojClave.length >= 20 && (await rpc<boolean>("reloj_ok", { p_clave: relojClave })) === true; } catch { permitido = false; }
  if (!permitido) return json({ error: "sin permiso" }, 403);

  const u = (Deno.env.get("ICNEA_USER") ?? "").trim(), p = (Deno.env.get("ICNEA_PASSWORD") ?? "").trim();
  // De las respuestas se borra la contraseña. El usuario es el número de cuenta (va delante en el código de cada piso): no es secreto.
  const limpiar = (t: string) => (p.length >= 6 ? t.split(p).join("***") : t);
  const responder = (b: unknown, s = 200) =>
    new Response(limpiar(JSON.stringify(b)), { status: s, headers: { "content-type": "application/json; charset=utf-8" } });

  type Par = { l: string; e: string };
  let pide: { accion?: string; numero?: string; texto?: string; desde?: string; hasta?: string; pisos?: Pisos; lodgings?: string[]; pares?: Par[]; etiquetas?: boolean; hora?: string; ensayo?: boolean; solo_piso?: string; reenviar?: string[]; precio?: number } = {};
  try { pide = await req.json(); } catch { return json({ error: "cuerpo incorrecto" }, 400); }
  const accion = pide.accion ?? "";
  const pisos: Pisos = pide.pisos && typeof pide.pisos === "object" ? pide.pisos : {};
  const esPiso = (l: unknown): l is string => typeof l === "string" && /^\d{6,10}$/.test(l) && l in pisos;   // solo pisos que manda la base
  const inicio = Date.now();
  let llamadas = 0;

  try {
    if (!u || !p) throw new Error("faltan los secretos de ICNEA");
    const link = `<link><user>${esc(u)}</user><password>${esc(p)}</password></link>`;
    const leerFicha = async (id: string) => { llamadas++; return await icnea(ICNEA.detalle, `<booking_request>${link}<booking><booking_id>${id}</booking_id></booking></booking_request>`); };
    const leerIndice = async (l: string, desde: string, hasta: string) => {
      llamadas++;
      const x = await icnea(ICNEA.indice, `<booking_request_index>${link}<dates><date_from>${desde}</date_from><date_to>${hasta}</date_to><date_type>arrival_date</date_type><lodging_id>${l}</lodging_id></dates></booking_request_index>`);
      return [...x.matchAll(/<booking_id>\s*(\d+)\s*<\/booking_id>/gi)].map((m) => m[1]);
    };
    // Reservas que entran en esos (piso, día de entrada): números de ICNEA, sin repetir
    const numerosDe = async (pares: Par[]) => {
      const vistos = new Set<string>(), ids = new Set<string>();
      const unicos = pares.filter((x) => esPiso(x?.l) && esFecha(x?.e) && !vistos.has(x.l + x.e) && vistos.add(x.l + x.e)).slice(0, 160);
      await porLotes(unicos, LOTE, async (x) => { try { for (const id of await leerIndice(x.l, x.e, x.e)) ids.add(id); } catch { /* ese piso se salta */ } });
      return [...ids];
    };

    // ── reserva: ficha completa por su número de ICNEA ─────────────────────────────────────────────
    if (accion === "reserva") {
      if (typeof pide.numero !== "string" || !/^\d{3,9}$/.test(pide.numero)) return json({ ok: false, motivo: "falta el número de reserva de ICNEA (solo cifras)" }, 400);
      const x = await leerFicha(pide.numero);
      const f = ficha(x, pide.numero, pisos);
      const sal = await rpc<string>("icnea_sync_sal", {});
      const extra = pide.etiquetas === true   // solo nombres de etiquetas (nunca valores): sirve para revisar qué manda ICNEA
        ? { etiquetas: [...new Set([...x.matchAll(/<(\w+)[\s>]/g)].map((m) => m[1]).filter((k) => !VETADA.test(k)))].sort() } : {};
      return responder({ ok: f.encontrada, reserva: f, huella: sal ? await hmac(sal, pide.numero) : null, ...extra, llamadas, ms: Date.now() - inicio });
    }

    // ── ultimas_reservas: las que la base ha visto entrar desde una fecha (la base manda piso y día) ──
    if (accion === "ultimas_reservas") {
      const ids = (await numerosDe(Array.isArray(pide.pares) ? pide.pares : [])).slice(0, 60);
      const filas: unknown[] = [];
      await porLotes(ids, LOTE, async (id) => { try { filas.push(resumen(ficha(await leerFicha(id), id, pisos))); } catch { /* se salta */ } });
      return responder({ ok: true, reservas: filas, llamadas, ms: Date.now() - inicio });
    }

    // ── buscar: por nombre, correo, teléfono, referencia del canal o número ─────────────────────────
    if (accion === "buscar") {
      const texto = typeof pide.texto === "string" ? pide.texto.trim() : "";
      if (texto.length < 3) return json({ ok: false, motivo: "escribe al menos 3 letras o cifras" }, 400);
      const filas: unknown[] = [];
      if (/^\d{4,9}$/.test(texto)) {      // puede ser el número de ICNEA
        const f = ficha(await leerFicha(texto), texto, pisos);
        if (f.encontrada) filas.push(resumen(f));
      }
      const ids = (await numerosDe(Array.isArray(pide.pares) ? pide.pares : [])).filter((id) => id !== texto);
      const aLeer = ids.slice(0, MAX_FICHAS);
      const aguja = plano(texto), agujaNum = texto.replace(/\D/g, "");
      await porLotes(aLeer, LOTE, async (id) => {
        try {
          const x = await leerFicha(id);
          const donde = plano([tag(x, "customer_name"), tag(x, "customer_first_name"), tag(x, "customer_last_name"), tag(x, "customer_email"), tag(x, "agency_reservation"), tag(x, "reservation")].join(" | "));
          const tel = tag(x, "customer_telephone").replace(/\D/g, "");
          if (donde.includes(aguja) || (agujaNum.length >= 6 && tel.includes(agujaNum))) filas.push(resumen(ficha(x, id, pisos)));
        } catch { /* se salta */ }
      });
      return responder({ ok: true, encontradas: filas, fichas_revisadas: aLeer.length, sin_revisar: ids.length - aLeer.length, llamadas, ms: Date.now() - inicio });
    }

    // ── disponibilidad (varios pisos, unas fechas) y calendario (un piso, día a día) ────────────────
    if (accion === "disponibilidad" || accion === "calendario") {
      if (!esFecha(pide.desde) || !esFecha(pide.hasta) || pide.hasta <= pide.desde) return json({ ok: false, motivo: "faltan desde y hasta (aaaa-mm-dd); hasta es el día de salida" }, 400);
      const noches = Math.round((new Date(pide.hasta).getTime() - new Date(pide.desde).getTime()) / 86_400_000);
      if (noches > (accion === "calendario" ? 92 : 31)) return json({ ok: false, motivo: "demasiados días de una vez" }, 400);
      const ls = (Array.isArray(pide.lodgings) ? pide.lodgings : []).filter(esPiso).slice(0, accion === "calendario" ? 1 : 80);
      if (!ls.length) return json({ ok: false, motivo: "no hay pisos que mirar" }, 400);
      const desde = pide.desde, ultima = dia(pide.hasta, -1);
      const out: unknown[] = [];
      await porLotes(ls, LOTE, async (l) => {
        try {
          llamadas++;
          const x = await icnea(ICNEA.disp, `<availability_request>${link}<lodging><lodging_id>${l}</lodging_id><date_from>${desde}</date_from><date_to>${ultima}</date_to></lodging></availability_request>`);
          const ko = tag(x, "ko");
          if (ko) { out.push({ apartamento: pisos[l], error: ko.slice(0, 100) }); return; }
          const dias = bloques(x, "date").map((b) => {
            const a = b.match(/<availability>\s*(-?\d+)\s*<\/availability>/i);
            const r = bloques(b, "rate")[0] ?? "";
            return { dia: tag(b, "day").slice(0, 10), libre: a ? parseInt(a[1], 10) >= 1 : null, precio: num(tag(r, "price")), minimo: num(tag(r, "minimum_stay")), sin_entrada: /^(1|true|yes)$/i.test(tag(r, "closed_to_arrival")) };
          }).filter((d) => esFecha(d.dia) && d.dia >= desde && d.dia <= ultima).sort((a, b) => a.dia.localeCompare(b.dia));
          if (accion === "calendario") { out.push({ apartamento: pisos[l], dias }); return; }
          const libre = dias.length === noches && dias.every((d) => d.libre === true);
          const precio = libre && dias.every((d) => d.precio !== null) ? Math.round(dias.reduce((s, d) => s + (d.precio ?? 0), 0) * 100) / 100 : null;
          out.push({
            apartamento: pisos[l], libre, precio_noches: precio, minimo_noches: dias[0]?.minimo ?? null, sin_entrada_ese_dia: dias[0]?.sin_entrada ?? null,
            noches_ocupadas: libre ? [] : dias.filter((d) => d.libre !== true).map((d) => d.dia),
          });
        } catch { out.push({ apartamento: pisos[l], error: "ICNEA no contesta" }); }
      });
      out.sort((a, b) => String((a as { apartamento?: string }).apartamento).localeCompare(String((b as { apartamento?: string }).apartamento)));
      return responder(accion === "calendario" ? { ok: true, ...(out[0] as object), llamadas, ms: Date.now() - inicio } : { ok: true, desde, hasta: pide.hasta, noches, pisos: out, llamadas, ms: Date.now() - inicio });
    }

    // ── Solo para la reserva de PRUEBA del piso Loto: ponerle datos de contacto inventados, para comprobar
    //    después que una escritura normal no los borra. Nunca toca una reserva de verdad.
    if (accion === "prueba_contacto") {
      if (typeof pide.numero !== "string" || !/^\d{3,9}$/.test(pide.numero)) return json({ ok: false, motivo: "falta el número" }, 400);
      const antes = await leerFicha(pide.numero);
      if (!pide.solo_piso || tag(antes, "lodging_id") !== pide.solo_piso || !tag(antes, "customer_name").startsWith("PRUEBA CODE"))
        return responder({ ok: false, motivo: "solo vale para la reserva de prueba del piso Loto", llamadas }, 409);
      llamadas++;
      const r = await icnea(ICNEA.cabecera, `<booking_header_change>${link}<booking><booking_id>${pide.numero}</booking_id>` +
        `<customer_email>prueba.code@example.com</customer_email><customer_telephone>+34600000000</customer_telephone><customer_address>Calle de prueba 1</customer_address>` +
        `<customer_city>Prueba</customer_city><customer_zip>00000</customer_zip><customer_language>ES</customer_language><flight_number>PRUEBA1</flight_number></booking></booking_header_change>`);
      const d = await leerFicha(pide.numero);
      return responder({ ok: !tag(r, "ko"), icnea_dice: tag(r, "ko").slice(0, 120) || null, puestos: Object.fromEntries(REENVIABLES.map((t) => [t, tag(d, t)])), llamadas });
    }

    // ── ESCRITURA: NOCHE EXTRA (Chio 07/12/2026). Solo AÑADE noches al final, con el precio por noche que se diga.
    //    Probado el 06/12 en el piso Loto: booking_dates_change con «update» y TODAS las noches con su precio añade noches.
    //    «cancel» ANULA LA RESERVA ENTERA: no se usa nunca. Quitar noches: no se hace desde aquí.
    if (accion === "noche_extra") {
      if (typeof pide.numero !== "string" || !/^\d{3,9}$/.test(pide.numero)) return json({ ok: false, motivo: "falta el número de reserva de ICNEA (solo cifras)" }, 400);
      if (!esFecha(pide.hasta)) return json({ ok: false, motivo: "falta «hasta»: el NUEVO día de salida (aaaa-mm-dd)" }, 400);
      // Sin precio → la regla de Chio (lo pagado por noche en ICNEA, sin los 45 € de limpieza, − 20 €). Con precio → ese.
      const sinPrecio = pide.precio === undefined || pide.precio === null || (pide.precio as unknown) === "" || (pide.precio as unknown) === "icnea";
      const precioPedido = sinPrecio ? null : Number(pide.precio);
      if (precioPedido !== null && (!Number.isFinite(precioPedido) || precioPedido <= 0 || precioPedido > 1000)) return json({ ok: false, motivo: "el precio por noche tiene que estar entre 1 y 1000 € (o no ponerlo: se usa la regla de Chio)" }, 400);
      const antes = await leerFicha(pide.numero);
      const f = ficha(antes, pide.numero, pisos);
      const lodging = tag(antes, "lodging_id");
      if (!f.encontrada) return responder({ ok: false, motivo: "ICNEA no devuelve esa reserva", llamadas }, 404);
      if (!esPiso(lodging)) return responder({ ok: false, motivo: "esa reserva es de un piso que la base no conoce", llamadas }, 409);
      if (/cancel|anul/i.test(f.estado)) return responder({ ok: false, motivo: "esa reserva está cancelada", llamadas }, 409);
      if (typeof pide.solo_piso === "string" && pide.solo_piso && (lodging !== pide.solo_piso || !tag(antes, "customer_name").startsWith("PRUEBA")))
        return responder({ ok: false, motivo: "La escritura está en modo PRUEBA: solo en reservas de prueba del piso Loto.", llamadas }, 409);
      const noches = [...seccion(antes, "dates").matchAll(/<date>([\s\S]*?)<\/date>/gi)]
        .map((m) => ({ dia: tag(m[1], "day").slice(0, 10), precio: num(tag(m[1], "price")) }))
        .filter((d) => esFecha(d.dia)).sort((a, b) => a.dia.localeCompare(b.dia));
      if (!noches.length || noches.some((d) => d.precio === null)) return responder({ ok: false, motivo: "no puedo leer el precio de las noches que ya tiene: no la toco", llamadas }, 409);
      const nuevas: string[] = [];
      for (let d = f.salida; d < pide.hasta && nuevas.length <= 14; d = dia(d, 1)) nuevas.push(d);
      if (!nuevas.length) return responder({ ok: false, motivo: `la salida ya es el ${f.salida}: «hasta» tiene que ser posterior`, llamadas }, 409);
      if (nuevas.length > 14) return responder({ ok: false, motivo: "como mucho 14 noches extra de una vez", llamadas }, 409);
      llamadas++;
      const x = await icnea(ICNEA.disp, `<availability_request>${link}<lodging><lodging_id>${lodging}</lodging_id><date_from>${nuevas[0]}</date_from><date_to>${nuevas[nuevas.length - 1]}</date_to></lodging></availability_request>`);
      const libres = new Map<string, number>();
      const tarifa = new Map<string, number | null>();
      for (const b of bloques(x, "date")) {
        const a = b.match(/<availability>\s*(-?\d+)\s*<\/availability>/i);
        const d = tag(b, "day").slice(0, 10);
        libres.set(d, a ? parseInt(a[1], 10) : 0);
        tarifa.set(d, num(tag(bloques(b, "rate")[0] ?? "", "price")));
      }
      const ocupadas = nuevas.filter((n) => !((libres.get(n) ?? 0) >= 1));
      if (ocupadas.length) return responder({ ok: false, motivo: "esas noches no están libres en ICNEA (otra reserva o cerradas)", noches_ocupadas: ocupadas, llamadas }, 409);
      // REGLA DE CHIO (R-06.12-NOCHE-EXTRA-PRECIO, confirmada el 07/12): precio = lo que ha pagado el cliente por noche
      // según su reserva de ICNEA − 20 €. Si el TOTAL lleva los 45 € de limpieza (Total − Suma de noches = 45 €), se restan
      // antes de dividir. Ejemplo: MULHACÉN total 393,39 = 348,39 noches + 45 limpieza → 174,20 €/noche → noche extra 154 €.
      const r2 = (v: number) => Math.round(v * 100) / 100;
      const regla = precioReglaChio(f.dinero.total as number | null, noches.map((d) => d.precio as number));
      const precioDe = (_d: string) => precioPedido ?? regla.precio;
      const referencia = {
        regla: "R-06.12-NOCHE-EXTRA-PRECIO: lo pagado por noche (sin los 45 € de limpieza) − 20 €",
        calculo: regla.calculo,
        precio_regla_por_noche: regla.precio,
        precio_tarifa_icnea_por_noche: nuevas.map((d) => ({ dia: d, precio: tarifa.get(d) ?? null })),
        usado: precioPedido === null ? "regla de Chio" : "precio que has dicho",
        ...(regla.revisar ? { revisar: regla.revisar } : {}),
      };
      const extras = nuevas.map((d) => ({ dia: d, precio: precioDe(d) as number }));
      const sumaExtra = r2(extras.reduce((s, d) => s + d.precio, 0));
      const todas = [...noches.map((d) => ({ dia: d.dia, precio: d.precio as number })), ...extras];
      const cuerpo = `<action>update</action><dates>${todas.map((d) => `<date><day>${d.dia}</day><price>${d.precio.toFixed(2)}</price></date>`).join("")}</dates>`;
      const totalAntes = f.dinero.total ?? 0;
      if (pide.ensayo === true) return responder({ ok: true, ensayo: true, nota: "ENSAYO: no se ha cambiado nada", apartamento: f.apartamento,
        ahora: { entrada: f.entrada, salida: f.salida, total: totalAntes },
        quedaria: { entrada: f.entrada, salida: pide.hasta, noches_extra: extras, suma_noches_extra: sumaExtra, total_aprox: r2(totalAntes + sumaExtra) }, referencia, llamadas });
      llamadas++;
      const r = await icnea(ICNEA.fechas, `<booking_dates_change>${link}<booking><booking_id>${pide.numero}</booking_id>${cuerpo}</booking></booking_dates_change>`);
      const ko = tag(r, "ko");
      const despues = await leerFicha(pide.numero);
      const g = ficha(despues, pide.numero, pisos);
      const bien = g.encontrada && !/cancel|anul/i.test(g.estado) && g.entrada === f.entrada && g.salida === pide.hasta;
      const otros = VIGILADAS.filter((t) => t !== "total_amount" && tag(antes, t) !== tag(despues, t));
      return responder({ ok: bien && !otros.length, apartamento: f.apartamento, ...(ko ? { icnea_dice: ko.slice(0, 160) } : {}),
        antes: { entrada: f.entrada, salida: f.salida, total: totalAntes },
        despues: g.encontrada ? { entrada: g.entrada, salida: g.salida, total: g.dinero.total, estado: g.estado } : null,
        noches_extra: extras, suma_noches_extra: sumaExtra, referencia,
        ...(otros.length ? { aviso: "OJO: al cambiar las fechas han cambiado también estos campos", campos_cambiados: otros } : {}),
        siguiente: "La limpieza se mueve sola con la sincronización (3-5 min). Avisa tú al cliente y al equipo.", llamadas, ms: Date.now() - inicio }, bien ? 200 : 502);
    }

    // ── ESCRITURA: un solo campo de la cabecera de la reserva ───────────────────────────────────────
    if (accion in CAMPO) {
      if (typeof pide.numero !== "string" || !/^\d{3,9}$/.test(pide.numero)) return json({ ok: false, motivo: "falta el número de reserva de ICNEA (solo cifras)" }, 400);
      const campo = CAMPO[accion], esHora = accion.startsWith("hora_");
      const antes = await leerFicha(pide.numero);
      const f = ficha(antes, pide.numero, pisos);
      const lodging = tag(antes, "lodging_id");
      if (!f.encontrada) return responder({ ok: false, motivo: "ICNEA no devuelve esa reserva", llamadas }, 404);
      if (!esPiso(lodging)) return responder({ ok: false, motivo: "esa reserva es de un piso que la base no conoce", llamadas }, 409);
      if (/cancel|anul/i.test(f.estado)) return responder({ ok: false, motivo: "esa reserva está cancelada", llamadas }, 409);
      if (typeof pide.solo_piso === "string" && pide.solo_piso && (lodging !== pide.solo_piso || !tag(antes, "customer_name").startsWith("PRUEBA CODE")))
        return responder({ ok: false, motivo: "La escritura está en modo PRUEBA: solo se puede escribir en la reserva de prueba del piso Loto.", llamadas }, 409);
      const previo = tag(antes, campo);
      let valor = "";
      if (esHora) {
        const m = (pide.hora ?? "").trim().match(/^([01]?\d|2[0-3])[:.h]([0-5]\d)$/);
        if (!m) return json({ ok: false, motivo: "la hora tiene que ser hh:mm (por ejemplo 16:30)" }, 400);
        valor = m[1].padStart(2, "0") + ":" + m[2];
      } else {
        const texto = (pide.texto ?? "").replace(/\s+/g, " ").trim();
        if (texto.length < 2) return json({ ok: false, motivo: "falta el texto" }, 400);
        if (plano(previo).includes(plano(texto))) return responder({ ok: true, sin_cambios: true, motivo: "eso ya estaba escrito", valor: sinSecretos(previo), llamadas });
        valor = previo ? `${previo} · ${texto}` : texto;      // se AÑADE: nunca se borra lo que había
        if (valor.length > 500) return responder({ ok: false, motivo: `no cabe: ICNEA admite 500 letras y ya hay ${previo.length}`, llamadas }, 409);
      }
      // El idioma se reenvía siempre tal cual está: si falta, ICNEA lo cambia a inglés. La base puede pedir reenviar más datos.
      const lista = new Set<string>(["customer_language", ...(Array.isArray(pide.reenviar) ? pide.reenviar : [])].filter((t) => REENVIABLES.includes(t)));
      const cuerpo = `<booking><booking_id>${pide.numero}</booking_id><${campo}>${esc(valor)}</${campo}>` +
        [...lista].map((t) => { const v = tag(antes, t); return v ? `<${t}>${esc(v)}</${t}>` : ""; }).join("") + `</booking>`;
      if (pide.ensayo === true) return responder({ ok: true, ensayo: true, nota: "ENSAYO: no se ha escrito nada", apartamento: f.apartamento, campo, antes: sinSecretos(previo), quedaria: sinSecretos(valor), llamadas });
      llamadas++;
      const r = await icnea(ICNEA.cabecera, `<booking_header_change>${link}${cuerpo}</booking_header_change>`);
      const ko = tag(r, "ko");
      const despues = await leerFicha(pide.numero);
      const ahora = tag(despues, campo);
      const guardado = esHora ? ahora.slice(0, 5) === valor : plano(ahora) === plano(valor);
      const otros = VIGILADAS.filter((t) => t !== campo && tag(antes, t) !== tag(despues, t));
      const sal = await rpc<string>("icnea_sync_sal", {});
      return responder({
        ok: guardado && !ko && !otros.length, guardado, apartamento: f.apartamento, campo,
        antes: sinSecretos(previo), ahora: sinSecretos(ahora),
        ...(ko ? { icnea_dice: ko.slice(0, 160) } : {}),
        ...(!guardado ? { motivo: ko ? "ICNEA lo ha rechazado" : "ICNEA contestó bien pero NO lo ha guardado: ese campo no se puede escribir por la API" } : {}),
        ...(otros.length ? { aviso: "OJO: al escribir han cambiado también estos campos", campos_cambiados: otros } : {}),
        huella: sal ? await hmac(sal, pide.numero) : null, llamadas, ms: Date.now() - inicio,
      }, 200);
    }

    return json({ ok: false, motivo: "acción desconocida o no permitida" }, 400);
  } catch (e) {
    return responder({ ok: false, error: limpiar(e instanceof Error ? e.message : "error"), llamadas, ms: Date.now() - inicio }, 500);
  }
});
