// Conversaciones de WhatsApp: ver, contestar a mano y parar a Claudia. Entra con usuario, contraseña y segundo paso (Supabase Auth).
// No usa enlaces personales ni librerías de terceros. Todo texto que se pinta pasa por esc(). Con ?demo=1 enseña datos inventados y no se conecta.
(function () {
  "use strict";
  var DENTRO = window.parent !== window, VISTO = !DENTRO, NPER = 0;   // dentro de Recepción o del panel
  var V = "2027-01-02-w15", CFG = window.LOTO, DEMO = /[?&]demo=1(&|$)/.test(location.search), GUARDA = "loto_wa", DURA = 30 * 24 * 3600000;
  var S = null, L = null, C = null, E = null, TACH = false, ID = null, FACTOR = null, FIL = "todas", ULT = "", ULTC = "", BORR = {}, FOTOS = {}, BAJA = {}, FALLO = {}, COLA = [], BAJANDO = 0, VE = null, ADJ = {}, GRAB = null, PREP = null, ENV = false, T = 0, desde = 0, renueva = null;
  var ERR = { sin_sesion: "La sesión ha caducado. Vuelve a entrar.", sin_permiso: "Esta cuenta no está dada de alta en Recepción.", solo_administracion: "Esto solo lo puede hacer Chio.",
    fuera_de_24h: "Han pasado más de 24 horas desde su último mensaje. WhatsApp no deja escribirle hasta que escriba otra vez.", claudia_enviando: "Claudia está enviando una respuesta ahora mismo. Espera unos segundos y mira lo que ha dicho.",
    demasiados: "Demasiados mensajes seguidos. Espera un minuto.", sin_configurar: "El envío de WhatsApp no está configurado.", rechazado: "WhatsApp no ha aceptado el mensaje. No se ha enviado.",
    reserva_no_existe: "Esa reserva ya no está. Búscala otra vez.", sin_texto: "De ese piso no hay datos para enviar.", no_es_hoy: "Solo se puede marcar mientras dura su estancia.",
    sin_respuesta: "WhatsApp no ha contestado y puede que el mensaje haya salido. Míralo antes de repetirlo.", sin_conexion: "No hay conexión. Inténtalo otra vez.",
    archivo_no_valido: "Ese archivo no se puede enviar. Valen PDF, fotos, vídeos y notas de voz.", archivo_grande: "El archivo pesa demasiado: como mucho, 12 MB.", archivo_rechazado: "WhatsApp no ha aceptado el archivo. No se ha enviado nada.", pie_largo: "Con un archivo, el texto puede tener como mucho 1.000 letras. Envíalo aparte.",
    se_cierra_en_mantenimiento: "Esta avería se tacha sola cuando mantenimiento la termina en su app.", escalada_no_existe: "Ese aviso ya no está.", no_se_puede_reabrir: "Este aviso se cerró en su app y no se puede volver a abrir aquí." };
  var GR = [["estafa", "🚨 Posible estafa"], ["chio", "💶 Decide Chio"], ["contestar", "✍️ Hay que contestar a mano"], ["recepcion", "🔑 Recepción"], ["mantenimiento", "🔧 Mantenimiento"], ["limpieza", "🧺 Limpieza"], ["claude", "📄 Oficina"]];
  var AV = { averia: "Avería", recepcion: "Recepción", limpieza: "Limpieza", chio: "Lo decide Chio", claude: "Oficina", hora_llegada: "Hora de llegada", hora_salida: "Hora de salida" };
  function $(i) { return document.getElementById(i); }
  function esc(s) { return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) { return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]; }); }
  function hm(t) { return new Date(t).toLocaleTimeString("es-ES", { hour: "2-digit", minute: "2-digit", timeZone: "Europe/Madrid" }); }
  function dia(t) { return new Date(t).toLocaleDateString("sv-SE", { timeZone: "Europe/Madrid" }); }
  function dd(f) { var p = String(f).split("-"); return +p[2] + " de " + ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"][p[1] - 1]; }
  function cuando(t) { var d = dia(t), h = dia(Date.now()); return d === h ? hm(t) : d === dia(Date.now() - 86400000) ? "ayer" : dd(d); }
  function toast(t) { var d = $("toast"); d.textContent = t; d.hidden = false; try { d.hidePopover(); d.showPopover(); } catch (e) { /* navegador antiguo: se ve igual, salvo encima de la ficha */ } clearTimeout(T); T = setTimeout(function () { $("toast").hidden = true; }, 5000); }

  // ───── sesión ─────
  // La entrada a medias (contraseña sin código) se guarda aparte y solo en esta pestaña: así nunca pisa ni borra la sesión buena de las demás.
  var MEDIAS = "loto_wa_medias", PROV = false;
  function leida() { try { var g = JSON.parse(localStorage.getItem(GUARDA) || "null"); return g && g.s && Date.now() - g.d < DURA ? g : null; } catch (e) { return null; } }
  function guardar(s, medias) {
    var mia = S && S.r, eraProv = PROV; PROV = !!(s && medias);
    if (s && !desde) desde = Date.now();
    S = s ? { a: s.access_token || s.a, r: s.refresh_token || s.r, c: s.c || Date.now() + (s.expires_in || 3600) * 1000 } : null; if (!S) desde = 0;
    try { if (PROV) sessionStorage.setItem(MEDIAS, JSON.stringify({ s: S, d: desde })); else sessionStorage.removeItem(MEDIAS);
      if (S && !PROV) localStorage.setItem(GUARDA, JSON.stringify({ s: S, d: desde })); else if (!S && !eraProv && mia) { var g = leida(); if (!g || g.s.r === mia) localStorage.removeItem(GUARDA); } } catch (e) {}
  }
  // Si otra pestaña (o Recepción, o el panel) ya ha entrado, esta la aprovecha sin volver a pedir nada.
  function aprovecha() { var g = leida(); if (!g || (S && !PROV) || (S && g.s.r === S.r)) return false; try { sessionStorage.removeItem(MEDIAS); } catch (e) {} PROV = false; S = g.s; desde = g.d; paso("pEspera"); cargar(); return true; }
  window.addEventListener("storage", function (e) { if (e.key === GUARDA && !DEMO) aprovecha(); });
  document.addEventListener("visibilitychange", function () { if (!document.hidden && !DEMO && (!S || PROV)) aprovecha(); });
  async function llamar(ruta, cuerpo, metodo) {
    var F = cuerpo instanceof FormData, h = { apikey: CFG.anon }, r; if (!F) h["Content-Type"] = "application/json"; if (S) h.Authorization = "Bearer " + S.a;
    try { r = await fetch(CFG.url + ruta, { method: metodo || "POST", headers: h, body: cuerpo === undefined ? undefined : F ? cuerpo : JSON.stringify(cuerpo) }); }
    catch (e) { throw { codigo: "sin_conexion" }; }
    if (r.ok && /^(image|audio|video)\/|^application\/(pdf|octet-stream)/.test(r.headers.get("content-type") || "")) return r.blob();
    var t = await r.text(), j = null; try { j = t ? JSON.parse(t) : null; } catch (e) {}
    if (r.ok) return j;
    throw { codigo: (j && (j.message || j.error_code || (typeof j.error === "string" && j.error))) || "error", estado: r.status };
  }
  function auth(r, c, m) { return llamar("/auth/v1" + r, c, m); }
  // Con dos pestañas abiertas solo renueva una; la otra aprovecha lo que la primera ha guardado.
  async function renovar() {
    try { var g = JSON.parse(localStorage.getItem(GUARDA) || "null"); if (S && !PROV && g && g.s && g.s.c > S.c) { S = g.s; desde = g.d; } } catch (e) {}
    if (!S || S.c - Date.now() > 120000) return;
    try { var s = await auth("/token?grant_type=refresh_token", { refresh_token: S.r }); if (S) guardar(s, PROV); }
    catch (e) { throw { codigo: e.estado >= 400 && e.estado < 500 && e.estado !== 429 ? "sin_sesion" : "sin_conexion" }; }
  }
  async function fresca() {
    if (DEMO || !S) return;
    if (Date.now() - desde > DURA) throw { codigo: "sin_sesion" };
    if (S.c - Date.now() > 120000) return;
    if (!renueva) renueva = (navigator.locks ? navigator.locks.request("loto_wa_renueva", renovar) : renovar()).finally(function () { renueva = null; });
    await renueva;
  }
  async function rpc(f, a) { if (DEMO) return demo(f, a || {}); await fresca(); return llamar("/rest/v1/rpc/" + f, a || {}); }
  async function funcion(c) { if (DEMO) return demo("enviar", c); await fresca(); return llamar("/functions/v1/whatsapp-enviar", c); }
  function paso(id) { $("pEspera").textContent = "Cargando…"; ["pLogin", "pAlta", "pCod", "pEspera"].forEach(function (p) { $(p).hidden = p !== id; }); $("gate").hidden = false; $("app").hidden = true; }
  async function salir(aviso) {
    if (S && !DEMO) { try { await auth("/logout?scope=local", {}); } catch (e) {} }
    try { sessionStorage.removeItem("loto_wa_vuelta"); } catch (e) {} guardar(null); L = C = E = ID = FACTOR = null; ULT = ULTC = ""; BORR = {}; Object.keys(FOTOS).forEach(function (k) { if (FOTOS[k].u) URL.revokeObjectURL(FOTOS[k].u); }); FOTOS = {}; FALLO = {}; COLA = []; cerrarVisor(); cierraFicha(); pararGrabar(true); Object.keys(ADJ).forEach(quitarAdj);
    $("lista").innerHTML = ""; $("msgs").innerHTML = ""; $("cab").innerHTML = ""; $("pend").innerHTML = ""; $("txt").value = ""; $("app").classList.remove("abierto");
    ["iPass", "iCod", "iAlta", "qrSec"].forEach(function (i) { if (i === "qrSec") $(i).textContent = ""; else $(i).value = ""; }); $("qr").removeAttribute("src"); $("eLogin").textContent = typeof aviso === "string" ? aviso : ""; paso("pLogin");
  }
  async function entrar(ev) {
    ev.preventDefault(); var m = $("iMail").value.trim(), p = $("iPass").value; $("eLogin").textContent = "";
    if (!m || !p) { $("eLogin").textContent = "Escribe tu correo y tu contraseña."; return; }
    $("bLogin").disabled = true;
    try { var nueva = await auth("/token?grant_type=password", { email: m, password: p }); desde = 0; guardar(nueva, true); $("iPass").value = ""; await segundo(); }
    catch (e) { guardar(null); paso("pLogin"); $("eLogin").textContent = e.codigo === "sin_conexion" ? ERR.sin_conexion : e.estado === 429 ? "Demasiados intentos. Espera unos minutos." : "Correo o contraseña incorrectos."; }
    $("bLogin").disabled = false;
  }
  // Supabase manda el cuadro como SVG suelto: hay que convertirlo en imagen.
  function imagenQr(q) { q = String(q || ""); return /^data:/.test(q) ? q : "data:image/svg+xml;charset=utf-8," + encodeURIComponent(q); }
  async function segundo() {
    paso("pEspera");
    var u = await auth("/user", undefined, "GET"), fs = (u && u.factors) || [], ok = fs.filter(function (f) { return f.factor_type === "totp" && f.status === "verified"; })[0];
    if (ok) { FACTOR = ok.id; $("eCod").textContent = ""; paso("pCod"); $("iCod").focus(); return; }
    for (var i = 0; i < fs.length; i++) { try { await auth("/factors/" + fs[i].id, undefined, "DELETE"); } catch (e) {} }
    var a = await auth("/factors", { factor_type: "totp", friendly_name: "Loto " + Date.now() });
    FACTOR = a.id; $("qr").src = imagenQr(a.totp.qr_code); $("qrSec").textContent = a.totp.secret; $("eAlta").textContent = ""; paso("pAlta");
  }
  async function verificar(campo, aviso, boton) {
    var c = $(campo).value.replace(/\D/g, ""); $(aviso).textContent = "";
    if (c.length !== 6) { $(aviso).textContent = "El código tiene 6 cifras."; return; }
    $(boton).disabled = true;
    try {
      var r = await auth("/factors/" + FACTOR + "/challenge", {});
      var nueva = await auth("/factors/" + FACTOR + "/verify", { challenge_id: r.id, code: c }); desde = 0; guardar(nueva); $(campo).value = ""; $("qr").removeAttribute("src"); $("qrSec").textContent = ""; await cargar();
    } catch (e) { $(aviso).textContent = e.codigo === "sin_conexion" ? ERR.sin_conexion : "Código incorrecto o caducado. Espera al siguiente."; }
    $(boton).disabled = false;
  }
  function malo(e, callado) {
    if (e.codigo === "falta_segundo_paso") { segundo().catch(function (x) { if (x && x.codigo === "sin_conexion") { setTimeout(function () { if (S && !document.hidden) cargar(true); }, 5000); return; } salir(ERR.sin_sesion); }); return; }
    if (e.codigo !== "sin_permiso" && (e.codigo === "sin_sesion" || e.estado === 401)) { var otra = leida(); if (otra && S && !PROV && otra.s.r !== S.r) { S = otra.s; desde = otra.d; setTimeout(function () { if (S) cargar(true); }, 300); return; } }
    if (e.codigo === "sin_permiso" || e.codigo === "sin_sesion" || e.estado === 401) { salir(ERR[e.codigo] || ERR.sin_sesion); return; }
    if (!L) { paso("pEspera"); $("pEspera").textContent = "No hay conexión. Lo vuelvo a intentar solo…"; setTimeout(function () { if (!L && S) cargar(); }, 5000); return; }
    if (callado) $("sub").textContent = "Sin conexión. Lo que ves puede no estar al día."; else toast(ERR[e.codigo] || "No se ha podido hacer. Inténtalo otra vez.");
  }

  // ───── datos ─────
  async function cargar(callado) {
    try { var dos = await Promise.all([rpc("wa_panel_lista"), rpc("wa_panel_escaladas")]); if (!S && !DEMO) return; L = dos[0]; E = dos[1]; $("gate").hidden = true; $("app").hidden = false; pintaLista(); if (ID && VISTO) await abrir(ID, true); }
    catch (e) { malo(e, callado); }
  }
  async function abrir(id, sigue) {
    if (!sigue) { ID = id; C = null; ULTC = ""; $("app").classList.add("abierto"); $("pend").innerHTML = ""; $("cab").hidden = true; $("pie").hidden = true; $("msgs").innerHTML = '<p class="vacio">Cargando…</p>'; pararGrabar(true); $("txt").value = BORR[id] || ""; alto(); pintaAdj(); pintaLista(true); }
    var c = await rpc("wa_panel_chat", { p_contacto: id }); if (ID !== id) return; C = c; pintaChat(!sigue);
    var f = L && L.chats.filter(function (x) { return x.id === id; })[0]; if (f && f.sin_leer) { f.sin_leer = 0; pintaLista(true); }
  }

  // ───── pintar ─────
  function pintaLista(fuerza) {
    var q = $("q").value.trim().toLowerCase(), av = E.avisos.filter(function (x) { return !x.cerrada; }), per = L.chats.filter(function (c) { return c.persona; }).length + av.length;
    $("sub").textContent = L.yo + " · actualizado a las " + hm(Date.now());
    var k = JSON.stringify([L.chats, E, TACH, L.parada, L.prueba, q, FIL, ID]); if (!fuerza && k === ULT) return; ULT = k;
    $("bTodo").hidden = !L.admin; $("bTodo").textContent = L.parada ? "Que siga Claudia" : "Parar a Claudia"; $("bTodo").className = "bt " + (L.parada ? "v" : "r");
    $("cintas").innerHTML = (DEMO ? '<div class="cinta">Demostración: los clientes y mensajes son inventados.</div>' : L.prueba ? '<div class="cinta">En prueba, con el número de pruebas de Meta. El 682 sigue con UpMarket.</div>' : "") + (L.parada ? '<div class="cinta r">Claudia está parada en todas las conversaciones. Contestáis vosotros.</div>' : "");
    $("fil").innerHTML = [["todas", "Todas"], ["escaladas", "Escaladas" + (per ? " · " + per : "")]].map(function (f) { return '<button data-f="' + f[0] + '" aria-pressed="' + (FIL === f[0]) + '"' + (FIL === f[0] ? ' class="on"' : "") + ">" + f[1] + "</button>"; }).join("");
    NPER = per; avisa();
    document.title = (per ? "(" + per + ") " : "") + "WhatsApp · Loto";
    if (FIL === "escaladas") { pintaEscaladas(q, av); return; }
    var v = L.chats.filter(function (c) { return (!q || [c.nombre, c.titular, c.telefono, c.piso].join(" ").toLowerCase().indexOf(q) >= 0); });
    $("lista").innerHTML = v.length ? v.map(function (c) {
      return '<button class="ch' + (c.id === ID ? " on" : "") + '" data-c="' + (+c.id) + '"><span class="l1"><b>' + esc(quien(c)) + "</b><time>" + cuando(c.ts) + '</time></span><div class="l2">' + (c.suyo ? "" : "↪ ") + esc(corto(c)) + "</div>" +
        (c.persona ? '<span class="tg r">Os espera</span>' : c.espera ? '<span class="tg w">Claudia está contestando</span>' : "") + (c.parado && !L.parada ? '<span class="tg w">Claudia parada</span>' : "") + (c.piso ? '<span class="tg p">' + esc(c.piso) + " · " + dd(c.llegada) + " al " + dd(c.salida) + "</span>" + (c.mas ? '<span class="tg p">+' + (+c.mas) + (c.mas > 1 ? " pisos" : " piso") + "</span>" : "") + (c.dentro ? '<span class="tg g">✓ Dentro</span>' : "") : '<span class="tg">Sin reserva</span>') + (c.sin_leer ? '<span class="tg g">' + (+c.sin_leer) + (c.sin_leer > 1 ? " nuevos" : " nuevo") + "</span>" : "") + "</button>";
    }).join("") : '<p class="vacio">' + (q ? "No hay nadie con ese nombre, teléfono o piso." : "Todavía no ha escrito nadie.") + "</p>";
  }
  function quien(x) { return x.titular || x.nombre || (x.telefono ? "+" + x.telefono : "Cliente"); }
  function hace(t) { var m = Math.max(0, Math.round((Date.now() - new Date(t)) / 60000)); return m < 60 ? "hace " + m + " min" : m < 1440 ? "hace " + Math.floor(m / 60) + " h" : "hace " + Math.floor(m / 1440) + (m < 2880 ? " día" : " días"); }
  function puede(x) { return x.grupo === "chio" || x.grupo === "estafa" ? L.admin : x.grupo !== "mantenimiento" || x.prueba; }
  function pintaEscaladas(q, av) {
    var ok = function (x) { return !q || [x.nombre, x.telefono, x.piso].concat(x.textos || []).join(" ").toLowerCase().indexOf(q) >= 0; }, h = "", n = 0;
    GR.forEach(function (g) {
      var l = (g[0] === "contestar" ? L.chats.filter(function (c) { return c.persona; }).map(function (c) { return { contacto: c.id, titular: c.titular, nombre: c.nombre, telefono: c.telefono, piso: c.piso, ts: c.ts, textos: [corto(c)], espera: true }; }) : av.filter(function (x) { return x.grupo === g[0]; })).filter(ok);
      if (!l.length) return; n += l.length;
      h += '<h2 class="gr">' + g[1] + " · " + l.length + "</h2>" + l.map(function (x) { return ficha(x); }).join("");
    });
    if (!n) h = '<p class="vacio">' + (q ? "No hay nada pendiente con ese nombre, teléfono o piso." : "No hay nada pendiente ✅") + "</p>";
    var esp = {}; L.chats.forEach(function (c) { if (c.persona) esp[c.id] = 1; });
    var t = E.avisos.filter(function (x) { return x.cerrada; }).concat(E.contestadas.filter(function (x) { return !esp[x.contacto]; }).map(function (x) { return { contacto: x.contacto, nombre: x.nombre, telefono: x.telefono, cerrada: x.ts, por: x.por, grupo: "contestar", textos: ["Contestado a mano"] }; })).filter(ok).sort(function (a, b) { return b.cerrada > a.cerrada ? 1 : -1; });
    if (t.length) h += '<button class="gr sol" data-a="tachadas" aria-expanded="' + TACH + '">' + (TACH ? "▾" : "▸") + " Solucionadas · " + t.length + "</button>" + (TACH ? t.map(function (x) { return ficha(x); }).join("") : "");
    $("lista").innerHTML = h;
  }
  function ficha(x) {
    var g = GR.filter(function (y) { return y[0] === x.grupo; })[0], u = x.textos[x.textos.length - 1];
    return '<div class="es' + (x.cerrada ? " ok" : x.urgente ? " ur" : "") + (x.contacto === ID ? " on" : "") + '"><button class="ab" data-c="' + (+x.contacto) + '"><span class="l1"><b>' + esc(quien(x)) + "</b><time>" + (x.cerrada ? cuando(x.cerrada) : hace(x.ts)) + '</time></span><span class="tx">' + esc(x.textos[0]) + (x.textos.length > 1 ? "<br>↳ " + esc(u) : "") + "</span>" +
      (x.cerrada ? '<span class="tg g">' + (x.por ? "Solucionado por " + esc(x.por) : "Solucionado") + "</span>" : "") + (x.cerrada && g ? '<span class="tg">' + g[1] + "</span>" : "") + (!x.cerrada && x.urgente ? '<span class="tg r">Urgente</span>' : "") + (x.piso ? '<span class="tg">' + esc(x.piso) + "</span>" : "") + (x.prueba ? '<span class="tg w">De prueba</span>' : "") + (!x.cerrada && x.sale_a && new Date(x.sale_a) > Date.now() ? '<span class="tg w">Le llega al técnico a las ' + hm(x.sale_a) + "</span>" : "") + "</button>" +
      (x.espera || (x.cerrada && !x.a_mano) ? "" : x.cerrada ? (x.grupo !== "chio" && x.grupo !== "estafa" || L.admin ? '<button class="bt" data-e="' + (+x.id) + '" data-q="reabrir">Deshacer</button>' : "") : puede(x) ? '<button class="bt v" data-e="' + (+x.id) + '" data-q="solucionar">✓ Solucionado</button>' : '<span class="sola">' + (x.grupo === "mantenimiento" ? "Se tacha sola cuando mantenimiento la termina." : "La cierra Chio.") + "</span>") + "</div>";
  }
  function tapa(t) { return String(t || "").replace(/\[\[(INSTRUCCIONES|WIFI|GUEST_APP)(?::([^\]]+))?\]\]/g, function (m, q, p) { p = p ? " de " + p : " de su piso"; return q === "WIFI" ? "📶 Red y contraseña del wifi" + p + " (no se enseñan aquí)" : q === "GUEST_APP" ? "🔗 Enlace de la Guest App" + p : "📍 Instrucciones de llegada" + p + " (el código no se enseña aquí)"; }); }
  function corto(c) { var t = tapa(c.texto); return !t ? "[" + c.tipo + "]" : t.replace(/^\[imagen\]?/, "📷 Foto").replace(/^\[audio\]?/, "🎤 Nota de voz").replace(/^\[vídeo\]?/, "🎬 Vídeo").replace(/^\[documento\]?/, "📄 Documento:").replace(/:$/, ""); }
  function nombreDe(x) { var m = /^\[documento\] ([^\n]+)/.exec(x.texto || ""); return m ? m[1] : "documento"; }
  // Lo que se lee debajo de una foto, un audio o un documento: solo el pie, sin la etiqueta.
  function pieDe(x, t) { if (!/^(image|audio|video|document)$/.test(x.tipo)) return t || "[" + x.tipo + "]"; if (!x.archivo) return corto(x); return t.replace(x.tipo === "document" ? /^\[documento\][^\n]*\n?/ : /^\[[^\]]*\] ?/, ""); }
  function boton(x) { return x.tipo === "image" ? "📷 Ver la foto" : x.tipo === "audio" ? "▶ Escuchar la nota de voz" : x.tipo === "video" ? "🎬 Ver el vídeo" : "📄 " + nombreDe(x); }
  function pintaChat(nuevo) {
    var k = JSON.stringify([C, L.parada, E.avisos]); if (k === ULTC) return;
    if (!nuevo && [].some.call($("msgs").querySelectorAll("audio,video"), function (a) { return !a.paused && !a.ended; })) return;   // no se corta lo que se está escuchando
    ULTC = k;
    var e = C.estancia, todo = L.parada, m = $("msgs"), abajo = nuevo || m.scrollHeight - m.scrollTop - m.clientHeight < 80, y = m.scrollTop, det = m.querySelector("details"), abierto = det && det.open;
    $("cab").hidden = false;
    $("cab").innerHTML = '<button class="bt" id="volver" data-a="volver">← Volver</button><button class="q" data-a="ficha" aria-haspopup="dialog"><b>' + esc((act() && act().titular) || C.nombre || "Cliente") + "</b><small>" + (e ? esc(C.estancias.map(function (x) { return x.piso; }).join(" y ") || e.piso) + ", del " + dd(e.llegada) + " al " + dd(e.salida) + (act() && act().dentro ? " · ✓ dentro" : "") : "Sin reserva asignada") + (C.telefono ? " · +" + esc(C.telefono) : "") + '</small></button><button class="bt" data-a="ficha">👤 Ficha</button>' +
      (todo ? "" : C.parado ? '<button class="bt v" data-a="seguir">Que siga Claudia</button>' : '<button class="bt r" data-a="parar">Parar a Claudia</button>') + '<button class="bt" data-a="atendido">Atendido</button><button class="bt" data-a="actualizar" aria-label="Actualizar la aplicación" title="Actualizar">🔄</button>';
    $("pend").innerHTML = E.avisos.filter(function (x) { return !x.cerrada && x.contacto === ID; }).map(function (x) { var g = GR.filter(function (y) { return y[0] === x.grupo; })[0]; return '<div class="pe"><span><b>' + (g ? g[1] : "") + "</b> · " + esc(x.textos[x.textos.length - 1]) + "</span>" + (puede(x) ? '<button class="bt v" data-e="' + (+x.id) + '" data-q="solucionar">✓ Solucionado</button>' : "") + "</div>"; }).join("");
    var h = C.avisos.length ? '<details class="av"' + (abierto ? " open" : "") + "><summary>Avisos que ha pasado Claudia (" + C.avisos.length + ")</summary>" + C.avisos.map(function (a) { return "<p><b>" + esc(AV[a.tipo] || a.tipo) + "</b> · " + cuando(a.ts) + (a.prueba ? " · de prueba, no salió" : "") + "<br>" + esc(a.texto) + "</p>"; }).join("") + "</details>" : "", d = "";
    C.mensajes.forEach(function (x) {
      var f = dia(x.ts); if (f !== d) { d = f; h += '<div class="dia">' + (f === dia(Date.now()) ? "Hoy" : dd(f)) + "</div>"; }
      var t = tapa(x.texto), est = { read: " · leído", delivered: " · entregado", failed: " · NO ENTREGADO" }[x.estado] || "";
      h += '<div class="m ' + (x.suyo ? "s" : x.por === "Claudia" ? "" : "p") + '"><div class="h">' + (x.suyo ? "" : "<b>" + esc(x.por) + "</b> · ") + hm(x.ts) + (x.suyo ? "" : est) + "</div>" + (x.archivo ? '<span class="f" data-foto="' + (+x.id) + '"><button class="bt" data-v="' + (+x.id) + '">' + esc(boton(x)) + "</button></span>" : "") + esc(pieDe(x, t)) + "</div>";
    });
    m.innerHTML = h; C.mensajes.forEach(function (x) { if (FOTOS[x.id] && FOTOS[x.id].u) ponFoto(x.id); }); m.scrollTop = abajo ? m.scrollHeight : y; solos();
    $("pie").hidden = false; $("env").disabled = ENV || !C.dentro_24h; $("txt").disabled = $("clip").disabled = $("mic").disabled = !C.dentro_24h;
    $("nota").innerHTML = !C.dentro_24h ? ERR.fuera_de_24h : (C.borrador ? '<button class="bt" data-a="borrador">Usar lo que proponía Claudia</button> ' : "") + (todo ? "Claudia está parada en todas las conversaciones." : C.parado ? (C.fijo ? "Claudia está parada aquí" + (C.parado_por ? " por " + esc(C.parado_por) : "") + " hasta que pulses «Que siga Claudia»." : "Ha contestado " + esc(C.parado_por || "una persona") + ". Claudia vuelve si el cliente escribe y nadie le contesta en 15 minutos.") : "Contesta Claudia. Si escribes tú, ella se aparta de esta conversación.");
  }
  function act() { return C && (C.estancias || []).filter(function (x) { return x.activa; })[0]; }

  // ───── ficha del cliente: sus pisos, instrucciones, Guest App y envío a mano ─────
  var F = null, PISF = null, FT = 0;
  function abreFicha() { if (!C) return; F = { id: ID, l: "es", ver: null, q: "", r: null, piso: "" }; $("dfi").innerHTML = ""; if (!$("dfi").open) $("dfi").showModal(); pintaFicha(); if (!PISF) rpc("wa_panel_pisos").then(function (p) { PISF = p; if (F) pintaFicha(); }).catch(malo); }
  function cierraFicha() { F = null; if ($("dfi").open) $("dfi").close(); $("dfi").innerHTML = ""; }
  function botones(k, guest) { return [["instrucciones", "📍 Instrucciones"], ["guest_app", "🔗 Guest App"], ["wifi", "📶 Wifi"]].filter(function (b) { return b[0] !== "guest_app" || guest; }).map(function (b) { return '<button class="bt" data-fv="' + b[0] + '" data-k="' + esc(k) + '">' + b[1] + "</button>"; }).join(""); }
  function visto(k) {
    if (!F.ver || F.ver.k !== k) return "";
    return '<div class="vt">' + (F.ver.t ? esc(F.ver.t) : "Cargando…") + "</div>" + (F.ver.t ? '<button class="env" data-a="enviaficha"' + (C.dentro_24h && !ENV ? "" : " disabled") + ">Enviar al cliente</button>" + (C.dentro_24h ? "" : '<p class="no">' + ERR.fuera_de_24h + "</p>") : "");
  }
  function pintaFicha() {
    if (!F || !C || F.id !== ID) return; var d = $("dfi"), y = d.scrollTop, foco = document.activeElement && document.activeElement.id, es = C.estancias || [];
    var h = '<div class="pc"><b class="ft">' + esc(C.nombre || "Cliente") + (C.telefono ? " · +" + esc(C.telefono) : "") + '</b><button class="bt" data-a="cierraficha">Cerrar</button></div><div class="idi">Idioma de lo que se envía: ' + [["es", "Español"], ["en", "Inglés"]].map(function (l) { return '<button class="bt" data-fl="' + l[0] + '" aria-pressed="' + (F.l === l[0]) + '">' + l[1] + "</button>"; }).join("") + "</div>";
    h += es.map(function (e) {
      var k = "r:" + e.clave, n = (+e.adultos || 0) + (+e.ninos || 0);
      return '<section class="fe"><h3>' + esc(e.piso) + (e.edificio ? " · " + esc(e.edificio) : "") + "</h3><p><b>" + esc(e.titular || "Sin nombre") + "</b><br>Del " + dd(e.llegada) + " al " + dd(e.salida) + (n ? " · " + n + " personas" : "") + (e.canal ? " · " + esc(e.canal) : "") + (e.hora ? " · llega a las " + esc(e.hora) : "") + "</p>" +
        (e.pago_pendiente ? '<span class="tg r">Pago pendiente</span>' : "") + (e.dentro ? '<span class="tg g">✓ Dentro desde las ' + hm(e.dentro.hora) + " (" + esc(e.dentro.por) + (e.dentro.prueba ? ", de prueba" : "") + ")</span>" : "") + (e.completo ? "" : '<span class="tg w">Datos a medias</span>') +
        '<div class="fb">' + botones(k, e.guest) + (e.hoy ? '<button class="bt v" data-fa="' + (e.dentro ? "fuera" : "dentro") + '" data-k="' + esc(k) + '">' + (e.dentro ? "Quitar «dentro»" : "✓ Ya están dentro") + "</button>" : "") + '<button class="bt r" data-fa="quitar" data-k="' + esc(k) + '">No es su reserva</button></div>' + visto(k) + "</section>";
    }).join("");
    h += '<section class="fe"><h3>' + (es.length ? "Añadir otra reserva suya" : "¿De quién es este número?") + '</h3><p class="no">Busca por su nombre o por el piso y elige la reserva. Claudia también lo sabrá.</p><input class="fi" id="fiq" type="search" autocomplete="off" aria-label="Buscar reserva" placeholder="Nombre del cliente o piso" value="' + esc(F.q) + '"><div id="fir">' + (F.r ? (F.r.length ? F.r.map(function (x) { return '<button class="bt" data-fa="poner" data-k="r:' + esc(x.clave) + '"><b>' + esc(x.titular || "Sin nombre") + "</b><br>" + esc(x.piso) + " · " + dd(x.llegada) + " al " + dd(x.salida) + "</button>"; }).join("") : '<p class="no">No hay ninguna reserva con eso.</p>') : "") + "</div></section>";
    h += '<section class="fe"><h3>Enviar los datos de un piso</h3><p class="no">Sin asignarle ninguna reserva.</p><select class="fi" id="fip" aria-label="Piso"><option value="">Elige el piso…</option>' + (PISF || []).map(function (p, i, l) { var n = i && l[i - 1].grupo === p.grupo; return (n ? "" : (i ? "</optgroup>" : "") + '<optgroup label="' + esc(p.grupo) + '">') + '<option value="' + esc(p.id) + '"' + (F.piso === p.id ? " selected" : "") + ">" + esc(p.id) + (/Alpes|Galatinos/.test(p.grupo) || !p.edificio || p.edificio === p.id ? "" : " · " + esc(p.edificio)) + "</option>" + (i === l.length - 1 ? "</optgroup>" : ""); }).join("") + "</select>" + (F.piso ? '<div class="fb">' + botones("p:" + F.piso, false) + "</div>" + visto("p:" + F.piso) : "") + "</section>";
    d.innerHTML = h; d.scrollTop = y; if (foco === "fiq" || foco === "fip") { var i = $(foco); i.focus(); if (foco === "fiq") i.setSelectionRange(i.value.length, i.value.length); }
  }
  function deK(k) { return k.slice(0, 2) === "r:" ? { clave: k.slice(2), piso: null } : { clave: null, piso: k.slice(2) }; }
  async function verTexto(q, k) {
    var f = F, v = f.ver = { q: q, k: k, t: "", l: f.l }, x = deK(k); pintaFicha();
    try { var r = await rpc("wa_panel_texto", { p_contacto: f.id, p_que: q, p_piso: x.piso, p_clave: x.clave, p_idioma: f.l }); if (F === f && f.ver === v) { v.t = r.texto; pintaFicha(); } } catch (e) { if (F === f && f.ver === v) { f.ver = null; pintaFicha(); } malo(e); }
  }
  async function enviaFicha() {
    var f = F, v = f && f.ver; if (!v || !v.t || ENV) return; var x = deK(v.k), e = (C.estancias || []).filter(function (z) { return z.clave === x.clave; })[0];
    if (e && e.pago_pendiente && v.q !== "guest_app" && !confirm("Esta reserva está pendiente de pago. ¿Enviarlo igualmente?")) return;
    ENV = true; pintaFicha();
    try { var r = await funcion({ contacto: f.id, ficha: { que: v.q, piso: x.piso, clave: x.clave, idioma: v.l } }); ENV = false; if (F === f) cierraFicha(); toast(r && r.aviso ? "Enviado, pero no ha quedado apuntado en la conversación. No lo repitas." : "Enviado."); await cargar(true); $("msgs").scrollTop = $("msgs").scrollHeight; }
    catch (er) { ENV = false; if (F) pintaFicha(); malo(er); }
  }
  async function asigna(a, k, b) {
    var f = F; if (a === "quitar" && !confirm("¿Quitarle esta reserva a este número? La reserva no se toca.")) return; b.disabled = true;
    try { var r = await rpc("wa_panel_asignar", { p_contacto: f.id, p_clave: deK(k).clave, p_accion: a }); f.ver = null; if (a === "poner") { f.q = ""; f.r = null; } await cargar(true); if (F === f) pintaFicha(); toast(a === "poner" ? "Reserva asignada. Claudia ya lo sabe." : a === "quitar" ? "Quitada." : a === "dentro" ? (r && r.prueba ? "Apuntado aquí. En pruebas no pasa a Recepción." : "Apuntado. Sale también en Llegadas de Recepción.") : "Quitado."); }
    catch (e) { b.disabled = false; malo(e); }
  }
  async function buscaReserva() { var f = F; if (!f) return; var q = f.q.trim(); if (q.length < 2) { f.r = null; pintaFicha(); return; } try { var r = await rpc("wa_panel_reservas", { p_busca: q }); if (F === f && f.q.trim() === q) { f.r = r; pintaFicha(); } } catch (e) { malo(e); } }

  function ponFoto(id, suena) {
    var s = document.querySelector('[data-foto="' + id + '"]'), f = FOTOS[id], m = $("msgs"); if (!s || !f || f.clase === "document") return;
    if (!f.el) {
      var i = f.el = document.createElement(f.clase === "image" ? "img" : f.clase);
      if (f.clase === "image") { i.alt = "Foto de la conversación. Pulsa para ampliarla"; i.tabIndex = 0; i.setAttribute("role", "button"); } else { i.controls = true; i.playsInline = true; }
      // Si se estaba viendo el final de la conversación, se sigue viendo cuando la foto ocupa su sitio.
      i.onload = function () { if (f.abajo) m.scrollTop = m.scrollHeight; f.abajo = false; };
      f.abajo = m.scrollHeight - m.scrollTop - m.clientHeight < 80; i.src = f.u;
    }
    s.replaceChildren(f.el); if (suena && f.clase !== "image") f.el.play().catch(function () {});
  }
  // Se baja una sola vez, aunque se pida dos veces a la vez.
  function traer(x) {
    var F = FOTOS; if (F[x.id]) return Promise.resolve();
    return BAJA[x.id] || (BAJA[x.id] = funcion({ medio: x.id }).then(function (r) { if (F === FOTOS) F[x.id] = { u: URL.createObjectURL(r), clase: x.tipo }; }).finally(function () { delete BAJA[x.id]; }));
  }
  // Como en WhatsApp: las fotos y los audios aparecen solos al llegar a ellos. Si uno falla, se queda su botón.
  function solos() {
    if (VE) VE.disconnect(); COLA = [];
    VE = new IntersectionObserver(function (l) { l.forEach(function (o) { if (!o.isIntersecting) return; VE.unobserve(o.target); COLA.push(+o.target.dataset.foto); }); mover(); }, { root: $("msgs"), rootMargin: "300px" });
    C.mensajes.forEach(function (x) { if ((x.archivo === "image" || x.archivo === "audio") && !FOTOS[x.id] && !FALLO[x.id]) { var s = document.querySelector('[data-foto="' + x.id + '"]'); if (s) VE.observe(s); } });
  }
  async function mover() {
    if (BAJANDO >= 2 || !COLA.length || !C) return;
    var id = COLA.pop(), x = C.mensajes.filter(function (m) { return m.id === id; })[0]; if (!x) return mover();
    BAJANDO++; mover();
    try { await traer(x); ponFoto(id); } catch (e) { FALLO[id] = true; }
    BAJANDO--; mover();
  }
  function bajar(u, n) { var a = document.createElement("a"); a.href = u; a.download = n; document.body.append(a); a.click(); a.remove(); }
  async function foto(id, b) {
    var x = C && C.mensajes.filter(function (m) { return m.id === id; })[0], t = b.textContent; if (!x) return;
    b.disabled = true; b.textContent = "Cargando…";
    try { await traer(x); if (x.tipo === "document") bajar(FOTOS[id].u, nombreDe(x)); else ponFoto(id, true); }
    catch (e) { if (e.codigo === "foto_no_existe") toast("Ese archivo ya no está en WhatsApp."); else malo(e); }
    b.disabled = false; b.textContent = t;
  }
  function ampliar(i) { var n = document.createElement("img"); n.src = i.src; n.alt = "Foto ampliada"; $("visor").append(n); $("visor").hidden = false; $("cerrarv").focus(); history.pushState({ visor: 1 }, ""); }
  function cerrarVisor() { var v = $("visor"); if (v.hidden) return; v.hidden = true; var i = v.querySelector("img"); if (i) i.remove(); }
  function quitarVisor() { if ($("visor").hidden) return; cerrarVisor(); if (history.state && history.state.visor) history.back(); }

  // ───── adjuntar y grabar ─────
  function peso(n) { return n < 1e6 ? Math.max(1, Math.round(n / 1000)) + " KB" : (n / 1e6).toFixed(1).replace(".", ",") + " MB"; }
  function seg(s) { return Math.floor(s / 60) + ":" + String(Math.floor(s % 60)).padStart(2, "0"); }
  function quitarAdj(id) { if (ADJ[id]) { URL.revokeObjectURL(ADJ[id].u); delete ADJ[id]; } }
  function ponerAdj(id, clase, blob, nombre) { quitarAdj(id); ADJ[id] = { clase: clase, b: blob, nombre: nombre, u: URL.createObjectURL(blob) }; if (ID === id) pintaAdj(); }
  function pintaAdj() {
    menu(false); var a = ADJ[ID], d = $("adj"); d.replaceChildren(); var pr = PREP && PREP.id === ID ? PREP : null; d.hidden = !a && !GRAB && !pr; $("mic").hidden = $("clip").hidden = !!GRAB;
    if (GRAB) { d.innerHTML = '<span class="n rec" role="status">● Grabando <span id="crono">0:00</span></span><button class="bt" data-a="tirar">Cancelar</button><button class="bt v" data-a="parargrab">Terminar</button>'; return; }
    if (pr) { var pt = document.createElement("span"); pt.className = "n"; pt.id = "prept"; pt.setAttribute("role", "status"); pt.textContent = pr.t; d.append(pt); if (pr.parar) { var pc = document.createElement("button"); pc.className = "bt"; pc.dataset.a = "noprep"; pc.textContent = "Cancelar"; d.append(pc); } return; }
    if (!a) return;
    if (a.clase === "document") d.append("📄 "); else { var e = document.createElement(a.clase === "image" ? "img" : a.clase); if (a.clase === "image") e.alt = "Foto para enviar"; else { e.controls = true; e.playsInline = true; } e.src = a.u; d.append(e); }
    if (a.clase !== "audio") { var n = document.createElement("span"); n.className = "n"; n.textContent = a.nombre + " · " + peso(a.b.size); d.append(n); }
    var q = document.createElement("button"); q.className = "bt r"; q.dataset.a = "quitaradj"; q.textContent = "Quitar"; d.append(q);
  }
  // Catálogo: el enlace del piso se escribe en el mensaje; lo manda la persona con «Enviar».
  var PISOS = null, CAT = "https://chioenergypower.github.io/LOTO-EQUIPO/pisos/";
  async function pisos() {
    menu(false); var d = $("dpi"); $("pib").value = ""; if (!d.open) d.showModal(); pintaPisos();
    if (!PISOS) try { var r = await fetch("../pisos/pisos.json", { cache: "no-cache" }); if (!r.ok) throw 0; PISOS = await r.json(); pintaPisos(); } catch (e) { $("pil").innerHTML = '<p class="vacio">No se ha podido cargar el catálogo. Cierra y prueba otra vez.</p>'; }
  }
  function llano(s) { return s.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase(); }
  function pintaPisos() {
    if (!PISOS) { $("pil").innerHTML = '<p class="vacio">Cargando…</p>'; return; }
    var q = llano($("pib").value.trim()), l = PISOS.filter(function (p) { return !q || llano(p.n + " " + p.e).indexOf(q) >= 0 || q === String(p.p); });
    $("pil").innerHTML = (q ? "" : '<button class="bt" data-pi="">📖 Todo el catálogo</button>') + l.map(function (p) { return '<button class="bt" data-pi="' + esc(p.s) + '"><b>' + esc(p.n) + "</b> · " + esc(p.e) + " · " + (+p.p) + " personas" + (p.o ? " · empresa" : "") + "</button>"; }).join("") + (l.length ? "" : '<p class="vacio">Ningún piso con ese nombre.</p>');
  }
  function ponPiso(s) {
    var p = PISOS.find(function (x) { return x.s === s; }), t = $("txt"), v = t.value.replace(/\s+$/, "");
    t.value = BORR[ID] = (v ? v + "\n\n" : "") + (p ? p.n + " · " + p.e + "\n" : "") + CAT + (p ? p.s + "/" : ""); $("dpi").close(); alto(); t.focus();
  }
  // Las fotos se achican y pierden los datos ocultos (como el lugar donde se hicieron).
  function menu(si) { $("men").hidden = !si; $("clip").setAttribute("aria-expanded", String(si)); }
  // HEIC es el formato de muchas cámaras de móvil y el navegador no suele abrirlo: se convierte aparte, solo cuando hace falta.
  function deHeic(f) {
    return new Promise(function (ok, no) {
      var w = new Worker("heic.js?v=" + V), t = setTimeout(function () { fin(no, new Error("tarda")); }, 60000);
      function fin(g, v) { clearTimeout(t); w.terminate(); g(v); }
      w.onerror = function () { fin(no, new Error("heic")); };
      w.onmessage = function (e) { var r = e.data; if (r.error) { fin(no, new Error("heic")); return; } var c = document.createElement("canvas"); c.width = r.w; c.height = r.a; c.getContext("2d").putImageData(new ImageData(new Uint8ClampedArray(r.d), r.w, r.a), 0, 0); fin(ok, c); };
      f.arrayBuffer().then(function (b) { w.postMessage(b, [b]); }, function (e) { fin(no, e); });
    });
  }
  async function abrirFoto(f) {
    try { return await createImageBitmap(f); } catch (e) { /* puede ser HEIC */ }
    if (!/^ftyp(hei|hev|mif|msf)/.test(await f.slice(4, 12).text())) throw new Error("foto");
    return deHeic(f);
  }
  async function achicar(f) {
    var m = await abrirFoto(f), k = Math.min(1, 2000 / Math.max(m.width, m.height)), c = document.createElement("canvas"); c.width = Math.round(m.width * k); c.height = Math.round(m.height * k);
    var g = c.getContext("2d"); g.fillStyle = "#fff"; g.fillRect(0, 0, c.width, c.height); g.drawImage(m, 0, 0, c.width, c.height);
    return new Promise(function (ok, no) { c.toBlob(function (b) { if (b) ok(b); else no(new Error("foto")); }, "image/jpeg", 0.85); });
  }
  // Mientras se prepara una foto o un vídeo se ve cómo va, y se puede cancelar.
  function preparando(id, texto, parar) { PREP = { id: id, t: texto, parar: parar }; if (ID === id) pintaAdj(); return PREP; }
  function listo(p) { if (PREP === p) PREP = null; if (ID) pintaAdj(); }
  async function hacerVideo(f, id) {
    var w, seguro = null, corta, p = preparando(id, "Preparando el vídeo…", function () { corta(new Error("cancelado")); });
    try { seguro = await navigator.wakeLock.request("screen"); } catch (e) { /* solo evita que se apague la pantalla */ }
    try {
      return await new Promise(function (ok, no) {
        corta = no; if (PREP !== p) { no(new Error("cancelado")); return; }
        w = new Worker("video.js?v=" + V); w.onerror = function () { no(new Error("no_puede")); };
        w.onmessage = function (e) { var r = e.data; if (r.p !== undefined) { p.t = "Preparando el vídeo… " + Math.round(r.p * 100) + " %"; if ($("prept") && ID === id) $("prept").textContent = p.t; } else if (r.error) no(new Error(r.error)); else ok(new Blob([r.b], { type: "video/mp4" })); };
        w.postMessage(f);
      });
    } finally { if (w) w.terminate(); if (seguro) seguro.release().catch(function () {}); listo(p); }
  }
  async function adjuntar(f) {
    var id = ID; if (!f || !id || GRAB || !C || !C.dentro_24h) return; if (PREP) { toast("Espera a que termine lo que se está preparando."); return; }
    var base = (f.name || "").replace(/\.[^.]*$/, "");
    try {
      if (f.type === "application/pdf" || /\.pdf$/i.test(f.name)) { if (f.size > 12e6) { toast(ERR.archivo_grande); return; } if (await f.slice(0, 5).text() !== "%PDF-") throw 0; ponerAdj(id, "document", f, f.name); }
      else if (/^video\//.test(f.type) || /\.(mp4|mov|3gp|m4v)$/i.test(f.name)) {
        try { ponerAdj(id, "video", await hacerVideo(f, id), (base || "video") + ".mp4"); }
        catch (e) {
          if (e.message === "cancelado") return;
          // Si este navegador no sabe convertirlo pero el original ya vale, se manda tal cual. El servidor comprueba que sea H.264.
          if (e.message === "no_puede" && f.type === "video/mp4" && f.size < 15.5e6) ponerAdj(id, "video", f, (base || "video") + ".mp4");
          else { toast(e.message === "largo" ? "El vídeo es demasiado largo para WhatsApp. Como mucho, unos 3 minutos." : "No se ha podido preparar este vídeo. Prueba a grabarlo con «🎥 Grabar vídeo»."); return; }
        }
      }
      else if (/^image\//.test(f.type) || !f.type) {   // las de la cámara pueden llegar sin tipo
        var p = preparando(id, "Preparando la foto…");
        try { ponerAdj(id, "image", await achicar(f), (base || "foto") + ".jpg"); } finally { listo(p); }
      }
      else throw 0;
      if (ID === id) $("txt").focus();
    } catch (e) { toast(ERR.archivo_no_valido); }
  }
  async function grabar() {
    var id = ID; if (!id || GRAB || ENV || !C || !C.dentro_24h) return;
    if (!navigator.mediaDevices || !window.MediaRecorder) { toast("Este navegador no deja grabar. Prueba con Chrome."); return; }
    var tipo = ["audio/ogg;codecs=opus", "audio/webm;codecs=opus", "audio/mp4"].filter(function (t) { return MediaRecorder.isTypeSupported(t); })[0], s;
    $("mic").disabled = true;
    try { s = await navigator.mediaDevices.getUserMedia({ audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true } }); }
    catch (e) { toast(e.name === "NotFoundError" ? "No encuentro ningún micrófono." : "Falta el permiso del micrófono. Dale a «Permitir» en el navegador."); $("mic").disabled = false; return; }
    $("mic").disabled = false; if (ID !== id || GRAB) { s.getTracks().forEach(function (t) { t.stop(); }); return; }
    var r = new MediaRecorder(s, { mimeType: tipo, audioBitsPerSecond: 24000 }), tr = [], g = GRAB = { r: r, tira: false, t: Date.now() };
    r.ondataavailable = function (e) { if (e.data.size) tr.push(e.data); };
    r.onstop = async function () {
      clearInterval(g.i); s.getTracks().forEach(function (t) { t.stop(); }); if (GRAB === g) GRAB = null; if (ID) pintaAdj(); if (g.tira) return;
      try {
        if (Date.now() - g.t < 800) { toast("Muy corta. Graba un poco más."); return; }
        var b = new Blob(tr, { type: tipo.split(";")[0] }); if (/webm/.test(tipo)) b = new Blob([LotoVoz.webmAOgg(new Uint8Array(await b.arrayBuffer()))], { type: "audio/ogg" });
        ponerAdj(id, "audio", b, /mp4/.test(b.type) ? "nota.m4a" : "nota.ogg");
      } catch (e) { toast("No se ha podido preparar la nota de voz. Inténtalo otra vez."); }
    };
    r.start(1000); pintaAdj(); g.i = setInterval(function () { var q = (Date.now() - g.t) / 1000; if ($("crono")) $("crono").textContent = seg(q); if (q >= 165) { toast("Máximo de la nota de voz: 2:45."); pararGrabar(false); } }, 250);
  }
  function pararGrabar(tira) { var g = GRAB; if (!g) return; g.tira = tira; GRAB = null; clearInterval(g.i); if (g.r.state !== "inactive") g.r.stop(); }
  function alto() { var t = $("txt"); t.style.height = "auto"; t.style.height = Math.min(t.scrollHeight + 2, 180) + "px"; }
  async function enviar() {
    var id = ID, t = $("txt").value.trim(), a = ADJ[id]; if (GRAB) { toast("Primero termina de grabar."); return; } if (PREP && PREP.id === id) { toast("Espera a que esté preparado."); return; } if ((!t && !a) || ENV || !id) return;
    if (a && a.clase !== "audio" && t.length > 1000) { toast(ERR.pie_largo); return; }
    var c = { contacto: id, texto: t }; if (a) { c = new FormData(); c.set("contacto", id); if (a.clase !== "audio") c.set("texto", t); c.set("archivo", a.b, a.nombre); }
    ENV = true; $("env").disabled = true; $("env").textContent = "Enviando…";
    try {
      var r = await funcion(c); if (a && ADJ[id] === a) quitarAdj(id);
      if (!a || a.clase !== "audio") { delete BORR[id]; if (ID === id) { $("txt").value = ""; alto(); } }   // con una nota de voz, lo escrito se queda
      if (ID === id) pintaAdj(); if (r && r.aviso) toast("Enviado, pero no ha quedado apuntado en la conversación. No lo repitas."); await cargar(true); var m = $("msgs"); m.scrollTop = m.scrollHeight;
    } catch (e) { malo(e); }
    ENV = false; $("env").textContent = "Enviar"; $("env").disabled = !(C && C.dentro_24h);
  }
  async function escalada(b) { b.disabled = true; try { await rpc("wa_panel_escalada", { p_id: +b.dataset.e, p_accion: b.dataset.q }); toast(b.dataset.q === "solucionar" ? "Solucionado. Queda tachado en «Solucionadas»." : "Vuelve a estar pendiente."); await cargar(true); } catch (e) { b.disabled = false; malo(e); } }
  async function bot(a, c, ok) { try { await rpc("wa_panel_bot", { p_accion: a, p_contacto: c }); toast(ok); await cargar(true); } catch (e) { malo(e); } }
  function volver() { cierraFicha(); pararGrabar(true); ID = C = null; ULTC = ""; $("app").classList.remove("abierto"); $("pend").innerHTML = ""; $("cab").hidden = true; $("pie").hidden = true; $("msgs").innerHTML = '<p class="vacio">Elige una conversación.</p>'; pintaLista(true); }

  document.addEventListener("click", function (ev) {
    var b = ev.target.closest("button"); if (!b) return;
    if (b.dataset.e) { escalada(b); return; } if (b.dataset.fv) { verTexto(b.dataset.fv, b.dataset.k); return; } if (b.dataset.fa) { asigna(b.dataset.fa, b.dataset.k, b); return; } if (b.dataset.fl) { F.l = b.dataset.fl; if (F.ver) verTexto(F.ver.q, F.ver.k); else pintaFicha(); return; }
    if (b.dataset.c) { abrir(+b.dataset.c).catch(malo); return; } if (b.dataset.f) { FIL = b.dataset.f; pintaLista(true); return; } if (b.dataset.v) { foto(+b.dataset.v, b); return; }
    var a = b.dataset.a;
    if (a === "tachadas") { TACH = !TACH; pintaLista(true); } else if (a === "salir") salir(); else if (a === "volver") volver(); else if (a === "ficha") abreFicha(); else if (a === "cierraficha") cierraFicha(); else if (a === "enviaficha") enviaFicha();
    else if (a === "parar") bot("parar", ID, "Claudia ya no contesta a este cliente."); else if (a === "seguir") bot("seguir", ID, "Claudia vuelve a contestar a este cliente.");
    else if (a === "atendido") bot("atendido", ID, "Marcada como atendida.");
    else if (a === "borrador" && C && C.borrador) { $("txt").value = BORR[ID] = C.borrador; alto(); $("txt").focus(); }
    else if (b.id === "env") enviar(); else if (b.id === "clip") menu($("men").hidden); else if (b.id === "bpi") pisos(); else if (b.id === "pix") $("dpi").close(); else if (b.dataset.pi !== undefined) ponPiso(b.dataset.pi); else if (b.dataset.ab) { menu(false); $(b.dataset.ab).click(); } else if (b.id === "mic") grabar();
    else if (a === "parargrab") pararGrabar(false); else if (a === "tirar") pararGrabar(true); else if (a === "noprep") { if (PREP && PREP.parar) PREP.parar(); } else if (a === "actualizar") actualizar(); else if (a === "quitaradj") { quitarAdj(ID); pintaAdj(); }
    else if (b.id === "bTodo") { if (L.parada) bot("seguir_todo", null, "Claudia vuelve a contestar."); else if (confirm("¿Parar a Claudia en TODAS las conversaciones? Tendréis que contestar vosotros.")) bot("parar_todo", null, "Claudia está parada en todas."); }
  });
  $("pLogin").addEventListener("submit", entrar);
  $("pAlta").addEventListener("submit", function (e) { e.preventDefault(); verificar("iAlta", "eAlta", "bAlta"); });
  $("pCod").addEventListener("submit", function (e) { e.preventDefault(); verificar("iCod", "eCod", "bCod"); });
  $("q").addEventListener("input", function () { if (L) pintaLista(); });
  $("pib").addEventListener("input", pintaPisos);
  $("dfi").addEventListener("input", function (e) { if (F && e.target.id === "fiq") { F.q = e.target.value; clearTimeout(FT); FT = setTimeout(buscaReserva, 400); } });
  $("dfi").addEventListener("change", function (e) { if (F && e.target.id === "fip") { F.piso = e.target.value; F.ver = null; pintaFicha(); } });
  $("dfi").addEventListener("close", function () { if ($("dfi").open) return; F = null; $("dfi").innerHTML = ""; });
  $("txt").addEventListener("input", function () { if (ID) BORR[ID] = this.value; alto(); });
  $("msgs").addEventListener("click", function (e) { if (e.target.tagName === "IMG") ampliar(e.target); });
  $("msgs").addEventListener("keydown", function (e) { if (e.target.tagName === "IMG" && (e.key === "Enter" || e.key === " ")) { e.preventDefault(); ampliar(e.target); } });
  $("visor").addEventListener("click", quitarVisor); window.addEventListener("popstate", cerrarVisor);
  document.addEventListener("keydown", function (e) { if (e.key === "Escape") quitarVisor(); });
  // Solo suena uno a la vez.
  document.addEventListener("play", function (e) { document.querySelectorAll("audio,video").forEach(function (a) { if (a !== e.target) a.pause(); }); }, true);
  ["fcam", "fvid", "fgal", "fpdf"].forEach(function (i) { $(i).addEventListener("change", function () { var f = this.files[0]; this.value = ""; adjuntar(f); }); });
  $("txt").addEventListener("paste", function (e) { var f = e.clipboardData && e.clipboardData.files[0]; if (f) { e.preventDefault(); adjuntar(f); } });
  ["dragover", "drop"].forEach(function (n) { document.addEventListener(n, function (e) { if (!e.dataTransfer || [].indexOf.call(e.dataTransfer.types, "Files") < 0) return; e.preventDefault(); if (n === "drop") adjuntar(e.dataTransfer.files[0]); }); });
  $("txt").addEventListener("keydown", function (e) { if (e.key === "Enter" && (e.ctrlKey || e.metaKey)) { e.preventDefault(); enviar(); } });
  setInterval(function () { if (!document.hidden && L && (S || DEMO) && !ENV && $("gate").hidden) cargar(true); }, 10000);
  document.addEventListener("visibilitychange", function () { if (!document.hidden && L && (S || DEMO)) cargar(true); });

  // ───── demostración ─────
  var D = null;
  function demoPisos() { return [["P1 · Alpes 1", "Alpes 1", "Cabane,Blessed,Cumbres Blancas,Cielo,Nieve,Laguna,Sunset,Montaña,Nordkapp"], ["P2 · Alpes 2", "Alpes 2", "Nirvana,Iris,Himalaya,Sol,Luna,Loto,Lakhasmi,Luz,Copo,Ganesh,Valle,Alma"], ["P3 · Alpes 3", "Alpes 3", "Silencio,Sunny,Amanecer,Mulhacén,Dúplex de Valsaín,Hamsa,Alpino,Terralta,Guarida,Horizonte,Sierra de Mariola,Bellevue,Sky Fall"], ["Galatinos", "Galatinos", "Suite Avalanch,Shiva,Edén,Blossom,Atardecer,Santa Fe"], ["Externos", "", "Aire:Montaire,Queen:Alcazaba,Estrella:Montreal,Nature:Slalom I,Atlas:Atlas"], ["Solo limpieza", "", "Emilio:Alpes 2,Pedro:Galatinos,Pablo:Alpes 1,Belén:Alpes 3"]].reduce(function (l, g) { return l.concat(g[2].split(",").map(function (x) { var y = x.split(":"); return { id: y[0], edificio: y[1] || g[1], grupo: g[0] }; })); }, []); }
  function demoEs(c, d) { return c.piso ? [{ clave: "x" + c.id, piso: c.piso, edificio: demoPisos().filter(function (x) { return x.id === c.piso; })[0].edificio, titular: c.nombre + " Apellido", llegada: d(-1), salida: d(3), adultos: 2, ninos: 2, canal: "Booking", guest: true, hoy: true, activa: true, completo: true, dentro: c.id === 2 ? { hora: new Date().toISOString(), por: "Claudia" } : null }] : []; }
  function demo(f, a) {
    var ya = Date.now(), iso = function (min) { return new Date(ya - min * 60000).toISOString(); }, d = function (n) { return dia(ya + n * 86400000); };
    if (!D) D = { parada: false, n: 100, f: {}, e: [
      { id: 11, contacto: 1, grupo: "chio", piso: "Luna", ts: iso(14), urgente: false, prueba: false, textos: ["Pide que se le devuelva una noche. No se le ha prometido nada."] },
      { id: 12, contacto: 4, grupo: "mantenimiento", piso: "Blessed", ts: iso(8), urgente: false, prueba: false, textos: ["Radiador del salón: no calienta. Ya ha probado los pasos.", "Pueden ir mañana desde las 10:00, da permiso para entrar."], sale_a: new Date(ya + 3600000).toISOString() },
      { id: 13, contacto: 2, grupo: "recepcion", piso: "Sunset", ts: iso(31), urgente: true, prueba: false, textos: ["No puede abrir la puerta."] },
      { id: 14, contacto: 3, grupo: "estafa", piso: null, ts: iso(1505), urgente: true, prueba: false, textos: ["Le ha llegado un enlace de pago que no es nuestro. <script>alert(1)</script>"] },
      { id: 15, contacto: 2, grupo: "limpieza", piso: "Sunset", ts: iso(300), urgente: false, prueba: false, textos: ["2 mantas"], cerrada: iso(120), por: "Yudi", a_mano: false }], c: [
      { id: 1, nombre: "Marta (ejemplo)", telefono: "34600000001", piso: "Luna", e: "persona", fijo: true, parado: true, por: "Chio", avisos: [{ ts: iso(14), tipo: "chio", texto: "El cliente pide que se le devuelva una noche. No se le ha prometido nada.", prueba: true }], ms: [[1, "Quiero que me devolváis una noche", 16], [0, "Siento lo ocurrido. Se lo paso ahora mismo a la persona responsable para que lo vea.", 15], [1, "¿Me vais a contestar?", 6]] },
      { id: 2, nombre: "James (ejemplo)", telefono: "34600000002", piso: "Sunset", avisos: [], ms: [[1, "We have the key but the door does not open", 30], [0, "Pull the door hard towards you with your left hand and, at the same time, turn the key to the left.", 29], [1, "It worked, thank you!", 27], [0, "Great! Enjoy your stay 😊", 26]] },
      { id: 3, nombre: "Lucía (ejemplo)", telefono: "34600000003", piso: null, avisos: [], ms: [[1, "Hola, ¿tenéis algo para 4 personas el fin de semana?", 1500]] },
      { id: 4, nombre: "Pablo (ejemplo) <b>&", telefono: "34600000004", piso: "Blessed", avisos: [], borr: "Claro, mirad en el armario de la entrada.", ms: [[1, "El radiador no calienta", 8, "image"], [1, "¿Y las mantas?", 7]] }] };
    var c = D.c.filter(function (x) { return x.id === a.p_contacto || x.id === a.contacto; })[0], ult = function (x) { return x.ms[x.ms.length - 1]; };
    if (a instanceof FormData) { c = D.c.filter(function (x) { return x.id === +a.get("contacto"); })[0]; var fa = a.get("archivo"), cl = /pdf/.test(fa.type) ? "document" : /^video/.test(fa.type) ? "video" : /^image/.test(fa.type) ? "image" : "audio", tx = a.get("texto") || ""; c.ms.push([0, cl === "document" ? "[documento] " + fa.name + (tx ? "\n" + tx : "") : (cl === "image" ? "[imagen]" : cl === "video" ? "[vídeo]" : "[audio]") + (tx ? " " + tx : ""), 0, cl, "Chio"]); D.f[c.id * 100 + c.ms.length - 1] = fa; c.parado = true; c.por = "Chio"; return { ok: true }; }
    if (a.medio && D.f[a.medio]) return D.f[a.medio];
    if (a.medio) return new Promise(function (ok) { var k = document.createElement("canvas"); k.width = 320; k.height = 220; var g = k.getContext("2d"); g.fillStyle = "#8aa"; g.fillRect(0, 0, 320, 220); g.fillStyle = "#fff"; g.font = "20px sans-serif"; g.fillText("Foto de ejemplo", 85, 115); k.toBlob(ok); });
    if (f === "wa_panel_pisos") return demoPisos();
    if (f === "wa_panel_reservas") return demoPisos().map(function (p) { return { clave: "d" + p.id, titular: p.id === "Luna" ? "Paco Ejemplo Ruiz" : "Ana Ejemplo <i>", piso: p.id, llegada: d(0), salida: d(4) }; }).filter(function (x) { return llano(x.titular + " " + x.piso).indexOf(llano(a.p_busca)) >= 0; }).slice(0, 15);
    if (f === "wa_panel_asignar") { c.es = c.es || demoEs(c, d); if (a.p_accion === "poner") { c.es.forEach(function (x) { x.activa = false; }); c.es.push({ clave: a.p_clave, piso: a.p_clave.slice(1), edificio: demoPisos().filter(function (x) { return "d" + x.id === a.p_clave; })[0].edificio, titular: a.p_clave === "dLuna" ? "Paco Ejemplo Ruiz" : "Ana Ejemplo <i>", llegada: d(0), salida: d(4), adultos: 4, guest: true, hoy: true, activa: true, completo: true, pago_pendiente: a.p_clave === "dSol" }); } else if (a.p_accion === "quitar") { c.es = c.es.filter(function (x) { return x.clave !== a.p_clave; }); if (c.es[0]) c.es[0].activa = true; } else c.es.forEach(function (x) { if (x.clave === a.p_clave) x.dentro = a.p_accion === "dentro" ? { hora: iso(0), por: "Chio", prueba: true } : null; }); return { ok: true, prueba: true }; }
    if (f === "wa_panel_texto") return { texto: (a.p_idioma === "en" ? "EXAMPLE " : "EJEMPLO ") + a.p_que + " " + (a.p_piso || a.p_clave.replace(/^d/, "")) + "\n1️⃣ …\n🔑 Código: *0000*" };
    if (f === "enviar" && a.ficha) { c.ms.push([0, "[[" + a.ficha.que.toUpperCase() + ":" + (a.ficha.piso || a.ficha.clave.replace(/^d/, "")) + "]]", 0, "text", "Chio"]); c.parado = true; c.por = "Chio"; return { ok: true }; }
    if (f === "enviar") { c.ms.push([0, a.texto, 0, "text", "Chio"]); c.parado = true; c.por = "Chio"; return { ok: true }; }
    if (f === "wa_panel_escaladas") return { avisos: D.e.map(function (x) { var z = D.c.filter(function (y) { return y.id === x.contacto; })[0]; return Object.assign({ nombre: z.nombre, telefono: z.telefono, cerrada: null }, x); }), contestadas: D.c.filter(function (x) { return !ult(x)[0] && ult(x)[4]; }).map(function (x) { return { contacto: x.id, nombre: x.nombre, telefono: x.telefono, ts: iso(ult(x)[2]), por: ult(x)[4] }; }) };
    if (f === "wa_panel_escalada") { D.e.forEach(function (x) { if (x.id === a.p_id) { var si = a.p_accion === "solucionar"; x.cerrada = si ? iso(0) : null; x.por = si ? "Chio" : null; x.a_mano = si; } }); return null; }
    if (f === "wa_panel_bot") { if (/todo/.test(a.p_accion)) D.parada = a.p_accion === "parar_todo"; else if (a.p_accion === "atendido") c.hecho = true; else { c.parado = c.fijo = a.p_accion === "parar"; c.por = "Chio"; } return null; }
    if (f === "wa_panel_chat") return { id: c.id, nombre: c.nombre, telefono: c.telefono, parado: !!c.parado, fijo: !!c.fijo, parado_por: c.por, dentro_24h: ult(c)[2] < 1440, borrador: ult(c)[0] ? c.borr : null, avisos: c.avisos, estancias: c.es = c.es || demoEs(c, d), estancia: c.es.filter(function (x) { return x.activa; })[0] || null, mensajes: c.ms.map(function (m, i) { return { id: c.id * 100 + i, ts: iso(m[2]), suyo: !!m[0], tipo: m[3] || "text", texto: m[1], archivo: /^(image|audio|video|document)$/.test(m[3]) ? m[3] : null, estado: m[0] ? null : "read", por: m[0] ? null : m[4] || "Claudia" }; }) };
    return { yo: "Chio", admin: true, parada: D.parada, prueba: true, chats: D.c.map(function (x) { x.es = x.es || demoEs(x, d); var z = x.es.filter(function (y) { return y.activa; })[0] || {}, u = ult(x), w = !!u[0] && !x.hecho; return { id: x.id, nombre: x.nombre, telefono: x.telefono, ts: iso(u[2]), texto: u[1], tipo: u[3] || "text", suyo: !!u[0], espera: w, persona: w, parado: !!x.parado || D.parada, piso: z.piso, titular: z.titular, dentro: !!z.dentro, mas: Math.max(0, x.es.length - 1), llegada: z.llegada, salida: z.salida, sin_leer: 0 }; }).sort(function (p, q) { return q.persona - p.persona || (q.ts > p.ts ? 1 : -1); }) };
  }

  function verPass(si) { $("iPass").type = si ? "text" : "password"; $("verPass").textContent = si ? "Ocultar" : "Ver"; $("verPass").setAttribute("aria-pressed", String(si)); }
  $("verPass").addEventListener("click", function () { verPass($("iPass").type === "password"); $("iPass").focus(); });
  $("pLogin").addEventListener("submit", function () { verPass(false); });
  // ───── actualizar ─────
  // Se entra otra vez en la última versión, sin perder lo escrito ni la conversación abierta.
  function actualizar() {
    if (GRAB || PREP || ENV) { toast("Espera a que termine lo que está en marcha."); return; }
    if (Object.keys(ADJ).length && !confirm("Tienes un archivo sin enviar y se quitará. ¿Actualizar igualmente?")) return;
    try { sessionStorage.setItem("loto_wa_vuelta", JSON.stringify({ id: ID, b: BORR })); } catch (e) {}
    recarga();
  }
  // Dentro de otra app: le dice solo cuántos esperan y si hay una conversación abierta. Escondida, no da nada por leído.
  function avisa() { if (DENTRO) window.parent.postMessage({ loto_wa: 1, n: S || DEMO ? NPER : 0, abierto: $("app").classList.contains("abierto") && !$("app").hidden }, location.origin); }
  if (DENTRO) {
    window.lotoWaOcupado = function () {
      return !!(GRAB || PREP || ENV || Object.keys(ADJ).length || $("txt").value.trim() || Object.keys(BORR).some(function (k) { return BORR[k]; }) ||
        [].some.call($("gate").querySelectorAll("input"), function (i) { return i.value; }) || (FACTOR && !$("gate").hidden));
    };
    window.addEventListener("message", function (e) { if (e.source !== window.parent || e.origin !== location.origin || !e.data || !("loto_wa_ver" in e.data)) return; var a = VISTO; VISTO = !!e.data.loto_wa_ver; if (!VISTO) pararAudio(); else if (!a && L) cargar(true); });
    window.addEventListener("pagehide", function () { if (S || DEMO) try { sessionStorage.setItem("loto_wa_vuelta", JSON.stringify({ id: ID, b: BORR })); } catch (e) {} });
    new MutationObserver(avisa).observe($("app"), { attributes: true, attributeFilter: ["class", "hidden"] }); avisa();
  }
  function pararAudio() { [].forEach.call(document.querySelectorAll("audio,video"), function (m) { m.pause(); }); }
  function recarga() { var u = new URL(location.href); u.searchParams.set("act", Date.now()); location.replace(u); }
  async function mirarVersion() {
    try { var r = await fetch("index.html?act=" + Date.now(), { cache: "no-store" }), m = r.ok && /app\.js\?v=([\w.-]+)/.exec(await r.text()); if (m) $("nueva").hidden = m[1] === V; } catch (e) { /* sin internet: ya se mirará */ }
  }
  async function volverDonde() {
    var g = null; try { g = JSON.parse(sessionStorage.getItem("loto_wa_vuelta") || "null"); sessionStorage.removeItem("loto_wa_vuelta"); } catch (e) {}
    if (!g) return; BORR = g.b || {}; for (var n = 0; n < 40 && !L; n++) await new Promise(function (ok) { setTimeout(ok, 250); });
    if (L && !ID && L.chats.some(function (x) { return x.id === g.id; })) abrir(g.id).catch(malo);
  }
  // Si el móvil mezcla la página con un programa de otra versión, se vuelve a entrar una vez y se arregla solo.
  var mia = document.querySelector('script[src*="app.js"]'), igual = mia && mia.getAttribute("src").split("?v=")[1] === V;
  try { if (!igual && sessionStorage.getItem("loto_wa_mezcla") !== V) { sessionStorage.setItem("loto_wa_mezcla", V); recarga(); return; } } catch (e) {}
  if (/[?&]act=/.test(location.search)) { var lim = new URL(location.href); lim.searchParams.delete("act"); history.replaceState(null, "", lim); }
  setInterval(function () { if (!document.hidden) mirarVersion(); }, 300000);
  document.addEventListener("visibilitychange", function () { if (!document.hidden) mirarVersion(); });
  window.LOTO_WA_V = V; volverDonde();
  if (DEMO) cargar();
  else {
    var g0 = leida(); if (g0) { desde = g0.d; S = g0.s; } else try { localStorage.removeItem(GUARDA); g0 = JSON.parse(sessionStorage.getItem(MEDIAS) || "null"); if (g0 && g0.s && Date.now() - g0.d < 3600000) { desde = g0.d; S = g0.s; PROV = true; } } catch (e) {}
    // Que el móvil no borre lo guardado para hacer sitio.
    try { if (navigator.storage && navigator.storage.persist) navigator.storage.persist().catch(function () {}); } catch (e) {}
    if (S) { paso("pEspera"); cargar(); } else paso("pLogin");
  }
})();
