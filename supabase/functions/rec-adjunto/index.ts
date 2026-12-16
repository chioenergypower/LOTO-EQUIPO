// rec-adjunto · Fotos y PDF que recepción manda desde el chat de su app (botón 📎). Chio 16/12 (R-16.12-PARTES-MANTENIMIENTO-2-FOTOS-OBLIGATORIAS
// y R-16.12-CHAT-RECEPCION-CLAUDE-HABLA-CON-CLIENTE).
// Comprueba el enlace personal (solo recepción), guarda el archivo en el bucket PRIVADO «recepcion-adjuntos» y deja una tarea
// para Claude en rec_notas con el texto y un enlace firmado (30 días). Si llegan varios archivos juntos, van a la misma tarea.
// No guarda nada en el repositorio ni en los registros; el enlace solo vive en la base.

const SB = Deno.env.get("SUPABASE_URL")!;
const SR = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const BUCKET = "recepcion-adjuntos";
const MAX = 10 * 1024 * 1024;
const TIPOS: Record<string, string> = { "image/jpeg": "jpg", "image/png": "png", "image/webp": "webp", "image/heic": "heic", "image/heif": "heif", "application/pdf": "pdf" };

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "content-type, apikey, authorization",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (d: unknown, s = 200) => new Response(JSON.stringify(d), { status: s, headers: { ...cors, "content-type": "application/json" } });
const cab = { apikey: SR, Authorization: `Bearer ${SR}` };

async function rest(path: string, init: RequestInit = {}) {
  const r = await fetch(`${SB}/rest/v1/${path}`, { ...init, headers: { ...cab, "Content-Type": "application/json", ...(init.headers ?? {}) } });
  const t = await r.text();
  if (!r.ok) throw new Error(t.slice(0, 200));
  return t ? JSON.parse(t) : null;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "metodo" }, 405);
  try {
    const b = await req.json();
    const k = String(b.k ?? "");
    if (!k) return json({ error: "faltan_datos" }, 400);
    const yo = (await rest(`equipo?select=id,nombre,rol,activo&clave=eq.${encodeURIComponent(k)}&limit=1`))?.[0];
    if (!yo || !yo.activo || yo.rol !== "recepcion") return json({ error: "enlace_no_valido" }, 403);

    let datos = String(b.datos ?? "");
    let tipo = String(b.tipo ?? "").toLowerCase();
    const m = datos.match(/^data:([\w/+.-]+);base64,/);
    if (m) { tipo = tipo || m[1].toLowerCase(); datos = datos.slice(m[0].length); }
    if (!TIPOS[tipo]) return json({ error: "tipo_no_valido" }, 400);
    let bytes: Uint8Array;
    try { bytes = Uint8Array.from(atob(datos), (c) => c.charCodeAt(0)); } catch { return json({ error: "archivo_no_valido" }, 400); }
    if (!bytes.length) return json({ error: "archivo_vacio" }, 400);
    if (bytes.length > MAX) return json({ error: "archivo_muy_grande" }, 400);

    const ahora = new Date();
    const dia = ahora.toLocaleDateString("sv-SE", { timeZone: "Europe/Madrid" });
    const limpio = String(b.nombre ?? "archivo").normalize("NFD").replace(/[^\w.-]+/g, "_").replace(/_+/g, "_").slice(-60) || "archivo";
    const ruta = `${dia}/${yo.id}-${ahora.getTime()}-${crypto.randomUUID().slice(0, 8)}-${limpio.replace(/\.[^.]*$/, "")}.${TIPOS[tipo]}`;
    const sube = await fetch(`${SB}/storage/v1/object/${BUCKET}/${ruta}`, { method: "POST", headers: { ...cab, "Content-Type": tipo, "x-upsert": "false" }, body: new Blob([bytes as BlobPart], { type: tipo }) });
    if (!sube.ok) return json({ error: "no_se_pudo_guardar", detalle: (await sube.text()).slice(0, 120) }, 500);
    const firma = await fetch(`${SB}/storage/v1/object/sign/${BUCKET}/${ruta}`, { method: "POST", headers: { ...cab, "Content-Type": "application/json" }, body: JSON.stringify({ expiresIn: 2592000 }) });
    const fj = await firma.json().catch(() => ({}));
    const url = fj?.signedURL ? `${SB}/storage/v1${fj.signedURL}` : null;

    const que = tipo === "application/pdf" ? "📄 PDF" : "📷 Foto";
    const linea = `${que} «${String(b.nombre ?? limpio).slice(0, 80)}»: ${url ?? "(guardado en Storage › " + BUCKET + " › " + ruta + ")"}`;
    const texto = String(b.texto ?? "").trim().slice(0, 2000);
    const ap = String(b.apartamento ?? "").trim() || null;

    // Varios archivos enviados juntos → la misma tarea (la app manda el nº de la primera).
    const notaId = Number(b.nota) || 0;
    if (notaId) {
      const n = (await rest(`rec_notas?select=id,texto,de&id=eq.${notaId}&limit=1`))?.[0];
      if (n && n.de === yo.nombre) {
        await rest(`rec_notas?id=eq.${notaId}`, { method: "PATCH", body: JSON.stringify({ texto: `${n.texto}\n${linea}` }) });
        return json({ ok: true, nota: notaId, url: !!url });
      }
    }
    const r = await rest("rec_notas", {
      method: "POST",
      headers: { Prefer: "return=representation" },
      body: JSON.stringify({
        de: yo.nombre, para: "Claude", apartamento: ap, importante: true, tipo: "adjunto",
        texto: `📎 ${yo.nombre} manda desde el chat de recepción${texto ? ": «" + texto + "»" : " (sin texto)"}\n${linea}\nMíralo, resuelve lo que pida (si son fotos de un parte, añádelas al parte con parte_foto) y escribe en «respuesta» qué has hecho.`,
      }),
    });
    return json({ ok: true, nota: r?.[0]?.id ?? null, url: !!url });
  } catch (e) {
    return json({ error: String((e as Error).message ?? e).slice(0, 200) }, 500);
  }
});
