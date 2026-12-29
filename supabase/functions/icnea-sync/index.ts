// icnea-sync · Sincronización automática con ICNEA. SOLO LECTURA en ICNEA.
// Montada el 01/12/2026 a petición de Chio. La llama el reloj (pg_cron) cada 3 minutos.
//
// Qué hace: lee de ICNEA las reservas de todos los pisos y las apunta en privado.icnea_reservas
//           (fechas, personas, canal, idioma, importes, comisión).
//           v5 (04/12/2026, OK de Chio): también la hora de llegada y las observaciones (de limpieza y de la
//           reserva), sin teléfonos ni correos; y, SOLO en el piso KOMODIN, el nombre de la reserva, que ahí
//           es el texto de una limpieza externa («limpiar piso Alex»), no un huésped.
//           v6 (04/12/2026): también las observaciones de llegada y de salida (en privado, como las demás).
//           v8 (16/12/2026, Chio, R-16.12-NOMBRE-CLIENTE-SIEMPRE-EN-ICNEA): también el NOMBRE Y APELLIDOS del cliente
//           (columna privado.icnea_reservas.cliente; la base lo copia a la estancia para que recepción busque por nombre).
//           v10 (29/12/2026, OK de Chio): enlace de la Guest App (columna guest_app) y reservas de la app del propietario
//           marcadas como de propietario por su nota.
// Qué NO hace: no escribe en ICNEA; no toca estancias, limpiezas ni tarifas; no guarda teléfonos, correos ni el
//              número de reserva (solo una huella con sal secreta).
// Secretos: ICNEA_USER, ICNEA_PASSWORD (ICNEA); clave del reloj en el Vault (reloj_clave).

const ICNEA = {
  inventario: "https://ws.icnea.net/inventory_index_request.aspx",
  indice: "https://ws.icnea.net/booking_request_index.aspx",
  detalle: "https://ws.icnea.net/booking_request.aspx",
};
// ICNEA no deja pedir más de 3 meses de golpe («date range greater 3 months»), así que el índice
// se pide en 5 ventanas de 89 días: desde hace 30 días hasta ~13 meses vista.
// En cada pasada se lee la ventana cercana (la que importa hoy) y UNA de las 4 lejanas, por turnos.
const ATRAS = 30;             // reservas que entraron hasta hace 30 días (estancias largas en curso)
const VENTANA = 88;           // días de cada ventana (89 con el primero)
const MAX_DETALLES = 90;      // fichas de reserva que se leen como mucho en cada pasada
const LOTE = 8;               // peticiones a ICNEA a la vez
const CERCA_MIN = 55;         // reservas que llegan en 3 días: se releen cada hora
const LEJOS_HORAS = 12;       // el resto: cada 12 horas

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "content-type": "application/json; charset=utf-8" } });
const esc = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&apos;" }[c]!));
// Lee el texto de una etiqueta, también si viene envuelto en <![CDATA[ … ]]>
const VALOR = `\\s*(?:<!\\[CDATA\\[([\\s\\S]*?)\\]\\]>|([^<]*?))\\s*`;
const tag = (x: string, t: string) => {
  const m = x.match(new RegExp(`<${t}>${VALOR}</${t}>`, "i"));
  return m ? (m[1] ?? m[2] ?? "").trim() : "";
};
const todos = (x: string, t: string) =>
  [...x.matchAll(new RegExp(`<${t}>${VALOR}</${t}>`, "gi"))].map((m) => (m[1] ?? m[2] ?? "").trim());
// Todas las etiquetas de nombre del cliente (no las del canal ni las del piso).
const nombresCliente = (x: string) =>
  [...x.matchAll(new RegExp(`<(\\w*name\\w*)>${VALOR}</\\1>`, "gi"))]
    .filter((m) => !/agency|lodging|company|public|room|rate/i.test(m[1]))
    .map((m) => m[2] ?? m[3] ?? "").join(" ");
