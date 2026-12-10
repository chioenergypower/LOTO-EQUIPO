// icnea-factura · SOLO LECTURA. Hecha el 10/12/2026 por pedido de Chio: «los huéspedes, cuando se registran en la
// aplicación, dan todos sus datos: que la factura salga de ahí y solo se les pida a quien no los tenga».
//
// Qué hace: para unos (piso, día de entrada) que manda la base, lee en ICNEA las reservas y devuelve los datos de
// facturación del cliente (nombre, NIF/documento, dirección, CP, ciudad, país) con la HUELLA de la reserva (nunca el número).
// Quién la llama: solo la base (privado.fac_registro_icnea), con la clave del reloj. No escribe nada en ICNEA.
// Seguridad: la clave de ICNEA solo vive en los secretos (ICNEA_USER, ICNEA_PASSWORD); no se registra ningún dato.

const INDICE = "https://ws.icnea.net/booking_request_index.aspx";
const DETALLE = "https://ws.icnea.net/booking_request.aspx";
const LOTE = 6;

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "content-type": "application/json; charset=utf-8" } });
const esc = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&apos;" }[c]!));
const VALOR = `\\s*(?:<!\\[CDATA\\[([\\s\\S]*?)\\]\\]>|([^<]*?))\\s*`;
const tag = (x: string, t: string) => { const m = x.match(new RegExp(`<${t}>${VALOR}</${t}>`, "i")); return m ? (m[1] ?? m[2] ?? "").trim() : ""; };
const esFecha = (v: unknown): v is string => typeof v === "string" && /^\d{4}-\d{2}-\d{2}$/.test(v);

async function icnea(url: string, body: string): Promise<string> {
  for (let intento = 1; ; intento++) {
    const corte = new AbortController();
    const reloj = setTimeout(() => corte.abort(), 20_000);
    try {
      const r = await fetch(url, { method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" }, body, signal: corte.signal });
      const t = await r.text();
      if (r.status >= 500 && intento < 2) continue;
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

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "método no permitido" }, 405);
  const relojClave = req.headers.get("x-reloj-clave") ?? "";
  let permitido = false;
  try { permitido = relojClave.length >= 20 && (await rpc<boolean>("reloj_ok", { p_clave: relojClave })) === true; } catch { permitido = false; }
  if (!permitido) return json({ error: "sin permiso" }, 403);

  const u = (Deno.env.get("ICNEA_USER") ?? "").trim(), p = (Deno.env.get("ICNEA_PASSWORD") ?? "").trim();
  const limpiar = (t: string) => (p.length >= 6 ? t.split(p).join("***") : t);
  let pide: { pares?: { l: string; e: string }[] } = {};
  try { pide = await req.json(); } catch { return json({ error: "cuerpo incorrecto" }, 400); }
  const inicio = Date.now();
  let llamadas = 0;
  try {
    if (!u || !p) throw new Error("faltan los secretos de ICNEA");
    const sal = await rpc<string>("icnea_sync_sal", {});
    if (!sal) throw new Error("sin sal");
    const link = `<link><user>${esc(u)}</user><password>${esc(p)}</password></link>`;
    const vistos = new Set<string>(), ids = new Set<string>();
    const pares = (Array.isArray(pide.pares) ? pide.pares : [])
      .filter((x) => typeof x?.l === "string" && /^\d{6,10}$/.test(x.l) && esFecha(x?.e) && !vistos.has(x.l + x.e) && vistos.add(x.l + x.e)).slice(0, 80);
    await porLotes(pares, LOTE, async (x) => {
      try {
        llamadas++;
        const t = await icnea(INDICE, `<booking_request_index>${link}<dates><date_from>${x.e}</date_from><date_to>${x.e}</date_to><date_type>arrival_date</date_type><lodging_id>${x.l}</lodging_id></dates></booking_request_index>`);
        for (const m of t.matchAll(/<booking_id>\s*(\d+)\s*<\/booking_id>/gi)) ids.add(m[1]);
      } catch { /* ese piso se salta */ }
    });
    const filas: unknown[] = [];
    await porLotes([...ids].slice(0, 120), LOTE, async (id) => {
      try {
        llamadas++;
        const x = await icnea(DETALLE, `<booking_request>${link}<booking><booking_id>${id}</booking_id></booking></booking_request>`);
        if (tag(x, "ko")) return;
        filas.push({
          huella: await hmac(sal, id),
          nombre: (tag(x, "customer_name") || `${tag(x, "customer_first_name")} ${tag(x, "customer_last_name")}`).trim(),
          nif: tag(x, "customer_tax_code"), pais_nif: tag(x, "customer_tax_country"),
          direccion: tag(x, "customer_address"), cp: tag(x, "customer_zip"), municipio: tag(x, "customer_city"), pais: tag(x, "customer_country"),
        });
      } catch { /* se salta */ }
    });
    return json({ ok: true, filas, llamadas, ms: Date.now() - inicio });
  } catch (e) {
    return json({ ok: false, error: limpiar(e instanceof Error ? e.message : "error"), llamadas }, 500);
  }
});
