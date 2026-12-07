// correo-reservas · Buzón lotoreservas → Claude recepción (Chio 07/12/2026, sql/51).
// SOLO LECTURA (permiso Mail.Read): no borra, no mueve y no contesta ningún correo.
// Cada pasada (reloj de la base, cada 5 min): lee lo que ha entrado desde el último correo guardado y, por cada correo
// nuevo, lo guarda ENTERO en privado.correo_mensajes y deja una nota para Claude (public.correo_reservas_guardar).
// Primera pasada: guarda lo de los últimos 3 días sin una nota por correo (salvo mensajes de clientes de Booking de
// las últimas 24 h) para no inundar a Claude.
// Conexión: en Vault «ms_refresh_lotoreservas» (sql/56; la guarda sola herramientas/conectar-lotoreservas-supabase.ps1);
// si no, el secreto de funciones MS_REFRESH_TOKEN_LOTORESERVAS.
// Quién puede llamarla: solo la base, con la clave del reloj (cabecera x-reloj-clave).
// En los registros solo salen recuentos: nunca asuntos, nombres ni textos.
import { clasificar, esDeBooking, type Correo } from "./nucleo.ts";

const CLIENT_ID = "da21821f-6795-4ad5-b9b9-1461f7353acb"; // app «Loto Group Correo» (no es secreto)
const AUTH = "https://login.microsoftonline.com/consumers/oauth2/v2.0/token";
const GRAPH = "https://graph.microsoft.com/v1.0";
const MAX_PAGINAS = 6;
const json = (cuerpo: unknown, status = 200) =>
  new Response(JSON.stringify(cuerpo), { status, headers: { "content-type": "application/json; charset=utf-8" } });

const BASE = Deno.env.get("SUPABASE_URL") ?? "";
const LLAVE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
async function rpc(nombre: string, datos: Record<string, unknown> = {}): Promise<any> {
  const r = await fetch(`${BASE}/rest/v1/rpc/${nombre}`, {
    method: "POST", body: JSON.stringify(datos),
    headers: { "content-type": "application/json", apikey: LLAVE, authorization: `Bearer ${LLAVE}` },
  });
  if (!r.ok) throw new Error(`base:${nombre}:${r.status}`);
  return r.status === 204 ? null : await r.json();
}

