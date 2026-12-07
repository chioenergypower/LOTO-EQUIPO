// Núcleo de la revisión del buzón «lotoreservas». Sin conexiones: aquí solo se decide qué es cada correo.
// Las listas son las mismas que usa el flujo de correo (config/reglas.yaml), para que los dos digan lo mismo.

export const REGLAS = Object.freeze({
  remitente: "booking.com",
  mensajeCliente: ["nuevo mensaje de un cliente", "new message from a guest", "mensaje de un huésped",
    "hemos recibido este mensaje de", "we received this message from"],
  urgenteAsunto: ["your guest needs something", "tu cliente necesita algo", "reply now",
    "nueva pregunta sobre tu alojamiento", "new question about your property",
    "did not reach the guest", "no ha llegado al cliente"],
  cancelacion: ["cancelación gratuita", "cancelacion gratuita", "cancelación sin coste", "cancelar sin coste",
    "cancelar gratis", "sin cargo por cancelación", "cargo por cancelación", "anular la reserva",
    "solicitud de cancelación", "free cancellation", "cancel for free", "cancellation request", "waive the cancellation"],
  cambioFecha: ["cambio de fecha", "cambiar la fecha", "cambiar las fechas", "modificar las fechas",
    "change the dates", "change of dates", "date change"],
});

export type Correo = { id: string; asunto: string; remitente: string; recibido: string; texto: string };
export type Tipo = "cancelacion" | "cambio_fecha" | "pregunta" | "mensaje";

const plano = (s: string) => (s ?? "").toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, "");
const contiene = (texto: string, lista: readonly string[]) => { const t = plano(texto); return lista.some((x) => t.includes(plano(x))); };

/** El remitente es de Booking de verdad (el dominio exacto o un subdominio suyo, no «booking.com.estafa.net»). */
export function esDeBooking(remitente: string): boolean {
  const dominio = plano(remitente).split("@").pop() ?? "";
  return dominio === REGLAS.remitente || dominio.endsWith("." + REGLAS.remitente);
}

/** Devuelve el tipo si el correo es de un cliente de Booking y hay que apuntarlo; null si no nos toca. */
export function clasificar(c: Correo): Tipo | null {
  if (!esDeBooking(c.remitente)) return null;
  const todo = c.asunto + "\n" + c.texto;
  const deCliente = contiene(c.asunto, REGLAS.mensajeCliente), urgente = contiene(c.asunto, REGLAS.urgenteAsunto);
  const cancela = contiene(todo, REGLAS.cancelacion), cambia = contiene(todo, REGLAS.cambioFecha);
  if (!deCliente && !urgente && !cancela && !cambia) return null;
  if (cancela) return "cancelacion";
  if (cambia) return "cambio_fecha";
  return urgente ? "pregunta" : "mensaje";
}

/** Tacha lo que no debe entrar en la base: números de reserva y de tarjeta, y los enlaces (llevan identificadores). */
export function limpiar(texto: string, max = 4000): string {
  return (texto ?? "")
    .replace(/https?:\/\/\S+/gi, "[enlace]")
    .replace(/\b\d(?:[ .-]?\d){12,18}\b/g, "[número]")
    .replace(/\b\d{8,12}\b/g, "[nº reserva]")
    .replace(/[ \t]+/g, " ").replace(/\n{3,}/g, "\n\n").trim().slice(0, max);
}

/** Comparación sin pistas de tiempo. */
export function iguales(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let d = 0;
  for (let i = 0; i < a.length; i++) d |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return d === 0;
}

/** Lo único que sale en los registros y en la respuesta: recuentos. Nunca asuntos, nombres ni textos. */
export function recuento(tipos: Tipo[]): Record<string, number> {
  const r: Record<string, number> = {};
  for (const t of tipos) r[t] = (r[t] ?? 0) + 1;
  return r;
}
