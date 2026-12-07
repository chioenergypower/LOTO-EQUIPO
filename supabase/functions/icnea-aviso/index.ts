// icnea-aviso · «Timbre» de ICNEA (Chio 07/12/2026, sql/54).
// ICNEA (booking_notification) llama aquí cada vez que entra, cambia o se cancela una reserva.
// No se fía del contenido: solo saca los números de reserva (cifras) y el tipo de aviso, y llama a
// public.icnea_aviso_recibido, que lo apunta en privado.icnea_avisos y lanza la sincronización (máx. 1 por minuto).
// Sin clave a propósito (ICNEA no puede mandar la nuestra): lo peor que puede pasar es adelantar una sincronización.
// En los registros solo salen recuentos: nunca nombres ni textos.
const BASE = Deno.env.get("SUPABASE_URL") ?? "";
const LLAVE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";

export function leerAviso(cuerpo: string): { reservas: string[]; tipo: string | null } {
  const t = (cuerpo ?? "").slice(0, 50_000);
  const ids = new Set<string>();
  // XML: <booking_id>123</booking_id> · JSON / formulario: "booking_id": 123 · booking_id=123
  for (const m of t.matchAll(/booking_?id["'\s]*(?:>|:|=)\s*["']?(\d{3,9})/gi)) ids.add(m[1]);
  const tipo = t.match(/<(?:action|type|event|notification_type)>\s*([a-z_ ]{2,30})\s*</i)?.[1]
    ?? t.match(/["'](?:action|type|event|notification_type)["']\s*:\s*["']([a-z_ ]{2,30})["']/i)?.[1]
    ?? t.match(/(?:^|&)(?:action|type|event)=([a-z_]{2,30})/i)?.[1] ?? null;
  return { reservas: [...ids].slice(0, 20), tipo: tipo ? tipo.trim().toLowerCase() : null };
}

Deno.serve(async (req) => {
  // ICNEA o cualquiera que compruebe la dirección con GET: contestamos que está viva
  if (req.method === "GET" || req.method === "HEAD") return new Response("OK", { status: 200 });
  if (req.method !== "POST") return new Response("método no permitido", { status: 405 });
  let cuerpo = "";
  try { cuerpo = await req.text(); } catch { /* cuerpo vacío: vale igual como timbre */ }
  const url = new URL(req.url);
  const aviso = leerAviso(cuerpo + "&" + url.searchParams.toString());
  try {
    const r = await fetch(`${BASE}/rest/v1/rpc/icnea_aviso_recibido`, {
      method: "POST", body: JSON.stringify({ p: aviso }),
      headers: { "content-type": "application/json", apikey: LLAVE, authorization: `Bearer ${LLAVE}` },
    });
    const j = await r.json().catch(() => null);
    console.log("icnea-aviso", JSON.stringify({ reservas: aviso.reservas.length, tipo: aviso.tipo, lanzado: j?.lanzado ?? null }));
  } catch {
    console.error("icnea-aviso: la base no contesta");
  }
  // Siempre «OK» para que ICNEA no reintente en bucle; si algo falla, el reloj de cada 3 min lo recoge igual.
  return new Response("OK", { status: 200, headers: { "content-type": "text/plain; charset=utf-8" } });
});
