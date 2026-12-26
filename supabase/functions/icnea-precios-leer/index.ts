// icnea-precios-leer · SOLO LEE precios y disponibilidad de ICNEA (availability_request). NO ESCRIBE NADA EN ICNEA.
// Hecha el 26/12/2026 a petición de Chio (primer paso de «operar los precios»: leer todo sin cambiar nada).
// Quién puede llamarla: solo la propia base, con la clave del reloj (Vault «reloj_clave»).
// Cuerpo: { pisos: { "<lodging_id>": "<apartamento>", … }, desde: "AAAA-MM-DD", hasta: "AAAA-MM-DD", lectura: <id> }
// Guarda lo leído en la base con icnea_precios_guardar (estado actual + historial de cambios).
// Secretos: ICNEA_USER, ICNEA_PASSWORD (nunca se devuelven ni se registran).

const LEER = "https://ws.icnea.net/availability_request.aspx";

const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { "content-type": "application/json; charset=utf-8" } });
const esc = (s: string) =>
  s.replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&apos;" }[c]!));
const tag = (x: string, t: string) => {
  const m = x.match(new RegExp(`<${t}>\\s*(?:<!\\[CDATA\\[([\\s\\S]*?)\\]\\]>|([^<]*?))\\s*</${t}>`, "i"));
  return m ? (m[1] ?? m[2] ?? "").trim() : "";
};
const num = (v: string) => { if (v === "") return null; const n = Number(v.replace(",", ".")); return Number.isFinite(n) ? n : null; };
const ent = (v: string) => { const n = num(v); return n === null ? null : Math.trunc(n); };
const bool = (v: string) => (v === "" ? null : /^(true|1)$/i.test(v));
const esFecha = (v: unknown): v is string => typeof v === "string" && /^\d{4}-\d{2}-\d{2}$/.test(v);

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
  if (!r.ok) throw new Error(`base ${nombre}: ${r.status} ${t.slice(0, 160)}`);
  return (t ? JSON.parse(t) : null) as T;
}

type Fila = {
  dia: string; room_id: string; disponibles: number | null; rate_id: string; rate_label: string; personas: number | null;
  precio: number | null; descuento: number | null; estancia_minima: number | null; cerrado_llegada: boolean | null;
  cerrado_salida: boolean | null; no_reembolsable: boolean | null;
};

function leerFilas(x: string): Fila[] {
  const out: Fila[] = [];
  for (const d of x.matchAll(/<date>([\s\S]*?)<\/date>/gi)) {
    const dia = tag(d[1], "day").slice(0, 10);
    if (!esFecha(dia)) continue;
    for (const r of d[1].matchAll(/<room>([\s\S]*?)<\/room>/gi)) {
      const sinUnidades = r[1].replace(/<room_units>[\s\S]*?<\/room_units>/gi, "").replace(/<rates>[\s\S]*?<\/rates>/gi, "");
      const room_id = tag(sinUnidades, "room_id"), disponibles = ent(tag(sinUnidades, "availability"));
      const rates = [...r[1].matchAll(/<rate>([\s\S]*?)<\/rate>/gi)];
      if (!rates.length) out.push({ dia, room_id, disponibles, rate_id: "", rate_label: "", personas: null, precio: null, descuento: null,
        estancia_minima: null, cerrado_llegada: null, cerrado_salida: null, no_reembolsable: null });
      for (const t of rates) {
        out.push({
          dia, room_id, disponibles, rate_id: tag(t[1], "rate_id"), rate_label: tag(t[1], "rate_label"), personas: ent(tag(t[1], "people")),
          precio: num(tag(t[1], "price")), descuento: num(tag(t[1], "discount")), estancia_minima: ent(tag(t[1], "minimum_stay")),
          cerrado_llegada: bool(tag(t[1], "closed_to_arrival")), cerrado_salida: bool(tag(t[1], "closed_to_departure")),
          no_reembolsable: bool(tag(t[1], "non_refundable")),
        });
      }
    }
  }
  return out;
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "método no permitido" }, 405);
  const relojClave = req.headers.get("x-reloj-clave") ?? "";
  let permitido = false;
  try { permitido = relojClave.length >= 20 && (await rpc<boolean>("reloj_ok", { p_clave: relojClave })) === true; } catch { permitido = false; }
  if (!permitido) return json({ error: "sin permiso" }, 403);

  const u = (Deno.env.get("ICNEA_USER") ?? "").trim(), p = (Deno.env.get("ICNEA_PASSWORD") ?? "").trim();
  const limpiar = (t: string) => (u ? t.split(u).join("***") : t).split(p || "\u0000").join("***");
  let pide: { pisos?: Record<string, string>; desde?: string; hasta?: string; lectura?: number } = {};
  try { pide = await req.json(); } catch { return json({ error: "cuerpo incorrecto" }, 400); }
  const pisos = pide.pisos ?? {};
  if (!u || !p) return json({ error: "faltan los secretos de ICNEA" }, 500);
  if (!esFecha(pide.desde) || !esFecha(pide.hasta) || pide.hasta < pide.desde || typeof pide.lectura !== "number")
    return json({ error: "faltan datos: pisos, desde, hasta, lectura" }, 400);
  const ids = Object.keys(pisos).filter((k) => /^\d{5,10}$/.test(k));
  if (!ids.length || ids.length > 60) return json({ error: "lista de pisos vacía o demasiado larga" }, 400);
  const link = `<link><user>${esc(u)}</user><password>${esc(p)}</password></link>`;

  const resumen: Record<string, unknown>[] = [];
  const uno = async (lodging: string) => {
    const apartamento = pisos[lodging];
    const t0 = Date.now();
    try {
      const corte = new AbortController();
      const reloj = setTimeout(() => corte.abort(), 40_000);
      let x = "";
      try {
        const r = await fetch(LEER, { method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" }, signal: corte.signal,
          body: `<availability_request>${link}<lodging><lodging_id>${esc(lodging)}</lodging_id><date_from>${pide.desde}</date_from><date_to>${pide.hasta}</date_to></lodging></availability_request>` });
        x = await r.text();
      } finally { clearTimeout(reloj); }
      const ko = tag(x, "ko");
      if (ko) throw new Error("ICNEA: " + limpiar(ko).slice(0, 120));
      const moneda = tag(x, "currency");
      const filas = leerFilas(x);
      const g = await rpc<{ filas: number; cambios: number; dias: number }>("icnea_precios_guardar",
        { p_lectura: pide.lectura, p_apartamento: apartamento, p_moneda: moneda, p_filas: filas });
      resumen.push({ apartamento, ok: true, moneda, ...g, ms: Date.now() - t0 });
    } catch (e) {
      resumen.push({ apartamento, ok: false, error: limpiar(e instanceof Error ? e.message : "error").slice(0, 160), ms: Date.now() - t0 });
    }
  };
  // De 4 en 4, para no cargar a ICNEA
  for (let i = 0; i < ids.length; i += 4) await Promise.all(ids.slice(i, i + 4).map(uno));
  return json({ ok: resumen.every((r) => r.ok), lectura: pide.lectura, pisos: resumen });
});