const seccion = (x: string, t: string) => (x.match(new RegExp(`<${t}>([\\s\\S]*?)</${t}>`, "i")) ?? [])[1] ?? "";
const num = (v: string) => { const n = Number(String(v).replace(",", ".")); return Number.isFinite(n) && v !== "" ? Math.round(n * 100) / 100 : null; };
const ent = (v: string) => { const n = parseInt(v, 10); return Number.isFinite(n) ? n : null; };
const fecha = (v: string) => (/^\d{4}-\d{2}-\d{2}/.test(v) ? v.slice(0, 10) : null);
const corto = (v: string, n: number) => (v ? v.slice(0, n) : null);
const dia = (d: Date, n: number) => { const x = new Date(d); x.setUTCDate(x.getUTCDate() + n); return x.toISOString().slice(0, 10); };
// Texto libre (observaciones): se quitan correos y teléfonos (9 cifras o más) antes de guardarlo.
const textoLimpio = (v: string, n: number) => {
  const t = (v ?? "")
    .replace(/[\w.+-]+@[\w-]+\.[\w.-]+/g, "[correo]")
    .replace(/\+?\d[\d\s().-]{7,}\d/g, (m) => ((m.match(/\d/g) ?? []).length >= 9 ? "[teléfono]" : m))
    .replace(/\s+/g, " ").trim();
  return t ? t.slice(0, n) : null;
};
// v8: nombre del cliente: «customer_name» o nombre + apellidos. Sin correos ni teléfonos; nada de restos «[correo]».
const nombreCliente = (x: string) => {
  const c = tag(x, "customer_name") ||
    [tag(x, "customer_first_name") || tag(x, "customer_firstname"), tag(x, "customer_last_name") || tag(x, "customer_surname") || tag(x, "customer_lastname")]
      .filter(Boolean).join(" ");
  const t = textoLimpio(c, 120);
  return t && !/^\[(correo|teléfono)\]$/.test(t) ? t : null;
};
// v9 (Chio 16/12): teléfono del cliente para que recepción le llame o le escriba. Solo cifras y «+», 7–16 cifras.
const telefonoCliente = (x: string) => {
  const v = tag(x, "customer_telephone") || tag(x, "customer_phone") || tag(x, "customer_mobile");
  // Solo para comprobar (nunca el número): ¿viene vacío, con cifras o con otra cosa?
  camposVistos.add(!v ? "telefono:vacio" : /\d{6}/.test(v.replace(/\D/g, "")) ? "telefono:con_cifras" : "telefono:sin_cifras_" + v.replace(/[\w]/g, "x").slice(0, 12));
  const t = (v ?? "").replace(/[^\d+]/g, "").replace(/(?!^)\+/g, "");
  const n = t.replace(/\D/g, "").length;
  return n >= 7 && n <= 16 ? t : null;
};
const HORA = /^\d{1,2}:\d{2}/;
// Nombres (solo nombres, nunca valores) de las etiquetas de observaciones y horas que trae ICNEA: sirve para comprobar.
const camposVistos = new Set<string>();