// La conexión vive en la caja fuerte de la base (Vault «ms_refresh_lotoreservas», sql/56: la guarda sola la ventana de
// conexión, sin pegar nada). Si no está, se usa el secreto de funciones de antes.
async function secreto(): Promise<{ rt: string; deVault: boolean }> {
  try {
    const v = await rpc("correo_token_leer");
    if (typeof v === "string" && v.trim().length >= 100) return { rt: v.trim(), deVault: true };
  } catch { /* sigue con el secreto de funciones */ }
  const crudo = Deno.env.get("MS_REFRESH_TOKEN_LOTORESERVAS") ?? "";
  return { rt: crudo.trim().replace(/^MS_REFRESH_TOKEN_LOTORESERVAS\s*=\s*/i, "").replace(/^["']|["']$/g, "").replace(/\s+/g, ""), deVault: false };
}

let permiso: { t: string; hasta: number } | null = null;
async function tokenCorreo(): Promise<string> {
  if (permiso && permiso.hasta > Date.now()) return permiso.t;
  const { rt, deVault } = await secreto();
  if (!rt) throw new Error("falta la conexión del buzón (ventana de conectar lotoreservas)");
  const r = await fetch(AUTH, {
    method: "POST", headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "refresh_token", client_id: CLIENT_ID, refresh_token: rt, scope: "offline_access Mail.Read" }),
  });
  const j = await r.json().catch(() => ({}));
  if (!r.ok || !j.access_token) {
    const codigo = String(j.error_description ?? "").match(/AADSTS\d+/)?.[0] ?? j.error ?? r.status;
    throw new Error(`token:${codigo}`);
  }
  // Microsoft da a veces una conexión nueva: se guarda para que la de la caja fuerte no caduque nunca.
  if (deVault && typeof j.refresh_token === "string" && j.refresh_token !== rt) {
    try { await rpc("correo_token_renovar", { p_token: j.refresh_token }); } catch { /* la próxima vez */ }
  }
  permiso = { t: j.access_token, hasta: Date.now() + (Number(j.expires_in ?? 3600) - 120) * 1000 };
  return permiso.t;
}

async function graph(token: string, ruta: string): Promise<{ status: number; datos: any }> {
  const r = await fetch(ruta.startsWith("http") ? ruta : GRAPH + ruta, {
    headers: { authorization: `Bearer ${token}`, Prefer: 'IdType="ImmutableId", outlook.body-content-type="text"' },
  });
  return { status: r.status, datos: await r.json().catch(() => null) };
}

const dominio = (remitente: string) => (remitente ?? "").toLowerCase().split("@").pop() ?? "";
const de = (remitente: string, d: string) => { const x = dominio(remitente); return x === d || x.endsWith("." + d); };

export function categoria(c: Correo): string {
  if (esDeBooking(c.remitente)) return clasificar(c) ? "booking_cliente" : "booking_aviso";
  if (de(c.remitente, "icnea.net") || de(c.remitente, "icnea.com") || /icnea/i.test(dominio(c.remitente))) return "icnea";
  if (/airbnb\./i.test(dominio(c.remitente))) return "airbnb";
  if (/interhome\./i.test(dominio(c.remitente))) return "interhome";
  return "otros";
}

// El enlace útil (conversación / reserva) y el texto sin enlaces de seguimiento ni números de tarjeta.
export function enlaceUtil(texto: string): string | null {
  const enlaces = (texto ?? "").match(/https?:\/\/[^\s<>")\]]+/gi) ?? [];
  return enlaces.find((u) => /admin\.booking\.com|extranet|\/hosting\/|messag|conversation|icnea/i.test(u)) ?? null;
}
export function limpiarTexto(texto: string, max = 6000): string {
  return (texto ?? "")
    .replace(/https?:\/\/\S+/gi, "[enlace]")
    .replace(/\b\d(?:[ .-]?\d){12,18}\b/g, "[número tachado]")   // tarjetas
    .replace(/[ \t]+/g, " ").replace(/\n{3,}/g, "\n\n").trim().slice(0, max);
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "método no permitido" }, 405);
  try {
    if ((await rpc("reloj_ok", { p_clave: req.headers.get("x-reloj-clave") ?? "" })) !== true) return json({ error: "sin permiso" }, 403);
  } catch { return json({ error: "sin permiso" }, 403); }

  const res = { ok: true, primera: false, leidos: 0, nuevos: 0, notas: 0, por_categoria: {} as Record<string, number>, fallos: 0 };
  try {
    const estado = await rpc("correo_reservas_estado");
    res.primera = !estado?.guardados;
    const desdeMs = res.primera ? Date.now() - 3 * 86_400_000
      : Math.min(Date.now() - 3_600_000, new Date(estado.ultimo).getTime() - 3_600_000);
    const desde = new Date(desdeMs).toISOString();
    const token = await tokenCorreo();
    let url: string | undefined = `/me/mailFolders/inbox/messages?$filter=receivedDateTime ge ${desde}` +
      "&$orderby=receivedDateTime desc&$top=50&$select=id,subject,from,receivedDateTime,body";
    for (let pagina = 0; url && pagina < MAX_PAGINAS; pagina++) {
      const r = await graph(token, url);
      if (r.status !== 200) throw new Error(`buzon:${r.status}`);
      for (const m of r.datos?.value ?? []) {
        res.leidos++;
        const c: Correo = { id: m.id, asunto: m.subject ?? "", remitente: m.from?.emailAddress?.address ?? "",
          recibido: m.receivedDateTime, texto: m.body?.content ?? "" };
        const cat = categoria(c);
        const reciente = Date.now() - new Date(c.recibido).getTime() < 86_400_000;
        const sinNota = res.primera && !(cat === "booking_cliente" && reciente);
        try {
          const g = await rpc("correo_reservas_guardar", { p: {
            ref: c.id, asunto: c.asunto, texto: limpiarTexto(c.texto), remitente: c.remitente, recibido: c.recibido,
            categoria: cat, enlace: enlaceUtil(c.texto), primera: sinNota } });
          if (g?.nuevo) {
            res.nuevos++; if (!sinNota) res.notas++;
            res.por_categoria[cat] = (res.por_categoria[cat] ?? 0) + 1;
          }
        } catch { res.fallos++; }
      }
      url = r.datos?.["@odata.nextLink"];
    }
  } catch (e) {
    const paso = e instanceof Error ? e.message.split(":").slice(0, 2).join(":") : "error";
    console.error("correo-reservas fallo", paso);
    return json({ ...res, ok: false, paso }, 500);
  }
  console.log("correo-reservas", JSON.stringify(res));
  return json(res, res.fallos ? 207 : 200);
});
