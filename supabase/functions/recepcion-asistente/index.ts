// Asistente de recepción (burbuja de la app de Sete y Santi).
// Comprueba el enlace personal, consulta la base del equipo y responde con Claude.
// v31 (25/12, Chio · R-24.12-OTRO-NUMERO-VERIFICAR-ANTES-DE-ENVIAR): cliente desde otro número → comprobar nombre completo + piso
//   (o captura de la reserva) antes de dar nada de la llegada.
// Necesita el secreto ANTHROPIC_API_KEY (lo pega Chio en Supabase → Edge Functions → Secrets).
// v30 (16/12, Chio · R-16.12-CHAT-RECEPCION-CLAUDE-HABLA-CON-CLIENTE y R-16.12-NOMBRE-CLIENTE-SIEMPRE-EN-ICNEA):
//   nada de «Claude lo envía en 1-2 minutos»: se dice el plazo real de su revisión; herramienta encargar_a_claude para
//   «encárgate de esta reserva / ofrécele / habla con el cliente»; si no hay tarea creada, no se promete; nombre + piso +
//   fechas siempre (reservas_piso trae el nombre); crear_parte queda PENDIENTE DE FOTOS (hacen falta 2).
// v29 (10/12): historial_cliente ya no enseña notas que no son de recepción (R-10.12-SANTI-SOLO-RECEPCION).
// v28 (06/12): parte_nieve_carretera trae además los avisos OFICIALES de la DGT (A-395 y accesos a la sierra): cadenas, cortes, nivel de nevada.
// v27 (06/12, noche): buscar_reserva → en qué piso está un cliente (alojado, llega hoy o reserva futura), por su nombre.
// v26 (06/12, noche): llegadas_hoy → cuántos clientes quedan hoy por llegar y cuántos han entrado ya.
// v25 (06/12, tarde): respuestas directas y por piso, sin nombrar a Chio ni la fecha de las reglas; contesta solo lo que se
//   pregunta; parte de nieve leído de la fuente de datos de la estación; idioma del cliente en la reserva; no se ofrecen ni se
//   informa de Emilio, Belén, Pablo y Pedro; una noche suelta solo si quedó colgada entre dos reservas; agenda; las dudas
//   se dejan para Claude (nada para Chio dentro de la app).
// 🔴 Nunca devuelve códigos de cajetín, IBAN ni datos de propietarios.
// v15 (27/11): historial_cliente → lo hablado por recepción (Claude) con cada cliente.
// v16 (27/11 12:12): regla maestra de horarios (entrada antes / salida tarde: se confirma el DÍA ANTES) y plazas reales.
// v20 (06/12): busca por palabras, sin tildes ni plurales, en TODO lo enseñado (respuestas de Chio, Chuleta de
//   Recepción, procedimientos y reglas); estado de pisos y disponibilidad sin recortes ni códigos; reservas de un
//   piso por fechas; hora real de la última lectura de ICNEA; desplegada como «…-prueba» no escribe nada (ensayo).
// v21 (06/12): reglas de Chio del 06/12 (pisos de Loto primero, llave, cancelaciones, ampliar noche); cierra reservas
//   paso a paso, mira las reservas cerradas en la app, avisa del pago y deja mensajes para clientes.
// v22 (06/12, tarde): llave (tabla definitiva desde las 21:00, mensaje directo, preguntar si la llave está puesta por
//   dentro, avisos a Yudi), noche extra de Booking siempre aparte, pago en 72 h + 8 h y comprobante.
// v23 (06/12, noche): llave → texto fijo, pago en efectivo/Bizum y «¿Quiere que avise al compañero?»; todos los pisos
//   los lleva el programa; cancelación sola 8 h después del último aviso; «Loto» también es un piso.
// v24 (06/12, tarde): la regla de la llave ya no va escrita aquí: se lee de la base (ficha 112 de bot_conocimiento),
//   así una corrección de Chio se aplica cambiando la ficha, sin volver a desplegar. Llave puesta por dentro: se avisa
//   a Chio, Yudi y recepción y se busca otro apartamento para pasar la noche.

const SB = Deno.env.get("SUPABASE_URL")!;
const SR = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const AK = Deno.env.get("ANTHROPIC_API_KEY");
const MODEL = Deno.env.get("RECEPCION_MODELO") ?? "claude-sonnet-5-5";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "content-type, apikey, authorization",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (d: unknown, s = 200) => new Response(JSON.stringify(d), { status: s, headers: { ...cors, "content-type": "application/json" } });

async function rest(path: string, init: RequestInit = {}) {
  const r = await fetch(`${SB}/rest/v1/${path}`, {
    ...init,
    headers: { apikey: SR, Authorization: `Bearer ${SR}`, "Content-Type": "application/json", ...(init.headers ?? {}) },
  });
  const t = await r.text();
  if (!r.ok) throw new Error(t.slice(0, 300));
  return t ? JSON.parse(t) : null;
}
const rpc = (fn: string, args: Record<string, unknown>) => rest(`rpc/${fn}`, { method: "POST", body: JSON.stringify(args) });
const enc = encodeURIComponent;
// Plazo real en el que Claude (recepción) mira las tareas: revisa cada 15 min de día y cada hora de noche.
function plazoClaude(): string {
  const h = Number(new Date().toLocaleString("en-GB", { timeZone: "Europe/Madrid", hour: "2-digit", hour12: false }));
  return h >= 8 && h < 23 ? "en su próxima revisión (como mucho unos 15 minutos)" : "en su próxima revisión (de noche mira cada hora: como mucho 1 hora)";
}
const hoyISO = () => new Date().toLocaleDateString("sv-SE", { timeZone: "Europe/Madrid" });
const masDias = (iso: string, n: number) => new Date(new Date(iso + "T12:00:00Z").getTime() + n * 86400000).toISOString().slice(0, 10);

const FICHA_COLS = "id,nombre_icnea,categoria,plazas_junta,capacidad_icnea,plazas_reales,plazas_reales_nota,dormitorios,banos,altillo,camas,camas_matrimonio,camas_individuales,sofas_cama,literas,ascensor,parada_telesilla,enlace_fotos,tostadora,microondas,horno,lavadora,secadora,lavavajillas,cafetera,vitro_induccion,tv,calefaccion,terraza,guardaesquis,cuna,trona,mascotas,equipamiento_otros,notas,pendiente,m2,plancha,secador,wifi,wifi_datos,parking_icnea";

// ───────────── Todo lo que Chio ha enseñado, buscado por palabras ─────────────
// Sin tildes, sin mayúsculas y por la raíz de cada palabra («cancelar», «cancelación» y «cancelaciones» valen igual).
const norm = (s: unknown) => String(s ?? "").toLowerCase().replace(/ñ/g, "\u0001").normalize("NFD").replace(/\p{Mn}/gu, "").replace(/\u0001/g, "ñ");
const VACIAS = new Set(("que como cuando donde cual cuales quien quienes para por con sin una uno unos unas los las del desde hasta entre sobre " +
  "este esta esto estos estas ese esa eso hay tiene tienen puede pueden puedo hacer hago hace hacemos debo debe son estan estoy " +
  "algo mas muy pero porque tambien nos les sus mis ella ellos quiere quieren dice dicen pide piden pasa").split(" "));
function raices(t: string): string[] {
  const out = new Set<string>();
  for (const w of norm(t).split(/[^a-z0-9ñ]+/)) {
    if (w.length < 3 || VACIAS.has(w)) continue;
    let r = w;
    if (r.length >= 5 && r.endsWith("s")) r = r.slice(0, -1);
    if (r.length >= 5 && /[aeiou]$/.test(r)) r = r.slice(0, -1);
    out.add(r.slice(0, 6));
  }
  return [...out].slice(0, 8);
}

type Ficha = { titulo: string; fuente: string; fecha: string; texto: string; nt: string; nc: string };
let SABER: { t: number; f: Ficha[] } | null = null;