async function hmac(sal: string, texto: string) {
  const k = await crypto.subtle.importKey("raw", new TextEncoder().encode(sal), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const f = new Uint8Array(await crypto.subtle.sign("HMAC", k, new TextEncoder().encode(texto)));
  return Array.from(f, (b) => b.toString(16).padStart(2, "0")).join("");
}
async function porLotes<T>(xs: T[], n: number, f: (x: T) => Promise<void>) {
  for (let i = 0; i < xs.length; i += n) await Promise.all(xs.slice(i, i + n).map(f));
}
async function icnea(url: string, body: string) {
  const corte = new AbortController();
  const reloj = setTimeout(() => corte.abort(), 25_000);
  try {
    const r = await fetch(url, { method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" }, body, signal: corte.signal });
    return await r.text();
  } finally { clearTimeout(reloj); }
}

// Llamadas a la base (solo funciones permitidas al servidor)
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
  if (!r.ok) throw new Error(`base ${nombre}: ${r.status} ${t.slice(0, 120)}`);
  return (t ? JSON.parse(t) : null) as T;
}

// v10: enlace de la Guest App, solo https://app.icnea.net/guest.html?id=…
function guestApp(x: string): string | null {
  const v = tag(x, "guest_app").replace(/&amp;/g, "&").trim();
  return /^https:\/\/app\.icnea\.net\/guest\.html\?id=[A-Za-z0-9%+/=._-]{10,200}$/.test(v) ? v : null;
}

// Ficha de una reserva → fila (sin teléfonos ni correos)
function leerFicha(x: string, clave: string) {
  const bloqueDias = seccion(x, "dates");
  const dias = todos(bloqueDias, "day").map(fecha).filter((d): d is string => !!d).sort();
  if (!dias.length) return null;
  const preciosNoche = todos(bloqueDias, "price").map(num).filter((n): n is number => n !== null);
  const bloqueExtras = seccion(x, "adds_on_stay");
  const extras = [...bloqueExtras.matchAll(/<add_on_stay>([\s\S]*?)<\/add_on_stay>/gi)].map((m) => ({
    id: corto(tag(m[1], "add_on_stay_id"), 20),
    texto: corto(tag(m[1], "text"), 40),
    importe: num(tag(m[1], "price")),
  }));
  const suma = (xs: (number | null)[]) => xs.length ? Math.round(xs.reduce((a: number, b) => a + (b ?? 0), 0) * 100) / 100 : null;
  const nombre = nombresCliente(x);
  for (const m of x.matchAll(/<(\w*(?:remark|_time|note|observ|phone|tele|mobil|movil|contact)\w*)>/gi)) camposVistos.add(m[1].toLowerCase());
  const esKomodin = /[kc]omod[ií]n/i.test(tag(x, "lodging_public_name") + " " + tag(x, "lodging_company_name"));
  const horaLlegada = tag(x, "arrival_time");
  return {
    clave,
    icnea_alojamiento: ent(tag(x, "lodging_id")),
    estado: corto(tag(x, "booking_status") || tag(x, "reservation_status") || "desconocido", 30),
    entrada: dias[0],
    salida: dia(new Date(dias[dias.length - 1] + "T00:00:00Z"), 1),
    noches: dias.length,
    adultos: ent(tag(x, "people")),
    ninos: ent(tag(x, "children")),
    bebes: ent(tag(x, "babies")),
    canal: corto(tag(x, "agency_name") || "directa/web", 40),
    fecha_reserva: fecha(tag(x, "booking_date")) ?? fecha(tag(x, "reservation_date")),
    hora_salida: corto(tag(x, "departure_time"), 8),
    idioma: corto(tag(x, "customer_language"), 10),
    // v10 (Chio 29/12): también las reservas que crea la app del propietario (el cliente va con su nombre, sin «propietario»).
    propietario: /propietari/i.test(nombre) || /App del propietario · petición n\.º/.test(tag(x, "reservation_remarks") || tag(x, "booking_remarks")),
    moneda: corto(tag(x, "currency"), 3),
    total: num(tag(x, "total_amount")),
    importe_noches: suma(preciosNoche),
    extras: suma(extras.map((e) => e.importe)),
    extras_detalle: extras,
    comision: num(tag(x, "commission_amount")),
    prepago: num(tag(x, "prepayment")),
    descuento: num(tag(x, "reservation_reduction")),
    fianza: num(tag(x, "security_deposit")),
    hora_llegada: HORA.test(horaLlegada) ? horaLlegada.slice(0, 5) : null,
    obs_limpieza: textoLimpio(tag(x, "reservation_remarks_cleaning"), 500),
    obs_reserva: textoLimpio(tag(x, "reservation_remarks") || tag(x, "booking_remarks"), 500),
    obs_llegada: textoLimpio(tag(x, "reservation_remarks_arrival"), 500),
    obs_salida: textoLimpio(tag(x, "reservation_remarks_departure"), 500),
    // SOLO en KOMODIN: el nombre es el texto de la tarea externa (Chio 04/12).
    texto_komodin: esKomodin
      ? textoLimpio(tag(x, "customer_name") || `${tag(x, "customer_first_name")} ${tag(x, "customer_last_name")}`, 120)
      : null,
    // v8 (Chio 16/12): nombre del cliente para que recepción busque por nombre. En KOMODIN no (no es un huésped).
    cliente: esKomodin ? null : nombreCliente(x),
    // v9 (Chio 16/12): teléfono del cliente (solo para Recepción y Claude; nunca en Limpieza).
    telefono: esKomodin ? null : telefonoCliente(x),
    // v10 (Chio 29/12): enlace de la Guest App de ICNEA (pago con tarjeta, check-in). Solo lectura; solo si tiene la forma buena.
    guest_app: esKomodin ? null : guestApp(x),
  };
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "método no permitido" }, 405);
  const inicio = new Date();
  // 1. Solo el reloj puede llamar
  const relojClave = req.headers.get("x-reloj-clave") ?? "";
  let permitido = false;
  try { permitido = relojClave.length >= 20 && (await rpc<boolean>("reloj_ok", { p_clave: relojClave })) === true; } catch { permitido = false; }
  if (!permitido) return json({ error: "sin permiso" }, 403);

  const u = (Deno.env.get("ICNEA_USER") ?? "").trim(), p = (Deno.env.get("ICNEA_PASSWORD") ?? "").trim();
  const limpiar = (t: string) => (u ? t.split(u).join("***") : t).split(p || "\u0000").join("***");
  try {
    if (!u || !p) throw new Error("faltan los secretos de ICNEA");
    const link = `<link><user>${esc(u)}</user><password>${esc(p)}</password></link>`;
    const sal = await rpc<string>("icnea_sync_sal", {});
    if (!sal) throw new Error("falta la sal de la huella");

    // 2. Pisos
    const inv = await icnea(ICNEA.inventario, `<inventory_index_request>${link}</inventory_index_request>`);
    const pisos = [...new Set([...inv.matchAll(/<lodging_id>\s*(\d+)\s*<\/lodging_id>/gi)].map((m) => m[1]))];
    if (!pisos.length) throw new Error("ICNEA no devuelve pisos: " + limpiar(tag(inv, "ko") || inv.replace(/\s+/g, " ").slice(0, 80)));

    // 3. Índice: qué reservas hay
    const hoy = new Date(Date.UTC(inicio.getUTCFullYear(), inicio.getUTCMonth(), inicio.getUTCDate()));
    const ventanas: { desde: string; hasta: string }[] = [];
    for (let i = 0; i < 5; i++) {
      const a = -ATRAS + i * (VENTANA + 1);
      ventanas.push({ desde: dia(hoy, a), hasta: dia(hoy, a + VENTANA) });
    }
    const turno = Math.floor(inicio.getTime() / 180_000) % 4;   // cambia en cada pasada de 3 minutos
    const aPedir = [ventanas[0], ventanas[1 + turno]];
    // Lectura puntual hacia atrás (p. ej. liquidación de un mes): solo con la clave del reloj,
    // una sola ventana de como mucho 89 días y nunca antes de 2026. Sustituye a la ventana lejana.
    try {
      const pide = await req.json() as { ventana_extra?: { desde?: string; hasta?: string } };
      const d = fecha(pide?.ventana_extra?.desde ?? ""), h = fecha(pide?.ventana_extra?.hasta ?? "");
      if (d && h && d >= "2026-01-01" && h >= d &&
          (new Date(h).getTime() - new Date(d).getTime()) / 86_400_000 <= VENTANA) aPedir[1] = { desde: d, hasta: h };
    } catch { /* sin cuerpo: pasada normal */ }
    const enIndice = new Map<string, string>(); // número → huella (el número solo vive en memoria)
    const pisoDe = new Map<string, string>();   // 182: número → piso de ICNEA en el que sale en el índice
    const completas: { desde: string; hasta: string }[] = [];  // ventanas que salieron enteras
    let fallosIndice = 0, rechazo = "";
    for (const v of aPedir) {
      let fallos = 0, vistas = 0;
      await porLotes(pisos, LOTE, async (l) => {
        try {
          const x = await icnea(ICNEA.indice,
            `<booking_request_index>${link}<dates><date_from>${v.desde}</date_from><date_to>${v.hasta}</date_to><date_type>arrival_date</date_type><lodging_id>${l}</lodging_id></dates></booking_request_index>`);
          const ko = tag(x, "ko");
          if (ko) { fallos++; rechazo ||= limpiar(ko).slice(0, 80); return; }
          for (const m of x.matchAll(/<booking_id>\s*(\d+)\s*<\/booking_id>/gi)) { enIndice.set(m[1], ""); pisoDe.set(m[1], l); vistas++; }
        } catch { fallos++; }
      });
      fallosIndice += fallos;
      if (fallos === 0 && vistas > 0) completas.push(v);   // una ventana vacía o con fallos nunca borra nada
    }
    for (const id of enIndice.keys()) enIndice.set(id, await hmac(sal, id));

    // 4. Qué fichas hay que leer en esta pasada
    // 182 (21/12): si una reserva sale en el índice de OTRO piso del que tenemos (cambio de piso en ICNEA), se relee ya.
    let estado: { clave: string; entrada: string; detalle_leido: string; icnea_alojamiento?: string | number | null }[];
    try { estado = await rpc("icnea_sync_estado2", {}); } catch { estado = await rpc("icnea_sync_estado", {}); }
    const conocidas = new Map(estado.map((e) => [e.clave, e]));
    const ahora = inicio.getTime(), en3dias = dia(hoy, 3), ayer = dia(hoy, -1);
    const candidatas: { id: string; clave: string; prioridad: number; entrada: string }[] = [];
    for (const [id, clave] of enIndice) {
      const c = conocidas.get(clave);
      if (!c) { candidatas.push({ id, clave, prioridad: 0, entrada: "" }); continue; }
      const pi = pisoDe.get(id);
      if (pi && c.icnea_alojamiento != null && String(c.icnea_alojamiento) !== pi) { candidatas.push({ id, clave, prioridad: 0, entrada: c.entrada }); continue; }
      const edadMin = (ahora - new Date(c.detalle_leido).getTime()) / 60_000;
      const cerca = c.entrada >= ayer && c.entrada <= en3dias;
      if (cerca && edadMin >= CERCA_MIN) candidatas.push({ id, clave, prioridad: 1, entrada: c.entrada });
      else if (edadMin >= LEJOS_HORAS * 60) candidatas.push({ id, clave, prioridad: 2, entrada: c.entrada });
    }
    candidatas.sort((a, b) => a.prioridad - b.prioridad || a.entrada.localeCompare(b.entrada));
    const aLeer = candidatas.slice(0, MAX_DETALLES);

    // 5. Leer fichas
    const filas: unknown[] = [];
    let fallosFicha = 0;
    await porLotes(aLeer, LOTE, async (c) => {
      try {
        const x = await icnea(ICNEA.detalle, `<booking_request>${link}<booking><booking_id>${c.id}</booking_id></booking></booking_request>`);
        const f = leerFicha(x, c.clave);
        if (f && f.icnea_alojamiento) filas.push(f); else fallosFicha++;
      } catch { fallosFicha++; }
    });

    // 6. Guardar. Solo se marca como desaparecido lo que cae en una ventana que salió entera.
    const indiceEntero = completas.length === aPedir.length;
    const aviso = [
      fallosIndice ? `${fallosIndice} pisos sin índice${rechazo ? " (" + rechazo + ")" : ""}` : "",
      fallosFicha ? `${fallosFicha} fichas sin leer` : "",
      candidatas.length > aLeer.length ? `${candidatas.length - aLeer.length} fichas para la próxima pasada` : "",
    ].filter(Boolean).join("; ");
    const res = await rpc<Record<string, number>>("icnea_sync_guardar", {
      p_filas: filas,
      p_vistas: completas.length ? [...enIndice.values()] : null,
      p_ventanas: completas,
      p_run: { inicio: inicio.toISOString(), ok: indiceEntero && fallosFicha === 0, pisos: pisos.length, en_indice: enIndice.size, error: aviso || null },
    });
    return json({ ok: true, pisos: pisos.length, en_indice: enIndice.size, leidas: filas.length, pendientes: candidatas.length - aLeer.length, ...res, aviso: aviso || null, campos: [...camposVistos].sort() });
  } catch (e) {
    const msg = limpiar(e instanceof Error ? e.message : "error");
    try { await rpc("icnea_sync_fallo", { p_inicio: inicio.toISOString(), p_error: msg }); } catch { /* sin base: solo se devuelve */ }
    return json({ ok: false, error: msg }, 500);
  }
});