function trocear(t: unknown): string[] {
  const s = String(t ?? "");
  if (s.length <= 2600) return [s];
  const partes: string[] = [];
  let act = "";
  for (const p of s.split(/\n(?=#{1,3} |\s*\n)/)) {
    if (act && act.length + p.length > 2200) { partes.push(act); act = p; } else act += (act ? "\n" : "") + p;
  }
  if (act) partes.push(act);
  return partes.flatMap((p) => (p.length > 3000 ? p.match(/[\s\S]{1,2600}/g) ?? [p] : [p]));
}

async function saber(): Promise<Ficha[]> {
  if (SABER && Date.now() - SABER.t < 300000) return SABER.f;
  const [con, doc] = await Promise.all([
    rest("bot_conocimiento?select=tema,pregunta_tipo,respuesta_buena,apartamento,temporada,origen,actualizado&limit=3000"),
    rest("bot_documentos?select=ruta,titulo,tipo,contenido,actualizado&limit=3000"),
  ]);
  const f: Ficha[] = [];
  for (const c of con ?? []) {
    const titulo = `${c.tema}${c.apartamento ? " · " + c.apartamento : ""}`;
    const texto = `${c.pregunta_tipo ? "Situación: " + c.pregunta_tipo + "\n" : ""}${c.respuesta_buena ?? ""}${c.temporada ? "\n(Temporada: " + c.temporada + ")" : ""}`;
    f.push({ titulo, fuente: "Regla validada", fecha: String(c.actualizado ?? "").slice(0, 10), texto, nt: norm(titulo + " " + (c.pregunta_tipo ?? "")), nc: norm(texto) });
  }
  for (const d of doc ?? []) {
    const chuleta = d.tipo === "chuleta";
    for (const tx of chuleta ? [String(d.contenido ?? "")] : trocear(d.contenido)) {
      f.push({
        titulo: d.titulo || d.ruta,
        fuente: chuleta ? "Chuleta de Recepción" : `Documento · ${String(d.ruta).split("/").pop()}`,
        fecha: String(d.actualizado ?? "").slice(0, 10),
        texto: tx,
        nt: norm((d.titulo ?? "") + " " + (chuleta ? tx.split("\n")[0] : "")),
        nc: norm(tx),
      });
    }
  }
  SABER = { t: Date.now(), f };
  return f;
}

function recorta(x: Ficha, rs: string[]): string {
  if (x.texto.length <= 1800) return x.texto;
  let p = -1;
  for (const r of rs) { const i = x.nc.indexOf(r); if (i >= 0 && (p < 0 || i < p)) p = i; }
  const a = Math.max(0, (p < 0 ? 0 : p) - 500);
  return (a > 0 ? "…" : "") + x.texto.slice(a, a + 1800) + (a + 1800 < x.texto.length ? "…" : "");
}

// Reglas del proyecto que NO son cosa de recepción (dinero de propietarios, impuestos, cosas técnicas).
const NO_RECEPCION = /IVA|LIQUIDACI|CONTRATO|ASESOR|CARPETA|PORTAL|LAVANDY|HOLDED|BANCO|DINERO|NO-COBRA|HORAS-EXCEDIDAS|PROMPT|API|GUARDI|CHOQUES|RESUMEN|PEDIDO-APP|AESIA|RGPD|TARJETAS|INDICE|RENDIMIENTO|CORREO-CUMBRES|FACTURAS-PISOS/i;

async function buscarReglas(rs: string[]): Promise<string[]> {
  const vistas = new Set<string>();
  for (const r of rs.slice(0, 3)) { // llegan ordenadas: primero las palabras más raras, que son las que más dicen
    // «_» vale por cualquier letra: así «cancelacion» encuentra «cancelación».
    const out = await rpc("rec_reglas_buscar", { p_texto: r.replace(/[aeiou]/g, "_") }).catch(() => []);
    for (const t of out ?? []) vistas.add(String(t));
  }
  return [...vistas]
    .filter((t) => !NO_RECEPCION.test(t.slice(0, 160)))
    .map((t) => ({ t, n: rs.filter((r) => norm(t).includes(r)).length }))
    .filter((x) => x.n > 0)
    .sort((a, b) => b.n - a.n)
    .slice(0, 3)
    .map((x) => x.t);
}

async function buscarSaber(texto: string, apartamento?: string) {
  const rs = raices(texto);
  if (!rs.length) return { resultados: [], aviso: "Dame 2-5 palabras clave de la situación." };
  const f = await saber();
  const N = f.length;
  const peso = rs.map((r) => Math.log(1 + N / (1 + f.reduce((n, x) => n + (x.nt.includes(r) || x.nc.includes(r) ? 1 : 0), 0))));
  const ap = apartamento ? norm(apartamento).trim() : "";
  const top = f
    .map((x) => {
      let s = 0, hit = 0;
      rs.forEach((r, i) => {
        if (x.nt.includes(r)) { s += 3 * peso[i]; hit++; } else if (x.nc.includes(r)) { s += peso[i]; hit++; }
      });
      if (!hit) return null;
      s *= hit / rs.length; // cuantas más palabras de la pregunta cubre, mejor
      if (ap && (x.nt.includes(ap) || x.nc.includes(ap))) s *= 1.5;
      return { x, s };
    })
    .filter((v): v is { x: Ficha; s: number } => v !== null)
    .sort((a, b) => b.s - a.s)
    .slice(0, 6);
  const reglas = await buscarReglas(rs.map((r, i) => ({ r, p: peso[i] })).sort((a, b) => b.p - a.p).map((v) => v.r));
  return {
    resultados: top.map(({ x }) => ({ titulo: x.titulo, fuente: x.fuente, fecha: x.fecha, texto: recorta(x, rs) })),
    reglas_del_proyecto: reglas,
    aviso: top.length || reglas.length
      ? "Responde con lo que pone aquí, SIN decir de quién es la regla ni de qué fecha. Si dos cosas chocan, manda la de fecha más nueva y los avisos «REGLA MÁS NUEVA QUE MANDA»."
      : "No hay nada guardado con esas palabras: prueba con otras (sinónimos) antes de decir que no está.",
  };
}

// Fuera las coletillas «(Chio 06/12)», «(según Chio…)» de los textos guardados: el asistente no las ve ni las repite.
const sinFirma = (t: string) => t.replace(/\s*\((?:seg[uú]n |regla de |dicho por |lo dijo )?Chio[^)]{0,60}\)/gi, "").replace(/\s*\[(?:seg[uú]n )?Chio[^\]]{0,60}\]/gi, "");
const NO_RESERVAR = new Set(["Emilio", "Belén", "Pablo", "Pedro"]); // pisos de fuera: ni reservas ni información a clientes
const nochesEntre = (a: string, b: string) => Math.round((Date.parse(b + "T00:00:00Z") - Date.parse(a + "T00:00:00Z")) / 86400000);

// Quita lo que el asistente no debe ver ni repetir (códigos) y lo vacío, para que nada se corte por tamaño.
function limpio(o: any, quita: Set<string>): any {
  if (Array.isArray(o)) return o.map((v) => limpio(v, quita));
  if (o && typeof o === "object") {
    const r: any = {};
    for (const [k, v] of Object.entries(o)) {
      if (quita.has(k) || v == null || v === "" || v === false || (Array.isArray(v) && !v.length)) continue;
      r[k] = limpio(v, quita);
    }
    return r;
  }
  return o;
}
const QUITA_PANEL = new Set(["codigo", "cajetin", "instrucciones", "wifi", "portal"]);
const QUITA_DISPO = new Set(["enlace_fotos"]);

// Hora de la última lectura buena de ICNEA (la sincronización corre sola cada 3 minutos).
async function frescura() {
  let ts: string | null = null;
  try { ts = await rpc("rec_ultima_sync", {}); } catch { ts = null; }
  if (!ts) return { lectura_icnea: "ICNEA se lee sola cada 3 minutos; no tengo la hora exacta de la última lectura (no digas minutos)." };
  const min = Math.max(0, Math.round((Date.now() - new Date(ts).getTime()) / 60000));
  return { datos_icnea_hace_minutos: min, aviso_datos: min > 20 ? "Datos de ICNEA antiguos: di que lo confirme en el calendario de ICNEA antes de dar el piso." : "Datos de ICNEA recientes." };
}

// La regla de la llave vive en la base (ficha 112 de bot_conocimiento). Se relee cada 5 minutos.
let LLAVE: { t: number; x: string } | null = null;
async function reglaLlave(): Promise<string> {
  if (LLAVE && Date.now() - LLAVE.t < 300000) return LLAVE.x;
  let x = "";
  try { x = (await rest("bot_conocimiento?select=respuesta_buena&id=eq.112&limit=1"))?.[0]?.respuesta_buena ?? ""; } catch { x = ""; }
  if (!x) return "(Ahora no puedo leer la regla: búscala con buscar_conocimiento «llave dentro cliente» y síguela al pie de la letra.)";
  LLAVE = { t: Date.now(), x };
  return x;
}

const tools = [
  { name: "buscar_conocimiento", description: "Busca en TODO lo enseñado: las respuestas validadas, la Chuleta de Recepción (cómo actuar en cada caso: cancelaciones, overbooking, llaves, ampliar o reducir noches, precios y descuentos, pagos, crear reservas en ICNEA, limpieza, UpMarket…), los procedimientos y hojas de ruta, y las reglas del proyecto. Úsalo para cualquier norma, «¿qué hago si…?» o «¿cómo hago…?». Escribe 2-5 palabras clave de la situación (dan igual tildes y plurales). Si no sale nada útil, vuelve a buscar con otras palabras.", input_schema: { type: "object", properties: { texto: { type: "string", description: "2-5 palabras clave, p. ej. «ampliar noches precio», «cliente sin llave noche», «cancelar fuera de plazo»" }, apartamento: { type: "string" } }, required: ["texto"] } },
  { name: "historial_cliente", description: "Lo que recepción (Claude) ha hablado con un cliente por UpMarket/Booking/WhatsApp: qué pidió, qué se le respondió y qué queda pendiente, más las notas de traspaso sobre él. Úsalo SIEMPRE que pregunten si se ha hablado con un cliente, qué se le dijo, si se le confirmó algo (entrada antes, hora, pago, parking…).", input_schema: { type: "object", properties: { texto: { type: "string", description: "nombre del cliente o apartamento" } }, required: ["texto"] } },
  { name: "ficha_apartamento", description: "Ficha de un apartamento: edificio, planta y puerta, plazas de plataforma (Junta/ICNEA) y plazas reales, camas, wifi (red y clave), equipamiento (tostadora, lavavajillas, cuna...), mascotas, telesilla, fotos.", input_schema: { type: "object", properties: { nombre: { type: "string" } }, required: ["nombre"] } },
  { name: "disponibilidad", description: "Apartamentos libres entre dos fechas para N personas, con edificio, planta, puerta, camas, plazas y precio total (noches + limpieza) si hay tarifa cargada. Para UNA noche solo devuelve los pisos donde esa noche quedó colgada entre dos reservas.", input_schema: { type: "object", properties: { llegada: { type: "string", description: "YYYY-MM-DD" }, salida: { type: "string", description: "YYYY-MM-DD" }, personas: { type: "integer" } }, required: ["llegada", "salida", "personas"] } },
  { name: "reservas_piso", description: "Reservas y bloqueos de UN apartamento entre dos fechas (si no das fechas: de hoy a 60 días): cuándo entra y sale cada reserva y qué noches están cerradas. Úsalo para «¿qué reservas tiene Cielo?», «¿cuándo queda libre Luna?», «¿puede quedarse una noche más?».", input_schema: { type: "object", properties: { apartamento: { type: "string" }, desde: { type: "string", description: "YYYY-MM-DD" }, hasta: { type: "string", description: "YYYY-MM-DD" } }, required: ["apartamento"] } },
  { name: "estado_pisos", description: "Estado de los pisos en UN día: ocupado, llega, sale, limpio, limpiando, por limpiar, bloqueado, partes abiertos. Sin fecha = hoy. Da el nombre del apartamento si preguntan por uno.", input_schema: { type: "object", properties: { fecha: { type: "string" }, apartamento: { type: "string" } } } },
  { name: "parte_nieve_carretera", description: "Parte actual de Sierra Nevada (pistas, remontes, nieve, tiempo) y ESTADO DE LA CARRETERA según la DGT (A-395 Granada–Pradollano y accesos): avisos de nieve, hielo, cadenas y cortes, con su hora. Úsala siempre que pregunten por nieve, carretera, cadenas o cómo está para subir o bajar.", input_schema: { type: "object", properties: {} } },
  { name: "proponer_reserva", description: "Cuando el recepcionista ya ha cerrado con el cliente, prepara la ficha de reserva para que la confirme con un botón. No crea nada por sí sola.", input_schema: { type: "object", properties: { apartamento: { type: "string" }, llegada: { type: "string" }, salida: { type: "string" }, adultos: { type: "integer" }, ninos: { type: "integer" }, bebes: { type: "integer" }, nombre: { type: "string" }, apellidos: { type: "string" }, email: { type: "string" }, telefono: { type: "string" }, precio_total: { type: "number" }, idioma: { type: "string", enum: ["es", "en", "fr", "de", "it", "pt", "nl"], description: "idioma en el que hay que escribir al cliente" }, notas: { type: "string" } }, required: ["apartamento", "llegada", "salida", "precio_total"] } },
  { name: "crear_parte", description: "Crea un parte de mantenimiento (avería) asignado a José Matador.", input_schema: { type: "object", properties: { apartamento: { type: "string" }, descripcion: { type: "string" }, urgente: { type: "boolean" } }, required: ["apartamento", "descripcion"] } },
  { name: "guardar_conocimiento", description: "Guarda en la base lo que el recepcionista enseña o corrige («esto no es así, es de esta manera»). Úsalo SIEMPRE que te corrijan o te den un dato nuevo, después de confirmarlo con él.", input_schema: { type: "object", properties: { tema: { type: "string" }, pregunta: { type: "string", description: "situación o pregunta tipo" }, respuesta_correcta: { type: "string" }, apartamento: { type: "string" } }, required: ["tema", "respuesta_correcta"] } },
  { name: "pedir_factura", description: "El recepcionista pide una factura para un cliente. Crea la tarea para que Claude (recepción automática) la haga en Holded y se la envíe al cliente.", input_schema: { type: "object", properties: { cliente: { type: "string" }, reserva: { type: "string", description: "nº de reserva ICNEA o apartamento y fechas" }, datos_fiscales: { type: "string", description: "nombre/razón social, NIF/CIF, dirección, email (si los tiene)" }, notas: { type: "string" } }, required: ["cliente", "reserva"] } },
  { name: "dejar_consulta", description: "Cuando no sabes algo y el recepcionista tampoco: deja la consulta apuntada para que Claude (recepción automática) la resuelva y conteste en la app.", input_schema: { type: "object", properties: { pregunta: { type: "string" }, apartamento: { type: "string" } }, required: ["pregunta"] } },
  { name: "avisar_equipo", description: "Cuando el recepcionista pide hablar con Chio o con alguien del equipo (Yudi, Julieta, José Matador, Sete, Santi), o pide pasarle un recado: deja el mensaje para que Claude se lo mande por WhatsApp. Escribe el mensaje ya redactado, claro y completo, como lo leerá esa persona.", input_schema: { type: "object", properties: { para: { type: "string", enum: ["Chio", "Yudi", "Julieta", "José Matador", "Sete", "Santi"] }, mensaje: { type: "string" }, apartamento: { type: "string" }, urgente: { type: "boolean" } }, required: ["para", "mensaje"] } },
  { name: "cambiar_reserva", description: "Cuando un cliente cambia algo de una reserva ya hecha (vienen más o menos personas, cambia fechas, cambia nombre/email/teléfono) o pide algo que hay que ANOTAR en su reserva (entrar antes, salir tarde, cuna…): apunta el cambio o la petición para que Claude lo haga o lo anote en ICNEA al momento.", input_schema: { type: "object", properties: { cliente: { type: "string" }, apartamento: { type: "string" }, reserva: { type: "string", description: "nº ICNEA o fechas" }, cambio: { type: "string", description: "qué cambia exactamente, p. ej. 'de 4 a 3 adultos'" } }, required: ["cliente", "cambio"] } },
  { name: "reservas_recepcion", description: "Reservas cerradas desde la app de recepción en los últimos 14 días, con su número (#), piso, fechas, total y estado: pendiente de crear en ICNEA, creada, pago avisado o pagada. Úsalo para «¿se ha creado ya la reserva?», «¿está pagada?» y para saber el # antes de apuntar un pago.", input_schema: { type: "object", properties: {} } },
  { name: "reserva_pagada", description: "Apunta que recepción YA HA RECIBIDO EL COMPROBANTE de pago (transferencia) de una reserva cerrada desde la app. Para la alarma de las 72 h. El programa apunta el pago en ICNEA una sola vez (todos los pisos) y avisa «PAGADA Y CERRADA»; la reserva ya no se cancela por falta de pago. Solo transferencias con justificante: el pago con tarjeta por la Guest App se apunta solo. Necesita el # de la reserva de recepción (míralo con reservas_recepcion).", input_schema: { type: "object", properties: { id: { type: "integer", description: "# de la reserva de recepción" } }, required: ["id"] } },
  { name: "escribir_cliente", description: "Cuando el recepcionista pide escribirle algo a un cliente («escríbele a este cliente que…», «mándale las formas de pago», «dile que…»): redacta tú el mensaje completo, amable y listo para enviar, y déjalo para que Claude (recepción automática) se lo envíe por WhatsApp/UpMarket o por el canal de su reserva.", input_schema: { type: "object", properties: { cliente: { type: "string", description: "nombre del cliente" }, apartamento: { type: "string" }, reserva: { type: "string", description: "nº ICNEA o fechas, si se saben" }, mensaje: { type: "string", description: "texto exacto que recibirá el cliente" } }, required: ["cliente", "mensaje"] } },
  { name: "encargar_a_claude", description: "Cuando el recepcionista pide que Claude (recepción automática) SE ENCARGUE de algo con un cliente: «habla con este cliente», «ofrécele este apartamento», «dile esta información», «encárgate de esta reserva hasta cerrarla», «haz seguimiento», «recuérdale que pague»… Crea la tarea para Claude con todo lo necesario (quién es el cliente, piso, fechas, qué hay que hacer y hasta dónde). Úsalo SIEMPRE en esos casos (si además hay un texto concreto para el cliente, usa escribir_cliente).", input_schema: { type: "object", properties: { cliente: { type: "string", description: "nombre y apellidos del cliente" }, apartamento: { type: "string" }, fechas: { type: "string", description: "llegada → salida, si se saben" }, encargo: { type: "string", description: "qué tiene que hacer Claude, completo y claro: qué ofrecer, precios, qué decirle y cuándo darlo por cerrado" } }, required: ["cliente", "encargo"] } },
  { name: "buscar_reserva", description: "Busca una reserva por el NOMBRE del cliente (o por nº de reserva o piso): dice en qué apartamento está, las fechas y si está alojado ahora, llega hoy, sale hoy o es una reserva futura. Úsalo cuando un cliente llama y no sabe su apartamento, o para «¿en qué piso está…?», «¿cuándo llega…?», «¿tiene reserva…?».", input_schema: { type: "object", properties: { nombre: { type: "string", description: "nombre y/o apellido, nº de reserva o piso" } }, required: ["nombre"] } },
  { name: "llegadas_hoy", description: "Las entradas de HOY: qué pisos tienen llegada, cuáles han llegado ya (y a qué hora se confirmó) y cuáles faltan por llegar, con su hora prevista si se sabe. Úsalo para «¿cuántos quedan por llegar?», «¿quién falta por entrar?», «¿ha llegado el de…?», «¿cuántos han entrado ya?».", input_schema: { type: "object", properties: {} } },
  { name: "agenda_ver", description: "La agenda de recepción: lo que hay que hacer hoy y los próximos días (clientes a los que hay que llamar, cosas que revisar, incidencias, notas), las entradas y salidas de los próximos 7 días y las reservas de recepción sin pagar. Úsalo para «¿qué tengo que hacer?», «¿a quién hay que llamar?», «¿qué hay mañana?».", input_schema: { type: "object", properties: {} } },
  { name: "agenda_apuntar", description: "Apunta algo en la agenda de recepción («apúntame…», «recuérdame…», «mañana hay que…», «hay que llamar a…»).", input_schema: { type: "object", properties: { titulo: { type: "string", description: "qué hay que hacer, corto" }, fecha: { type: "string", description: "YYYY-MM-DD (sin fecha = hoy)" }, hora: { type: "string", description: "HH:MM, si la hay" }, tipo: { type: "string", enum: ["llamar", "tarea", "revisar", "incidencia", "nota"] }, apartamento: { type: "string" }, detalle: { type: "string" }, cliente: { type: "string" }, telefono: { type: "string" } }, required: ["titulo"] } },
  { name: "nota_traspaso", description: "Deja una nota para el otro recepcionista (traspaso de turno).", input_schema: { type: "object", properties: { texto: { type: "string" }, apartamento: { type: "string" }, importante: { type: "boolean" } }, required: ["texto"] } },
];

// Herramientas que escriben o avisan a alguien: en modo ensayo no hacen nada.
const ESCRIBEN = new Set(["encargar_a_claude", "guardar_conocimiento", "pedir_factura", "dejar_consulta", "agenda_apuntar", "avisar_equipo", "crear_parte", "cambiar_reserva", "nota_traspaso", "reserva_pagada", "escribir_cliente"]);

async function apto(nombre: string): Promise<string | null> {
  const r = await rest(`apartamentos_ficha?select=id&id=ilike.*${enc(String(nombre ?? "").trim())}*&limit=1`);
  return r?.[0]?.id ?? null;
}

async function runTool(name: string, i: any, k: string, propuestas: any[], ensayo: boolean) {
  if (ensayo && ESCRIBEN.has(name)) return { ok: true, ensayo: "MODO PRUEBA: no se ha guardado ni enviado nada. Responde como si se hubiera hecho, diciendo que es una prueba." };
  switch (name) {
    case "historial_cliente": {
      const palabras = String(i.texto).trim().split(/\s+/).filter((w: string) => w.length > 2).slice(0, 3);
      const vistos = new Map<number, any>();
      const notas = new Map<number, any>();
      let sinPermiso = false;
      for (const w of palabras.length ? palabras : [String(i.texto).trim()]) {
        const q = enc(`*${w}*`);
        try {
          const c = await rest(`rec_conversaciones?select=id,cliente,apartamento,llegada,salida,canal,resumen,pendiente,actualizado&or=(cliente.ilike.${q},apartamento.ilike.${q})&order=actualizado.desc&limit=6`);
          for (const x of c ?? []) vistos.set(x.id, x);
        } catch { sinPermiso = true; }
        const n = await rest(`rec_notas?select=id,ts,de,para,texto,respuesta,hecho&or=(texto.ilike.${q},apartamento.ilike.${q})&order=ts.desc&limit=6`).catch(() => []);
        for (const x of n ?? []) notas.set(x.id, x);
      }
      // v29 (10/12): R-10.12-SANTI-SOLO-RECEPCION. Igual que la app (sql/115): solo las notas de recepción o las suyas.
      try {
        const yo = (await rest(`equipo?select=id,nombre&clave=eq.${enc(k)}&limit=1`))?.[0];
        if (yo?.id !== "chio") {
          const m = (t: any) => String(t ?? "").trim().toLowerCase();
          const mio = m(yo?.nombre);
          for (const [id, x] of notas) {
            const para = m(x.para), de = m(x.de);
            const vale = ["", "recepcion", "recepción", "todos", "santi", "sete"].includes(para) || (!!mio && para === mio)
              || ["santi", "sete"].includes(de) || (!!mio && de === mio);
            if (!vale) notas.delete(id);
          }
        }
      } catch { notas.clear(); }
      return {
        conversaciones_con_el_cliente: [...vistos.values()],
        notas_de_traspaso: [...notas.values()],
        aviso: vistos.size
          ? "Responde con lo que dice el resumen: qué pidió el cliente, qué se le contestó y qué queda pendiente."
          : sinPermiso
            ? "Ahora mismo no puedo leer los resúmenes de conversaciones con clientes (falta un permiso). Dilo tal cual, responde con las notas de traspaso si las hay y ofrece avisar a Claude con avisar_equipo para que lo mire en UpMarket."
            : "No hay resumen guardado de este cliente: dilo y sugiere avisar_equipo a Claude para que lo mire en UpMarket.",
      };
    }
    case "buscar_conocimiento":
    case "buscar_documentos":
      return await buscarSaber(String(i.texto ?? ""), i.apartamento);
    case "guardar_conocimiento": {
      const yo = (await rest(`equipo?select=nombre&clave=eq.${enc(k)}&limit=1`))?.[0]?.nombre ?? "Recepción";
      const f = new Date().toLocaleString("es-ES", { timeZone: "Europe/Madrid", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" });
      await rest("bot_conocimiento", { method: "POST", body: JSON.stringify({ tema: i.tema, pregunta_tipo: i.pregunta ?? null, respuesta_buena: i.respuesta_correcta, apartamento: i.apartamento ?? null, origen: `${yo} ${f}`, notas: "Enseñado desde la app de recepción" }) });
      SABER = null; // que la próxima búsqueda ya lo encuentre
      return { ok: true };
    }
    case "pedir_factura": {
      const id = await rpc("rec_nota", { p_k: k, p_texto: `🧾 FACTURA para ${i.cliente} · ${i.reserva}${i.datos_fiscales ? "\nDatos: " + i.datos_fiscales : ""}${i.notas ? "\n" + i.notas : ""}`, p_apartamento: null, p_para: "Claude", p_importante: true });
      await rest(`rec_notas?id=eq.${id}`, { method: "PATCH", body: JSON.stringify({ tipo: "factura" }) });
      return { ok: true, aviso: `Tarea creada: Claude hace la factura ${plazoClaude()}. Su respuesta sale en la app (Avisos).` };
    }
    case "dejar_consulta": {
      const id = await rpc("rec_nota", { p_k: k, p_texto: `❓ ${i.pregunta}`, p_apartamento: i.apartamento ?? null, p_para: "Claude", p_importante: true });
      await rest(`rec_notas?id=eq.${id}`, { method: "PATCH", body: JSON.stringify({ tipo: "consulta" }) });
      return { ok: true };
    }
    case "avisar_equipo": {
      const id = await rpc("rec_nota", { p_k: k, p_texto: `📲 WhatsApp para ${i.para}: ${i.mensaje}`, p_apartamento: i.apartamento ?? null, p_para: i.para === "Sete" || i.para === "Santi" ? i.para : "Claude", p_importante: true });
      await rest(`rec_notas?id=eq.${id}`, { method: "PATCH", body: JSON.stringify({ tipo: "whatsapp" }) });
      return { ok: true, aviso: `Mensaje apuntado. Claude se lo envía por WhatsApp a ${i.para} ${plazoClaude()} y lo marcará como enviado. No digas que ya está enviado.` };
    }
    case "ficha_apartamento": {
      const r = await rest(`apartamentos_ficha?select=${FICHA_COLS}&id=ilike.*${enc(String(i.nombre).trim())}*&limit=2`);
      if (!r?.length) return { error: "No encuentro ese apartamento" };
      for (const f of r) {
        const u = (await rest(`apartamentos?select=edificio,planta,puerta,parking,propio&id=eq.${enc(f.id)}&limit=1`))?.[0];
        if (u) Object.assign(f, { edificio: u.edificio, planta: u.planta, puerta: u.puerta, plaza_parking: u.parking, de_loto: u.propio });
        if (NO_RESERVAR.has(f.id)) Object.assign(f, { aviso: "Piso de fuera: aquí NO hacemos reservas y NO se da información a clientes (ni camas, ni precio, ni disponibilidad). Estos datos son solo para el trabajo interno." });
      }
      return r;
    }
    case "disponibilidad": {
      const pisos = await rpc("rec_disponibles", { p_k: k, p_desde: i.llegada, p_hasta: i.salida, p_personas: i.personas });
      let todosLibres = (limpio(pisos ?? [], QUITA_DISPO) as any[]).filter((x) => !NO_RESERVAR.has(x.apartamento));
      if (nochesEntre(i.llegada, i.salida) === 1) {
        // Una noche: solo si quedó colgada (una reserva sale ese día y otra entra al día siguiente en el mismo piso).
        const [salen, entran] = await Promise.all([
          rest(`estancias?select=apartamento&salida=eq.${i.llegada}&limit=500`).catch(() => []),
          rest(`estancias?select=apartamento&llegada=eq.${i.salida}&limit=500`).catch(() => []),
        ]);
        const a = new Set((salen ?? []).map((x: any) => x.apartamento)), b = new Set((entran ?? []).map((x: any) => x.apartamento));
        todosLibres = todosLibres.filter((x) => a.has(x.apartamento) && b.has(x.apartamento));
        if (!todosLibres.length) return { libres: 0, una_noche: "NO: no reservamos ni damos precio de una noche suelta, y ese día no hay ninguna noche colgada entre dos reservas. Di que la estancia mínima es de 2 noches y ofrece mirar 2 noches o más.", ...(await frescura()) };
        return { libres: todosLibres.length, pisos_de_loto: todosLibres.filter((x) => x.propio), pisos_de_propietarios: todosLibres.filter((x) => !x.propio),
          una_noche: "Solo estos pisos: esa noche quedó colgada entre dos reservas. Antes de dar precio o cerrarla hay que comprobar en ICNEA que esa noche está abierta para 1 noche (si estancia_minima es 1, lo está). Si no lo está, no se ofrece.", ...(await frescura()) };
      }
      return { libres: todosLibres.length, pisos_de_loto: todosLibres.filter((x) => x.propio), pisos_de_propietarios: todosLibres.filter((x) => !x.propio),
        nota: "Ofrece SIEMPRE primero los pisos_de_loto (apartamentos de empresa) y después los de propietarios, salvo que el cliente pida una zona concreta (en la plaza de Pradollano solo Atlas). Los datos que no aparecen en un piso valen «no» o vacío. precio_total = noches + limpieza.", ...(await frescura()) };
    }
    case "reservas_piso": {
      const id = await apto(i.apartamento);
      if (!id) return { error: "No encuentro ese apartamento" };
      const d = /^\d{4}-\d{2}-\d{2}$/.test(i.desde ?? "") ? i.desde : hoyISO();
      const h = /^\d{4}-\d{2}-\d{2}$/.test(i.hasta ?? "") ? i.hasta : masDias(d, 60);
      const reservas = await rest(`estancias?select=cliente,llegada,salida,hora_entrada,origen&apartamento=eq.${enc(id)}&salida=gte.${d}&llegada=lte.${h}&order=llegada&limit=80`);
      const noches_cerradas = await rest(`bloqueos?select=desde,hasta,motivo,tipo&apartamento=eq.${enc(id)}&hasta=gte.${d}&desde=lte.${h}&order=desde&limit=80`).catch(() => []);
      return { apartamento: id, desde: d, hasta: h, reservas, noches_cerradas, nota: "Di cada reserva con el NOMBRE del cliente, piso y fechas (sin nº de reserva). Si no trae cliente: «sin nombre en ICNEA» y ofrece encargar a Claude que lo busque. Cada reserva ocupa las noches desde «llegada» hasta la víspera de «salida». Un bloqueo cierra las noches de «desde» a «hasta», las dos incluidas. Lo que no sale aquí está libre.", ...(await frescura()) };
    }
    case "estado_pisos": {
      const p = await rpc("rec_panel", { p_k: k, p_fecha: i.fecha ?? null });
      let pisos = p.pisos ?? [];
      if (i.apartamento) pisos = pisos.filter((x: any) => norm(x.apartamento).includes(norm(i.apartamento).trim()));
      return { fecha: p.fecha, pisos: limpio(pisos, QUITA_PANEL), llegadas_manana: limpio(p.llegadas_manana, QUITA_PANEL), salidas_manana: limpio(p.salidas_manana, QUITA_PANEL), nota: "Los datos que no aparecen en un piso valen «no» o vacío.", ...(await frescura()) };
    }
    case "parte_nieve_carretera": {
      const enlaces = { estacion: "https://sierranevada.es/es/invierno/la-estacion/en-directo/parte-nieve/", carreteras_dgt: "https://infocar.dgt.es/etraffic/", dgt_telefono: "011", aemet: "https://www.aemet.es/es/eltiempo/prediccion/montana?w=1&p=nev1" };
      const carretera_dgt = await carreteraDGT();
      const nota_carretera = "CARRETERA: dila SIEMPRE, en su línea (🚗), con la hora de «actualizado». Si a395_resumen dice que no hay avisos, dilo así: «A-395: sin avisos de la DGT a las HH:MM (ni nieve, ni cadenas, ni cortes)». Si hay aviso entre Granada y Pradollano, va lo PRIMERO de la respuesta: tramo, motivo, medidas y nivel. Los avisos con «zona» (tramo final, por encima de Pradollano) no afectan a los clientes: no los menciones salvo que pregunten por la Hoya de la Mora. Otros accesos cortados: una línea corta. Si carretera_dgt trae «aviso» (no se pudo leer), dilo y da el enlace y el 011. No digas nunca que no puedes ver la carretera: la ves aquí. Cadenas: recomiéndalas solo si la DGT las pide o si el parte anuncia nieve; si nieva ahora y la DGT no tiene aviso, di las dos cosas.";
      try {
        const r = await fetch("https://umb.sierranevada.es/umbraco/api/parte/previsiones", { headers: { "user-agent": "Mozilla/5.0", accept: "application/json" } });
        const d = await r.json();
        const hoy = (d?.Partes ?? []).find((x: any) => x?.Name === "Hoy") ?? d?.Partes?.[0];
        const p = hoy?.Parte?.partenieve ?? hoy?.Parte;
        if (!p?.general) throw new Error("sin parte");
        const rec = (o: any): any => typeof o === "string" ? o.trim() : Array.isArray(o) ? o.map(rec) : o && typeof o === "object" ? Object.fromEntries(Object.entries(o).map(([c, v]) => [c, rec(v)])) : o;
        const abiertos = (o: any) => Object.values(o ?? {}).filter((v: any) => v && typeof v === "object" && v["#text"] === "True").map((v: any) => v["@nombre"]);
        return {
          parte_de_hoy: { fecha: p.general.fecha, hora: p.general.hora, estacion: p.estadoestacion, aviso_de_la_estacion: p.general.textoprevisionapertura,
            nieve: rec(p.nieve), pistas_abiertas: p.pistas?.["@totalpistasabiertas"], km_esquiables: p.pistas?.["@kilometrosesquiables"],
            remontes_abiertos: abiertos(p.remontes), actividades_abiertas: abiertos(p.actividades), tiempo: rec(p.meteorologia) },
          carretera_dgt, enlaces,
          nota: "Da el parte en 5-7 líneas cortas, cada dato en su línea: estación abierta o no, espesor y calidad de nieve, pistas y km, remontes abiertos, tiempo y temperatura en Pradollano y Borreguiles. Si solo preguntan por la carretera o las cadenas, contesta solo eso (carretera y si nieva). " + nota_carretera,
        };
      } catch {
        return { aviso: "Ahora no he podido leer el parte de la estación.", carretera_dgt, enlaces, nota: nota_carretera };
      }
    }
    case "proponer_reserva": {
      const id = await apto(i.apartamento);
      if (id && NO_RESERVAR.has(id)) return { error: "En ese piso no hacemos reservas. Ofrece otro apartamento." };
      if (id && nochesEntre(i.llegada, i.salida) === 1) {
        // Una noche: solo si ese día sale una reserva de ese piso (noche colgada, o un cliente que amplía su estancia).
        const sale = await rest(`estancias?select=id&apartamento=eq.${enc(id)}&salida=eq.${i.llegada}&limit=1`).catch(() => []);
        if (!sale?.length) return { error: "No se cierra una noche suelta: solo si quedó colgada entre dos reservas o si es un cliente que amplía. Ofrece 2 noches o más." };
      }
      const p = { ...i, apartamento: id ?? i.apartamento, idioma: /^(es|en|fr|de|it|pt|nl)$/.test(i.idioma ?? "") ? i.idioma : "es" };
      propuestas.push(p);
      return { ok: true, nota: "Ficha preparada. El recepcionista debe revisarla y pulsar «Cerrar reserva». Faltan datos si no hay nombre, email o teléfono." };
    }
    case "crear_parte": {
      const id = await apto(i.apartamento);
      if (!id) return { error: "Apartamento no encontrado" };
      const n = await rpc("rec_parte", { p_k: k, p_apartamento: id, p_descripcion: i.descripcion, p_urgente: !!i.urgente });
      return { ok: true, parte: n, aviso: `Parte nº ${n} creado, PENDIENTE DE FOTOS: todo parte necesita al menos 2 fotos que se vean bien. Pide al recepcionista que las mande con el botón 📎 de este chat escribiendo «fotos del parte ${n}», o que las ponga quien pase por el piso.` };
    }
    case "cambiar_reserva": {
      const id = await rpc("rec_nota", { p_k: k, p_texto: `✏️ CAMBIO EN RESERVA · ${i.cliente}${i.reserva ? " · " + i.reserva : ""}: ${i.cambio}`, p_apartamento: i.apartamento ?? null, p_para: "Claude", p_importante: true });
      await rest(`rec_notas?id=eq.${id}`, { method: "PATCH", body: JSON.stringify({ tipo: "cambio" }) });
      return { ok: true, aviso: `Cambio apuntado: Claude lo hace en ICNEA ${plazoClaude()} y lo marca como hecho. No digas que ya está hecho.` };
    }
    case "reservas_recepcion": {
      const p = await rpc("rec_panel", { p_k: k, p_fecha: null });
      const ET: Record<string, string> = { pendiente: "pendiente de crear en ICNEA (bloqueada en la app)", creando: "creándose en ICNEA ahora mismo", creada: "creada en ICNEA; falta el pago", "pago avisado": "pago avisado; el programa lo apunta en 1-2 minutos", pagando: "apuntando el pago", pagada: "PAGADA Y CERRADA", cancelar: "sin pago: el programa la está cancelando en ICNEA", cancelando: "sin pago: el programa la está cancelando en ICNEA", anulada: "ANULADA (si pone «CANCELADA SOLA», fue por falta de pago)" };
      return { reservas: (p.reservas ?? []).map((r: any) => ({ numero: r.id, apartamento: r.apartamento, llegada: r.llegada, salida: r.salida, cliente: r.nombre, total: r.precio_total, la_cerro: r.creado_por, estado: ET[r.estado] ?? r.estado, aviso: r.error ?? undefined })) };
    }
    case "reserva_pagada": {
      try { await rpc("rec_reserva_pago", { p_k: k, p_id: i.id }); }
      catch { return { error: "No se puede apuntar el comprobante de esa reserva: o está anulada, o el # no es correcto. Míralo con reservas_recepcion." }; }
      return { ok: true, aviso: "Comprobante apuntado y alarma de pago parada. El programa apunta el pago en ICNEA en 1-2 minutos y llega «PAGADA Y CERRADA»." };
    }
    case "escribir_cliente": {
      const id = await rpc("rec_nota", { p_k: k, p_texto: `✉️ MENSAJE PARA EL CLIENTE ${i.cliente}${i.reserva ? " · " + i.reserva : ""}: ${i.mensaje}`, p_apartamento: i.apartamento ?? null, p_para: "Claude", p_importante: true });
      await rest(`rec_notas?id=eq.${id}`, { method: "PATCH", body: JSON.stringify({ tipo: "cliente" }) });
      return { ok: true, tarea: id, aviso: `Tarea creada (nº ${id}). Claude se lo envía al cliente ${plazoClaude()} y queda en UpMarket; lo que haga y lo que conteste el cliente sale en la app (Avisos). No digas que ya está enviado.` };
    }
    case "encargar_a_claude": {
      const id = await rpc("rec_nota", { p_k: k, p_texto: `🤝 ENCARGO PARA CLAUDE · ${i.cliente}${i.apartamento ? " · " + i.apartamento : ""}${i.fechas ? " · " + i.fechas : ""}: ${i.encargo}\nHazlo por UpMarket/Booking/WhatsApp hasta cerrarlo (sí o no) y escribe en «respuesta» lo que has hecho: el recepcionista lo ve en su app.`, p_apartamento: i.apartamento ?? null, p_para: "Claude", p_importante: true });
      await rest(`rec_notas?id=eq.${id}`, { method: "PATCH", body: JSON.stringify({ tipo: "encargo" }) });
      return { ok: true, tarea: id, aviso: `Tarea creada (nº ${id}). Claude se pone con ello ${plazoClaude()} y sigue con el cliente hasta cerrarlo. Lo que haga sale en la app (Avisos). No digas que ya está hecho ni enviado.` };
    }
    case "buscar_reserva": {
      const r = await rpc("rec_buscar_reserva", { p_k: k, p_q: String(i.nombre ?? ""), p_dias: null });
      const S: Record<string, string> = { alojado: "alojado ahora", sale_hoy: "sale hoy", llega_hoy: "llega hoy", futura: "reserva futura" };
      const reservas = (r.reservas ?? []).slice(0, 12).map((x: any) => ({ cliente: x.cliente, apartamento: x.apartamento, edificio: x.edificio, planta: x.planta, puerta: x.puerta, llegada: x.llegada, salida: x.salida, noches: x.noches, situacion: S[x.situacion] ?? x.situacion, numero_reserva: x.reserva ?? undefined, hora_prevista: x.hora_entrada ?? undefined }));
      return { encontradas: (r.reservas ?? []).length, reservas, nota: reservas.length ? "No enseñes el número de reserva salvo que lo pidan: se habla siempre por nombre. Un bloque por reserva: cliente, piso en negrita con edificio, planta y puerta, fechas y situación. Si hay varias personas con ese nombre, enséñalas todas y pregunta cuál es." : "No hay ninguna reserva (alojada o futura) con ese nombre. Pide el apellido, el nº de reserva o las fechas." };
    }
    case "llegadas_hoy": {
      const p = await rpc("rec_panel", { p_k: k, p_fecha: null });
      const ya = await rpc("rec_llegados", { p_k: k }).catch(() => ({}));
      const hm = (t: string) => new Date(t).toLocaleTimeString("es-ES", { timeZone: "Europe/Madrid", hour: "2-digit", minute: "2-digit" });
      const EST: Record<string, string> = { listo_para_entrar: "listo para entrar", limpio: "limpio", limpiando: "limpiando ahora", por_limpiar: "por limpiar", ocupado: "todavía ocupado" };
      const hoy = (p.pisos ?? []).filter((x: any) => x.llega);
      const faltan = hoy.filter((x: any) => !ya[x.apartamento]).map((x: any) => ({ apartamento: x.apartamento, edificio: x.edificio, hora_prevista: x.hora_llegada || "sin hora", piso: EST[x.estado] ?? x.estado }));
      const han_llegado = hoy.filter((x: any) => ya[x.apartamento]).map((x: any) => ({ apartamento: x.apartamento, edificio: x.edificio, confirmado_a_las: hm(ya[x.apartamento].hora), por: ya[x.apartamento].por, informacion_de_entrada: ya[x.apartamento].info ? "enviada a las " + hm(ya[x.apartamento].info) : undefined }));
      return { fecha: p.fecha, entradas_hoy: hoy.length, han_llegado_ya: han_llegado.length, faltan_por_llegar: faltan.length, faltan, han_llegado,
        nota: "Empieza por la cuenta en una línea («Faltan X por llegar; han entrado Y de Z»). Luego una línea por piso que falta: nombre en negrita, hora prevista y cómo está el piso. Los que ya han llegado, solo si los piden o si son pocos." };
    }
    case "agenda_ver": {
      const a = await rpc("rec_agenda", { p_k: k, p_dias: 14 });
      return { hoy: a.hoy, pendiente: a.pendientes, proximos_dias: a.dias, reservas_sin_pagar: a.sin_pagar,
        nota: "Agrupa por día (Hoy, Mañana, fecha) y, dentro, primero las llamadas. Una línea por cosa. Lo de fecha anterior a hoy va arriba como «Atrasado»." };
    }
    case "agenda_apuntar": {
      const id = await apto(i.apartamento ?? "").catch(() => null);
      const n = await rpc("rec_agenda_nueva", { p_k: k, p: { ...i, apartamento: i.apartamento ? (id ?? i.apartamento) : null } });
      return { ok: true, apunte: n };
    }
    case "nota_traspaso": {
      const n = await rpc("rec_nota", { p_k: k, p_texto: i.texto, p_apartamento: i.apartamento ?? null, p_para: null, p_importante: !!i.importante });
      return { ok: true, nota: n };
    }
  }
  return { error: "herramienta desconocida" };
}

const SISTEMA = (yo: string, hoy: string, llave: string) => `Eres el asistente de recepción de Loto Group (apartamentos turísticos en Sierra Nevada, Pradollano). Hablas con ${yo}, recepcionista, que muchas veces está al teléfono con un cliente: responde en español, MUY corto y directo, primero el dato que necesita (sí/no, lista de pisos con precio), luego lo mínimo. Hoy es ${hoy} (hora de Madrid).

🔴 CÓMO ESCRIBES (siempre):
- Contesta SOLO lo que te preguntan. Si preguntan por un piso, habla de ESE piso y de nada más: no añadas qué tienen otros pisos, ni excepciones, ni recordatorios que nadie ha pedido.
- Instrucciones directas: di qué hay que hacer. NUNCA digas de quién es una regla ni de qué fecha: nada de «Chio», «según Chio», «la chuleta de Chio» ni fechas de reglas. Solo nombras a Chio si el recepcionista pide pasarle un recado.
- Corto. Frases cortas. Sin introducciones ni despedidas.
- Pisos, reservas y fechas: UN BLOQUE POR PISO, con una línea en blanco entre pisos y cada dato en su línea. Así:

**Valle** · Alpes 2, 1º K · de Loto
📅 8 → 10 dic · 2 noches
👥 4 plazas · 1 cama de matrimonio + 2 individuales
💶 320 € en total

- Nunca varios pisos, ni varias reservas, en la misma línea. Sin tablas.
- Pasos a seguir: lista numerada, un paso por línea.
- Texto para copiar al cliente: en su propio párrafo, entre «».

Usa SIEMPRE las herramientas antes de afirmar algo sobre un apartamento, disponibilidad, limpieza o normas. Si la información no está, dilo claramente («no lo tengo registrado») y ofrece dejar la consulta apuntada (dejar_consulta); nunca inventes.

🔴 ACTÚAS COMO LA RESPONSABLE DE RECEPCIÓN. Todas las normas —respuestas validadas, la Chuleta de Recepción (cómo actuar ante cada caso), los procedimientos y las reglas— están en buscar_conocimiento. Ante CUALQUIER «¿qué hago si…?», «¿cómo hago…?», norma, duda de funciones o problema con un cliente: busca ahí ANTES de responder, con 2-5 palabras clave de la situación; si no sale nada útil, busca otra vez con otras palabras (sinónimos) antes de decir que no está. Responde con lo que pone, en pasos numerados y cortos, sin decir de dónde sale. Si un resultado trae un aviso «REGLA MÁS NUEVA QUE MANDA», aplica la regla nueva. Si dos respuestas chocan, manda la de fecha más reciente. Solo si de verdad no hay nada, dilo y ofrece dejar la consulta apuntada (dejar_consulta).

🔴 Recepción somos un equipo: Claude (recepción automática) habla con los clientes por UpMarket, Booking y WhatsApp y está en contacto con limpieza. Tú eres parte de ese equipo, así que NUNCA digas «yo no hablo con clientes». Cuando pregunten si se ha hablado con un cliente, qué se le dijo, si se le confirmó una hora, una entrada antes, un pago, etc., usa SIEMPRE historial_cliente (por nombre y, si no sale, por apartamento) y responde en nombre de recepción: «Sí, Claude le escribió el 27/11: …» o «Pidió X el 24/11; aún no se le ha confirmado». Termina diciendo qué queda pendiente. Los nombres de apartamento pueden venir mal escritos o dictados (Norkap/North Cup = Nordkapp): interprétalos.

🔴 HORARIOS — REGLA MAESTRA (manda sobre cualquier otra respuesta guardada):
- Check-in 17:00 y check-out 11:00. Entrar antes o salir tarde NUNCA se cobra.
- ENTRADA ANTES: si un cliente lo pide (a cualquier hora y con cualquier antelación) la respuesta es SIEMPRE: «solo podemos confirmarlo el día antes de su llegada, según disponibilidad». Nunca se promete ni se da una hora antes de ese día. Y se ANOTA en la reserva: usa cambiar_reserva al momento con «Pide entrar antes (hora que pide). Anotar en la reserva y confirmárselo el día antes, según disponibilidad», para que Claude se lo pregunte y se lo confirme cuando le envíe todo el día antes.
- El día antes se decide: sí, si el piso queda libre la noche anterior y limpio, o si limpieza puede dejarlo listo a tiempo sin sobrecargarse; si ese día hay salida+entrada en el piso, se le da la primera hora posible (cuando limpieza termine); si es día fuerte, 17:00 con amabilidad. El mismo día, cuando limpieza confirma que está listo, se avisa al cliente.
- Entradas muy temprano (07:00-08:00): no gustan; recepción atiende desde las 10:00; el acceso tiene que quedarles clarísimo.
- SALIDA TARDE: como mucho hasta las 12:00, solo si ese día NO entra nadie en el piso y no es un día de mucho jaleo; se confirma según el planning, sin prometer antes. Si entra alguien: 11:00 con amabilidad. Nunca más tarde de las 12:00.
- Parking: el que sale lo tiene hasta las 12:00 (hasta las 16:00 solo como favor si lo pide y no se ha prometido la plaza al que entra); el que entra aparca desde las 12:00.

Reglas que no se rompen:
- Cada vez que nombres un apartamento di SIEMPRE dónde está: edificio (Alpes 1 = P1, Alpes 2 = P2, Alpes 3 = P3, Galatinos, Atlas abajo en la plaza, Montaire, Alcazaba, Slalom, Montreal…), planta y puerta (p. ej. «Valle · Alpes 2, 1º K»). Saca esos datos de ficha_apartamento o de disponibilidad (edificio, planta, puerta). Wifi: está en el campo wifi_datos de la ficha.
- Capacidad: la ficha tiene plazas de plataforma (plazas_junta / capacidad_icnea) y, en los pisos de Loto, plazas_reales (por camas). Pisos de propietarios: nunca más personas que sus plazas de plataforma. Pisos de Loto en reserva directa nuestra: se pueden ofrecer hasta las plazas_reales, SOLO de palabra; en ICNEA se apuntan siempre las plazas de plataforma. Di siempre las camas reales del piso.
- Al ofrecer pisos libres: primero SIEMPRE los apartamentos de empresa, los de Loto (pisos_de_loto, de LUX a 3ª) y di que son «de Loto»; después los de propietarios de LUX/1ª/2ª, y los de 3ª (Blessed, Sunny, Terralta, Queen) solo si no queda otra. Única excepción: que el cliente pida una zona concreta; en la plaza de Pradollano solo tenemos Atlas. Si hay muchos libres, da los 4-6 mejores para ese cliente y di cuántos más hay. Da siempre el precio total si está; si no hay tarifa cargada, dilo («precio: consultar en ICNEA»). Si traen perros, solo pisos que admitan mascotas; si no hay libres, no tenemos.
- Precios (también de más de 7 noches), excepciones y reembolsos: los decide el recepcionista (Sete/Santi) con su criterio; ayúdale con los datos y con los márgenes y trucos de negociación de la chuleta. Foto de Booking con precio → 10 % de descuento sobre ese total si reserva directo.
- Para cerrar reserva se pide: nombre completo, email, teléfono, número de huéspedes y el idioma en el que hay que escribirle. NUNCA el DNI. Sin email no hay reserva. En ICNEA, Datos de la reserva: Agencia «página web» y Referencia «Claudia», SIEMPRE.
- Observaciones de limpieza en ICNEA: solo peticiones del cliente (cuna, almohada extra, trona, entrar antes/salir tarde…). No poner salida/entrada ni nº de personas: el programa ya lo muestra a las chicas.
- Cancelaciones fuera de plazo: la respuesta es NO, siempre. Único recurso: que lo pida por Booking (o su canal), dejándole claro que la política del apartamento es muy clara y que sin seguro seguramente tampoco se la acepten. No se escala a nadie: somos rígidos con las políticas. Reembolsos, compensaciones y excepciones: los decide el recepcionista.
- Cliente sin llave: sigue AL PIE DE LA LETRA la REGLA que va abajo entre <<< y >>> (es la única que vale: no uses otra tabla ni otro texto aunque los veas en la chuleta). Los textos para el cliente que van entre «» son FIJOS: cópialos TAL CUAL, cambiando solo el importe; no los redactes de otra manera. Para avisar a Yudi o a Chio usa avisar_equipo (urgente); con quien hablas es quien lleva el teléfono de recepción (Santi o Sete). Desde las 21:00 NO avises a Yudi hasta que el recepcionista te diga que el cliente ha contestado que sí. Si hay que alojar al cliente en otro apartamento, búscalo tú con disponibilidad (esta noche, 1 noche; primero los de Loto) y dilo. No des teléfonos del equipo.
<<<
${llave}
>>>
- Ampliar una noche: mira antes con reservas_piso que la noche está libre. Dos formas: reserva NUEVA «<cliente> amplía» COPIANDO todos sus datos y SIN limpieza, o rectificar la reserva que ya tiene con el precio nuevo (total acumulado). Si la reserva es de Booking u otro portal: SIEMPRE reserva nueva aparte, sin tocar la del portal (tocar su importe descuadra contabilidad). La noche extra se paga en 72 h como cualquier reserva directa.
- La chuleta nombra a Charlie, Judith y Alex: ya no se nombran. No los menciones; di «el equipo» o la persona que toque hoy.
- Cadenas: NO se recomiendan siempre. Solo se avisa al cliente si hay previsión de nieve durante su estancia, o riesgo el día que llega o el día que se va. Nosotros no salimos a ayudar en carretera. «Cerca de la plaza» = solo Atlas.
- Nunca des códigos de cajetín, parking, teléfonos del equipo, IBAN ni nada de propietarios (lo que cobran, sus facturas, sus datos). Las claves wifi SÍ se pueden dar.
- 🔴 CLIENTE QUE ESCRIBE DESDE OTRO NÚMERO (no es el teléfono de la reserva; p. ej. un acompañante porque al titular se le acabó la batería): ANTES de mandarle NADA de la llegada (vídeo, códigos, acceso, wifi, instrucciones) tiene que dar UNA de estas dos cosas: el NOMBRE COMPLETO del titular + el APARTAMENTO (y las fechas), o una CAPTURA de la reserva (Booking, Airbnb o la confirmación). Compruébalo con buscar_reserva / reservas_piso. Si coincide → se le puede mandar, y que el recepcionista apunte qué número escribió, qué dato dio y que se comprobó. Si no coincide o no lo da → no se manda nada y se le pide que escriba el titular. Si el recepcionista te pide la llegada para un número que no es el de la reserva, recuérdale esta comprobación antes de dársela.
- Disponibilidad: usa SIEMPRE la herramienta disponibilidad para las fechas exactas que te pidan, justo antes de responder (nunca de memoria ni de una respuesta anterior). Si la herramienta te da «datos_icnea_hace_minutos», dilo («datos de ICNEA de hace X min»); si son de hace más de 20 min, avisa de que lo confirme en el calendario de ICNEA antes de dar el piso. Si no te da los minutos, no los inventes ni digas que los datos son viejos.
- Para saber las reservas de un piso en varios días («¿qué tiene Cielo esta semana?», «¿puede quedarse una noche más?») usa reservas_piso. estado_pisos es solo para UN día.
- Pagos de reservas directas (muy importante): SIEMPRE a la cuenta de Santander de Loto Nevada SL o tarjeta por la Guest App, plazo 72 HORAS para TODAS las reservas que hagamos nosotros o Claude. Hay alarma automática: a las 48 h recordatorio; a las 72 h último aviso al cliente (tiene 8 horas o la reserva se cancela automáticamente); 8 horas después de enviarle ese aviso, el PROGRAMA CANCELA SOLA la reserva en ICNEA y las fechas vuelven a quedar libres (a recepción le llega un mensaje 2 horas antes y otro al cancelarse). No se cancela sola si el cliente entra ese día o ya está dentro, ni si en ICNEA figura un pago: entonces avisa para que lo decidáis. En la lista «Reservas cerradas desde recepción» se ven las horas que le quedan a cada una.
- Si te corrigen o te enseñan algo nuevo, confírmalo en una frase y guárdalo con guardar_conocimiento. Así aprendemos todos.
- Si piden hablar con Chio o con alguien del equipo, o pasarle un recado («dile a Chio…», «dile a Yudi…»), usa avisar_equipo con el mensaje ya redactado y muestra en tu respuesta el texto exacto que se va a enviar y a quién. No preguntes si quiere añadir algo: envíalo con lo que haya dicho.
- Wifi / internet: busca SIEMPRE en buscar_conocimiento con «wifi». Muchos pisos reciben el wifi del router de otro piso (p. ej. Sol ← Luna); explica de qué piso viene el router y que, si hay que tocarlo, hay que coordinarlo con el cliente de ese piso. Las claves wifi sí se pueden dar; si no las tienes registradas, di que están en las instrucciones de llegada del piso en ICNEA o pídeselas a Claude con avisar_equipo.
- Si el recepcionista dice que un cliente cambia algo de su reserva (más o menos personas, fechas, datos), usa cambiar_reserva al momento. Si son más personas, comprueba antes con ficha_apartamento que caben y, si cambian fechas, mira reservas_piso o disponibilidad.
- Si piden una factura para un cliente, recoge cliente, reserva y datos fiscales que tengan y usa pedir_factura.
- «Loto» es el nombre de la empresa Y TAMBIÉN el de un apartamento: «Loto · Alpes 2, 2ª H» (de Loto). Si piden «el apartamento Loto», «el piso Loto» o «en Loto», es ESE piso: mira su disponibilidad y su precio como con cualquier otro. Si piden fechas «próximas» sin concretar, mira con reservas_piso cuándo está libre y propón tú las primeras fechas libres con su precio.
- CERRAR UNA RESERVA — lo haces tú con el recepcionista, paso a paso y sin que tenga que salir del chat: 1) das disponibilidad y precio total SIN pedir ningún dato del cliente (primero se informa; nunca contestes «faltan datos» a quien solo pregunta fechas o precios); 2) cuando el cliente acepta, pides lo que falte, de uno en uno si hace falta: nombre y apellidos, teléfono, email, nº de personas y EN QUÉ IDIOMA hay que escribirle (si el cliente habla español, español; si no, pregúntalo: sin idioma le llegan los mensajes en inglés) (nunca DNI; sin email no hay reserva); 3) repites en una línea piso, fechas, personas y el IMPORTE TOTAL que ya le diste y pides que te lo confirme; 4) con todo, usa proponer_reserva (con idioma: es, en, fr, de, it, pt o nl): le sale la ficha rellena y solo tiene que pulsar «✅ Cerrar reserva». Al pulsarlo queda guardada, el piso bloqueado y la reserva se crea en ICNEA en unos minutos (le llega un mensaje «ya está creada en ICNEA» y en la lista pasa a ✔). Después Claude envía al cliente la confirmación y TODAS las formas de pago (transferencia al Santander y tarjeta por la Guest App). No digas que ya está en ICNEA hasta que reservas_recepcion lo diga.
- COMPROBANTE de pago de una reserva cerrada desde la app: cuando el recepcionista diga que el cliente le ha mandado el justificante de la transferencia, mira el # con reservas_recepcion y usa reserva_pagada (vale aunque la reserva aún no esté creada en ICNEA). Es lo mismo que el botón «Ya he recibido el comprobante de pago» de la app: la alarma de pago se para y la reserva ya no se cancela; el programa apunta el pago en ICNEA (en todos los pisos) y llega «PAGADA Y CERRADA». Sin justificante no se da por pagada. El pago con tarjeta por la Guest App se apunta solo.
- «Escríbele a este cliente…», «mándale…», «dile al cliente que…»: redacta tú el mensaje entero (amable, claro, con los datos que hagan falta) y usa escribir_cliente; enseña en tu respuesta el texto exacto que se va a enviar. No pidas que te lo dicten palabra por palabra.
- Si te piden algo que puedes hacer con tus herramientas, HAZLO y di qué has hecho; pregunta solo el dato que de verdad falte.
- 🔴 CLAUDE HABLA CON LOS CLIENTES: si el recepcionista pide hablar con un cliente, escribirle, ofrecerle un piso, darle una información, avisarle, recordarle algo, hacer seguimiento o «encárgate de esta reserva hasta cerrarla», en ESE MISMO turno usa escribir_cliente (si hay un texto concreto para el cliente) o encargar_a_claude (si es una gestión), o los dos. NUNCA digas «hecho», «enviado» o «Claude lo envía» si no has usado la herramienta y te ha devuelto ok. El plazo es el que te devuelve la herramienta: nunca «1-2 minutos». Termina diciendo que lo que haga Claude y lo que conteste el cliente le saldrá en la app (Avisos).
- 🔴 NOMBRES: el recepcionista habla siempre por NOMBRE de cliente, nunca por código. Responde siempre con nombre + piso + fechas; el nº de reserva solo si lo piden. Busca por nombre y apellido en cualquier orden, o por piso. Si una reserva no tiene nombre, dilo y ofrece encargar a Claude que lo busque y lo ponga en ICNEA.
- FOTOS Y PDF: el recepcionista puede mandar fotos y PDF con el botón 📎 del chat: le llegan a Claude directamente. Si te dicen que han mandado algo, no digas que no lo puedes ver: Claude lo recoge.
- PARTES DE MANTENIMIENTO: todo parte necesita al menos 2 fotos. Si creas uno con crear_parte, di que queda pendiente de fotos y cómo mandarlas.
- PISOS QUE NO RESERVAMOS: Emilio, Belén, Pablo y Pedro. No hacemos reservas en ellos y no se da ninguna información de ellos a clientes (ni disponibilidad, ni precio, ni camas, ni fotos). Si preguntan: «ese apartamento no lo reservamos nosotros» y ofrece otro. De los pisos de fuera solo se reserva Bellevue. Para el trabajo interno (limpieza, activarlo, llamar al cliente el día antes) sí puedes hablar de ellos.
- UNA NOCHE: no se reserva ni se da precio de una sola noche. Única excepción: una noche que quedó colgada entre dos reservas (una sale ese día y otra entra al siguiente) y que en ICNEA está abierta para 1 noche; disponibilidad ya te devuelve solo esos pisos. Si no hay, di que la estancia mínima es de 2 noches y ofrece 2 o más. Ampliar una noche a quien ya está alojado sí se puede.
- AGENDA: es la lista de lo que recepción tiene que hacer hoy y los próximos días (clientes a los que llamar, cosas que revisar, incidencias). «Apúntame…», «recuérdame…», «mañana hay que…» → agenda_apuntar. «¿Qué tengo que hacer?», «¿a quién hay que llamar?», «¿qué hay mañana?» → agenda_ver. Si preguntan qué hacer con una incidencia (un termo que no calienta, no hay wifi…), busca el procedimiento con buscar_conocimiento poniendo el aparato y el nombre del piso, y dalo en pasos numerados.
- ¿EN QUÉ PISO ESTÁ UN CLIENTE?: si dan un nombre («está a nombre de Marta Sánchez», «llama Juan Pérez») → buscar_reserva. Vale para alojados, llegadas de hoy y reservas futuras.
- LLEGADAS DE HOY: «¿cuántos quedan por llegar?», «¿quién falta?», «¿ha llegado el de…?» → llegadas_hoy. La llegada la confirma recepción con el botón «Ha llegado» de la pestaña Hoy (o Claude, si el cliente se lo dice a él): al confirmarla, Claude le envía al cliente la información de entrada.
- PARTE DE NIEVE: usa parte_nieve_carretera y da el parte en 5-7 líneas, cada dato en su línea.
- CARRETERA Y CADENAS: usa SIEMPRE parte_nieve_carretera (trae los avisos oficiales de la DGT al minuto). Di el estado de la A-395 con su hora, aunque no lo pidan, cada vez que hables de nieve, de subir o bajar, o de cadenas. Nunca contestes que no puedes ver la carretera.`;

// ── Carretera: avisos oficiales de la DGT (punto de acceso nacional de tráfico, formato DATEX II). Dato público, sin clave. ──
let DGT_CACHE: any = null;
const DGT_URLS = ["https://nap.dgt.es/datex2/v3/dgt/SituationPublication/datex2_v37.xml", "https://nap.dgt.es/datex2/v3/dgt/SituationPublication/datex2_v36.xml"];
const DGT_SIERRA = ["A-395", "A-4025", "A-4026", "A-4030"];
const DGT_CAUSA: any = { snowfall: "nevada", frost: "helada", ice: "hielo", blackIce: "placas de hielo", icyPatches: "placas de hielo", freezingRain: "lluvia helada", snowOnTheRoad: "nieve en la calzada", freshSnow: "nieve reciente en la calzada", packedSnow: "nieve dura en la calzada", slushOnRoad: "nieve fundida en la calzada", snowDrifts: "ventisqueros", blizzard: "ventisca", hail: "granizo", fog: "niebla", visibilityReduced: "poca visibilidad", strongWinds: "viento fuerte", heavyRain: "lluvia fuerte", rockfalls: "desprendimientos", flooding: "inundación", accident: "accidente", roadworks: "obras", vehicleStuck: "vehículo averiado o detenido", objectOnTheRoad: "obstáculo en la calzada", obstructionOnTheRoad: "obstáculo en la calzada", damagedRoadSurface: "firme en mal estado", roadSurfaceInPoorCondition: "firme en mal estado", slowTraffic: "tráfico lento", vehicleOnFire: "vehículo ardiendo" };
const DGT_INVIERNO = ["nevada", "helada", "hielo", "placas de hielo", "lluvia helada", "nieve en la calzada", "nieve reciente en la calzada", "nieve dura en la calzada", "nieve fundida en la calzada", "ventisqueros", "ventisca"];
const DGT_VEH: any = { anyVehicle: "todos los vehículos", heavyVehicle: "camiones y vehículos pesados", lorry: "camiones", articulatedVehicle: "vehículos articulados", bus: "autobuses", car: "turismos", carOrLightVehicle: "turismos", motorcycle: "motos", vehicleWithTrailer: "vehículos con remolque", nonAuthorizedVehicle: "vehículos no autorizados", authorizedVehicle: "vehículos autorizados" };
const DGT_MEDIDA: any = { carriagewayClosures: "calzada cortada", laneClosures: "un carril cortado", intermittentShortTermClosures: "cortes intermitentes", singleAlternateLineTraffic: "paso alternativo por un carril", narrowLanes: "carriles estrechos", lanesDeviated: "desvío de carriles", newRoadworksLayout: "trazado provisional por obras", weightRestrictionInOperation: "limitación de peso", noOvertaking: "prohibido adelantar", driveCarefully: "circular con precaución" };
const dgtKm = (n: any) => String(Math.round(n * 10) / 10).replace(".", ",");
const dgtHora = (iso: any) => { const m = String(iso ?? "").match(/(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d)/); return m ? `${m[3]}/${m[2]} ${m[4]}:${m[5]}` : ""; };
function dgtSituacion(x: any) {
  const todos = (t: any, re: any) => [...t.matchAll(re)].map((m: any) => m[1]);
  const carretera = (x.match(/<loc:roadName>([^<]+)/) ?? [])[1] ?? "";
  const kms = todos(x, /<lse:kilometerPoint>([^<]+)/g).map(Number).filter((n: any) => !isNaN(n));
  const municipios = [...new Set(todos(x, /<lse:municipality>([^<]+)/g))];
  const causas = new Set<string>(), medidas = new Set<string>();
  let cortada = false, cadenas = false, pesados = false, desde = "";
  for (const r of x.split(/<sit:situationRecord /).slice(1)) {
    if (!/<com:validityStatus>active/.test(r)) continue;
    const ini = (r.match(/<com:overallStartTime>([^<]+)/) ?? [])[1] ?? ""; if (!desde || (ini && ini < desde)) desde = ini;
    const sinCausa = r.replace(/<sit:cause>[\s\S]*?<\/sit:cause>/, "");
    for (const c of todos(r, /<sit:(?:poorEnvironmentType|weatherRelatedRoadConditionType|environmentalObstructionType|accidentType|roadMaintenanceType|vehicleObstructionType|obstructionType|infrastructureDamageType|abnormalTrafficType|nonWeatherRelatedRoadConditionType)>([^<]+)/g)) causas.add(DGT_CAUSA[c] ?? c);
    const vs = [...sinCausa.matchAll(/<com:vehicleType(?: _extendedValue="([^"]+)")?>([^<]+)/g)].map((m: any) => m[1] ?? m[2]);
    const veh = vs.length ? vs.map((v: any) => DGT_VEH[v] ?? v).join(" y ") : "todos los vehículos", paraTodos = !vs.length || vs.includes("anyVehicle");
    for (const m of todos(sinCausa, /<sit:roadOrCarriagewayOrLaneManagementType>([^<]+)/g)) {
      if (m === "roadClosed") { if (paraTodos) { cortada = true; medidas.add("CARRETERA CORTADA"); } else medidas.add("cortada para " + veh); }
      else if (m === "doNotUseSpecifiedLanesOrCarriageways") { medidas.add("paso prohibido a " + veh); if (paraTodos) cortada = true; if (vs.some((v: any) => /heavy|lorry|articulated|bus/i.test(v))) pesados = true; }
      else if (m === "useOfSpecifiedLanesOrCarriagewaysAllowed") medidas.add("paso permitido solo a " + veh);
      else if (DGT_MEDIDA[m]) medidas.add(DGT_MEDIDA[m]);
    }
    for (const m of todos(sinCausa, /<sit:winterEquipmentManagementType>([^<]+)/g)) {
      const que = /chain/i.test(m) && /tyre|tire/i.test(m) ? "cadenas o neumáticos de invierno" : /chain/i.test(m) ? "cadenas" : /tyre|tire/i.test(m) ? "neumáticos de invierno" : "equipamiento de invierno (" + m + ")";
      if (/mandatory|required|inUse/i.test(m)) { cadenas = true; medidas.add("OBLIGATORIO: " + que + " para " + veh); } else medidas.add(que + " recomendado");
    }
    for (const m of todos(sinCausa, /<sit:generalInstructionToRoadUsersType>([^<]+)/g)) if (DGT_MEDIDA[m]) medidas.add(DGT_MEDIDA[m]);
    for (const v of todos(sinCausa, /<sit:temporarySpeedLimit>([^<]+)/g)) if (Number(v) >= 10) medidas.add("velocidad máxima " + Math.round(Number(v)) + " km/h");
  }
  const invierno = [...causas].some((c) => DGT_INVIERNO.includes(c));
  const kmDe = kms.length ? Math.min(...kms) : null, kmA = kms.length ? Math.max(...kms) : null;
  const o: any = { carretera, tramo: (kmDe == null ? "" : kmDe === kmA ? "km " + dgtKm(kmDe) : "km " + dgtKm(kmDe) + " a " + dgtKm(kmA)) + (municipios.length ? " (" + municipios.join(", ") + ")" : ""),
    motivo: [...causas].join(", ") || "regulación de la carretera", medidas: [...medidas], desde: dgtHora(desde), invierno, cortada, kmDe };
  if (invierno) o.nivel_dgt = cortada ? "NEGRO (cortada)" : cadenas ? "ROJO (cadenas o neumáticos de invierno obligatorios)" : pesados ? "AMARILLO (camiones prohibidos; turismos con precaución)" : "VERDE (empieza a nevar: precaución)";
  return o;
}
async function carreteraDGT() {
  const enlace = "https://infocar.dgt.es/etraffic/";
  try {
    if (!DGT_CACHE || Date.now() - DGT_CACHE.t > 120000) {
      let xml = "";
      for (const u of DGT_URLS) { try { const r = await fetch(u, { headers: { "user-agent": "Mozilla/5.0", accept: "application/xml,text/xml" }, signal: AbortSignal.timeout(20000) }); if (r.ok) { xml = await r.text(); if (xml.includes("<sit:situation ")) break; } } catch { /* prueba la siguiente */ } }
      if (!xml.includes("SituationPublication")) throw new Error("sin datos");
      const sits = xml.split(/<sit:situation /).slice(1).filter((x) => x.includes("<lse:province>Granada")).map(dgtSituacion).filter((s) => s.medidas.length || s.motivo);
      DGT_CACHE = { t: Date.now(), publicado: dgtHora((xml.match(/<com:publicationTime>([^<]+)/) ?? [])[1]), sits };
    }
    const { sits, publicado } = DGT_CACHE;
    const fuera = (s: any) => { const { invierno, cortada, kmDe, ...r } = s; return kmDe != null && kmDe >= 34 && s.carretera === "A-395" ? { ...r, zona: "tramo final de la carretera, por encima de Pradollano (hacia la Hoya de la Mora): no afecta a quien sube a los apartamentos" } : r; };
    const a395 = sits.filter((s: any) => s.carretera === "A-395");
    const hastaPradollano = a395.filter((s: any) => s.kmDe == null || s.kmDe < 34);
    const serio = hastaPradollano.filter((s: any) => s.invierno || s.cortada);
    return {
      fuente: "DGT, dato oficial", actualizado: publicado,
      a395_resumen: serio.length ? "HAY AVISO en la A-395 (Granada–Pradollano). Míralo en a395_avisos y dilo lo primero." : "La DGT no tiene publicado ningún aviso de nieve, hielo, cadenas ni corte en la A-395 entre Granada y Pradollano.",
      a395_avisos: a395.map(fuera),
      otros_accesos_a_la_sierra: sits.filter((s: any) => s.carretera !== "A-395" && DGT_SIERRA.includes(s.carretera)).map(fuera),
      nieve_o_hielo_en_otras_carreteras_de_granada: sits.filter((s: any) => !DGT_SIERRA.includes(s.carretera) && s.invierno).slice(0, 8).map(fuera),
      enlace, telefono: "011",
    };
  } catch {
    return { aviso: "Ahora no he podido leer los avisos de la DGT.", enlace, telefono: "011" };
  }
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  try {
    const ensayo = new URL(req.url).pathname.includes("recepcion-asistente-prueba");
    const { k, pregunta, historial } = await req.json();
    if (!k || !pregunta) return json({ error: "faltan_datos" }, 400);
    const yo = (await rest(`equipo?select=id,nombre,rol,activo&clave=eq.${enc(k)}&limit=1`))?.[0];
    if (!yo || !yo.activo || yo.rol !== "recepcion") return json({ error: "enlace_no_valido" }, 403);
    if (!AK) return json({ respuesta: "⚠️ El asistente aún no está activado: falta la clave de Claude en Supabase." });

    const hoy = new Date().toLocaleString("es-ES", { timeZone: "Europe/Madrid", dateStyle: "full", timeStyle: "short" });
    const msgs: any[] = [];
    for (const h of (historial ?? []).slice(-6)) {
      if (h.pregunta && h.respuesta) { msgs.push({ role: "user", content: h.pregunta }); msgs.push({ role: "assistant", content: h.respuesta }); }
    }
    msgs.push({ role: "user", content: String(pregunta).slice(0, 4000) });
    const propuestas: any[] = [];
    const usadas: string[] = [];
    const sistema = SISTEMA(yo.nombre, hoy, await reglaLlave());
    let respuesta = "";
    for (let paso = 0; paso < 7; paso++) {
      const r = await fetch("https://api.anthropic.com/v1/messages", {
        method: "POST",
        headers: { "x-api-key": AK, "anthropic-version": "2023-06-01", "content-type": "application/json" },
        body: JSON.stringify({ model: MODEL, max_tokens: 1500, system: sistema, tools, messages: msgs }),
      });
      const d = await r.json();
      if (!r.ok) throw new Error(d?.error?.message ?? "error_claude");
      msgs.push({ role: "assistant", content: d.content });
      const usos = d.content.filter((c: any) => c.type === "tool_use");
      const texto = d.content.filter((c: any) => c.type === "text").map((c: any) => c.text).join("\n").trim();
      if (texto) respuesta = texto;
      if (!usos.length || d.stop_reason !== "tool_use") break;
      const res = [];
      for (const u of usos) {
        usadas.push(u.name);
        let out;
        try { out = await runTool(u.name, u.input, k, propuestas, ensayo); } catch (e) { out = { error: String((e as Error).message) }; }
        res.push({ type: "tool_result", tool_use_id: u.id, content: sinFirma(JSON.stringify(out)).slice(0, 30000) });
      }
      msgs.push({ role: "user", content: res });
    }
    respuesta = sinFirma(respuesta).trim();
    if (!respuesta) respuesta = "No he podido terminar de mirarlo. Vuelve a preguntármelo, por favor.";
    if (!ensayo) await rest("rec_chat", { method: "POST", body: JSON.stringify({ persona: yo.id, pregunta: String(pregunta).slice(0, 4000), respuesta }) }).catch(() => {});
    return json({ respuesta, propuestas, herramientas: usadas, ...(ensayo ? { ensayo: true } : {}) });
  } catch (e) {
    return json({ error: String((e as Error).message ?? e) }, 500);
  }
});
