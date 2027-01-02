// Conversaciones de WhatsApp: ver, contestar a mano y parar a Claudia. Entra con usuario, contraseña y segundo paso (Supabase Auth).
// No usa enlaces personales ni librerías de terceros. Todo texto que se pinta pasa por esc(). Con ?demo=1 enseña datos inventados y no se conecta.
(function () {
  "use strict";
  var V = "2027-01-02-w4", CFG = window.LOTO, DEMO = /[?&]demo=1(&|$)/.test(location.search), GUARDA = "loto_wa", DURA = 30 * 24 * 3600000;
  var S = null, L = null, C = null, E = null, TACH = false, ID = null, FACTOR = null, FIL = "todas", ULT = "", ULTC = "", BORR = {}, FOTOS = {}, ENV = false, T = 0, desde = 0, renueva = null;
  var ERR = { sin_sesion: "La sesión ha caducado. Vuelve a entrar.", sin_permiso: "Esta cuenta no está dada de alta en Recepción.", solo_administracion: "Esto solo lo puede hacer Chio.",
    fuera_de_24h: "Han pasado más de 24 horas desde su último mensaje. WhatsApp no deja escribirle hasta que escriba otra vez.", claudia_enviando: "Claudia está enviando una respuesta ahora mismo. Espera unos segundos y mira lo que ha dicho.",
    demasiados: "Demasiados mensajes seguidos. Espera un minuto.", sin_configurar: "El envío de WhatsApp no está configurado.", rechazado: "WhatsApp no ha aceptado el mensaje. No se ha enviado.",
    sin_respuesta: "WhatsApp no ha contestado y puede que el mensaje haya salido. Míralo antes de repetirlo.", sin_conexion: "No hay conexión. Inténtalo otra vez.",
    se_cierra_en_mantenimiento: "Esta avería se tacha sola cuando mantenimiento la termina en su app.", escalada_no_existe: "Ese aviso ya no está.", no_se_puede_reabrir: "Este aviso se cerró en su app y no se puede volver a abrir aquí." };
  var GR = [["estafa", "🚨 Posible estafa"], ["chio", "💶 Decide Chio"], ["contestar", "✍️ Hay que contestar a mano"], ["recepcion", "🔑 Recepción"], ["mantenimiento", "🔧 Mantenimiento"], ["limpieza", "🧺 Limpieza"], ["claude", "📄 Oficina"]];
  var AV = { averia: "Avería", recepcion: "Recepción", limpieza: "Limpieza", chio: "Lo decide Chio", claude: "Oficina", hora_llegada: "Hora de llegada", hora_salida: "Hora de salida" };
  function $(i) { return document.getElementById(i); }
  function esc(s) { return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) { return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]; }); }
  function hm(t) { return new Date(t).toLocaleTimeString("es-ES", { hour: "2-digit", minute: "2-digit", timeZone: "Europe/Madrid" }); }
  function dia(t) { return new Date(t).toLocaleDateString("sv-SE", { timeZone: "Europe/Madrid" }); }
  function dd(f) { var p = String(f).split("-"); return +p[2] + "/" + +p[1]; }
  function cuando(t) { var d = dia(t), h = dia(Date.now()); return d === h ? hm(t) : d === dia(Date.now() - 86400000) ? "ayer" : dd(d); }
  function toast(t) { $("toast").textContent = t; $("toast").hidden = false; clearTimeout(T); T = setTimeout(function () { $("toast").hidden = true; }, 5000); }

  // ───── sesión ─────
  function guardar(s) {
    if (s && !desde) desde = Date.now();
    S = s ? { a: s.access_token || s.a, r: s.refresh_token || s.r, c: s.c || Date.now() + (s.expires_in || 3600) * 1000 } : null; if (!S) desde = 0;
    try { if (S) localStorage.setItem(GUARDA, JSON.stringify({ s: S, d: desde })); else localStorage.removeItem(GUARDA); } catch (e) {}
  }
  async function llamar(ruta, cuerpo, metodo) {
    var h = { apikey: CFG.anon, "Content-Type": "application/json" }, r; if (S) h.Authorization = "Bearer " + S.a;
    try { r = await fetch(CFG.url + ruta, { method: metodo || "POST", headers: h, body: cuerpo === undefined ? undefined : JSON.stringify(cuerpo) }); }
    catch (e) { throw { codigo: "sin_conexion" }; }
    if (r.ok && /^image\//.test(r.headers.get("content-type") || "")) return r.blob();
    var t = await r.text(), j = null; try { j = t ? JSON.parse(t) : null; } catch (e) {}
    if (r.ok) return j;
    throw { codigo: (j && (j.message || j.error_code || (typeof j.error === "string" && j.error))) || "error", estado: r.status };
  }
  function auth(r, c, m) { return llamar("/auth/v1" + r, c, m); }
  // Con dos pestañas abiertas solo renueva una; la otra aprovecha lo que la primera ha guardado.
  async function renovar() {
    try { var g = JSON.parse(localStorage.getItem(GUARDA) || "null"); if (S && g && g.s && g.s.c > S.c) { S = g.s; desde = g.d; } } catch (e) {}
    if (!S || S.c - Date.now() > 120000) return;
    try { var s = await auth("/token?grant_type=refresh_token", { refresh_token: S.r }); if (S) guardar(s); }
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
    guardar(null); L = C = E = ID = FACTOR = null; ULT = ULTC = ""; BORR = {}; Object.keys(FOTOS).forEach(function (k) { if (FOTOS[k].u) URL.revokeObjectURL(FOTOS[k].u); }); FOTOS = {};
    $("lista").innerHTML = ""; $("msgs").innerHTML = ""; $("cab").innerHTML = ""; $("pend").innerHTML = ""; $("txt").value = ""; $("app").classList.remove("abierto");
    ["iPass", "iCod", "iAlta", "qrSec"].forEach(function (i) { if (i === "qrSec") $(i).textContent = ""; else $(i).value = ""; }); $("qr").removeAttribute("src"); $("eLogin").textContent = typeof aviso === "string" ? aviso : ""; paso("pLogin");
  }
  async function entrar(ev) {
    ev.preventDefault(); var m = $("iMail").value.trim(), p = $("iPass").value; $("eLogin").textContent = "";
    if (!m || !p) { $("eLogin").textContent = "Escribe tu correo y tu contraseña."; return; }
    $("bLogin").disabled = true;
    try { guardar(await auth("/token?grant_type=password", { email: m, password: p })); $("iPass").value = ""; await segundo(); }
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
      var r = await auth("/factors/" + FACTOR + "/challenge", {}); desde = 0;
      guardar(await auth("/factors/" + FACTOR + "/verify", { challenge_id: r.id, code: c })); $(campo).value = ""; $("qr").removeAttribute("src"); $("qrSec").textContent = ""; await cargar();
    } catch (e) { $(aviso).textContent = e.codigo === "sin_conexion" ? ERR.sin_conexion : "Código incorrecto o caducado. Espera al siguiente."; }
    $(boton).disabled = false;
  }
  function malo(e, callado) {
    if (e.codigo === "falta_segundo_paso") { segundo().catch(function () { salir(ERR.sin_sesion); }); return; }
    if (e.codigo === "sin_permiso" || e.codigo === "sin_sesion" || e.estado === 401) { salir(ERR[e.codigo] || ERR.sin_sesion); return; }
    if (!L) { paso("pEspera"); $("pEspera").textContent = "No hay conexión. Lo vuelvo a intentar solo…"; setTimeout(function () { if (!L && S) cargar(); }, 5000); return; }
    if (callado) $("sub").textContent = "Sin conexión. Lo que ves puede no estar al día."; else toast(ERR[e.codigo] || "No se ha podido hacer. Inténtalo otra vez.");
  }

  // ───── datos ─────
  async function cargar(callado) {
    try { var dos = await Promise.all([rpc("wa_panel_lista"), rpc("wa_panel_escaladas")]); if (!S && !DEMO) return; L = dos[0]; E = dos[1]; $("gate").hidden = true; $("app").hidden = false; pintaLista(); if (ID) await abrir(ID, true); }
    catch (e) { malo(e, callado); }
  }
  async function abrir(id, sigue) {
    if (!sigue) { ID = id; C = null; ULTC = ""; $("app").classList.add("abierto"); $("pend").innerHTML = ""; $("cab").hidden = true; $("pie").hidden = true; $("msgs").innerHTML = '<p class="vacio">Cargando…</p>'; $("txt").value = BORR[id] || ""; alto(); pintaLista(true); }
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
    document.title = (per ? "(" + per + ") " : "") + "WhatsApp · Loto";
    if (FIL === "escaladas") { pintaEscaladas(q, av); return; }
    var v = L.chats.filter(function (c) { return (!q || [c.nombre, c.telefono, c.piso].join(" ").toLowerCase().indexOf(q) >= 0); });
    $("lista").innerHTML = v.length ? v.map(function (c) {
      return '<button class="ch' + (c.id === ID ? " on" : "") + '" data-c="' + (+c.id) + '"><span class="l1"><b>' + esc(c.nombre || (c.telefono ? "+" + c.telefono : "Cliente")) + "</b><time>" + cuando(c.ts) + '</time></span><div class="l2">' + (c.suyo ? "" : "↪ ") + esc(corto(c)) + "</div>" +
        (c.persona ? '<span class="tg r">Os espera</span>' : c.espera ? '<span class="tg w">Claudia está contestando</span>' : "") + (c.parado && !L.parada ? '<span class="tg w">Claudia parada</span>' : "") + (c.piso ? '<span class="tg">' + esc(c.piso) + " · " + dd(c.llegada) + " a " + dd(c.salida) + "</span>" : "") + (c.sin_leer ? '<span class="tg g">' + (+c.sin_leer) + (c.sin_leer > 1 ? " nuevos" : " nuevo") + "</span>" : "") + "</button>";
    }).join("") : '<p class="vacio">' + (q ? "No hay nadie con ese nombre, teléfono o piso." : "Todavía no ha escrito nadie.") + "</p>";
  }
  function quien(x) { return x.nombre || (x.telefono ? "+" + x.telefono : "Cliente"); }
  function hace(t) { var m = Math.max(0, Math.round((Date.now() - new Date(t)) / 60000)); return m < 60 ? "hace " + m + " min" : m < 1440 ? "hace " + Math.floor(m / 60) + " h" : "hace " + Math.floor(m / 1440) + (m < 2880 ? " día" : " días"); }
  function puede(x) { return x.grupo === "chio" || x.grupo === "estafa" ? L.admin : x.grupo !== "mantenimiento" || x.prueba; }
  function pintaEscaladas(q, av) {
    var ok = function (x) { return !q || [x.nombre, x.telefono, x.piso].concat(x.textos || []).join(" ").toLowerCase().indexOf(q) >= 0; }, h = "", n = 0;
    GR.forEach(function (g) {
      var l = (g[0] === "contestar" ? L.chats.filter(function (c) { return c.persona; }).map(function (c) { return { contacto: c.id, nombre: c.nombre, telefono: c.telefono, piso: c.piso, ts: c.ts, textos: [corto(c)], espera: true }; }) : av.filter(function (x) { return x.grupo === g[0]; })).filter(ok);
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
  function tapa(t) { return String(t || "").replace(/\[\[INSTRUCCIONES\]\]/g, "📍 Instrucciones de llegada de su piso (el código no se enseña aquí)").replace(/\[\[WIFI\]\]/g, "📶 Red y contraseña del wifi (no se enseñan aquí)").replace(/\[\[GUEST_APP\]\]/g, "🔗 Enlace de su Guest App"); }
  function corto(c) { var t = tapa(c.texto); return c.tipo === "image" && /^\[imagen\]?$/.test(t || "[imagen]") ? "📷 Foto" : t || "[" + c.tipo + "]"; }
  function pintaChat(nuevo) {
    var k = JSON.stringify([C, L.parada, E.avisos]); if (k === ULTC) return; ULTC = k;
    var e = C.estancia, todo = L.parada, m = $("msgs"), abajo = nuevo || m.scrollHeight - m.scrollTop - m.clientHeight < 80, y = m.scrollTop, det = m.querySelector("details"), abierto = det && det.open;
    $("cab").hidden = false;
    $("cab").innerHTML = '<button class="bt" id="volver" data-a="volver">← Volver</button><div class="q"><b>' + esc(C.nombre || "Cliente") + "</b><small>" + (C.telefono ? "+" + esc(C.telefono) + " · " : "") + (e ? esc(e.piso) + ", del " + dd(e.llegada) + " al " + dd(e.salida) : "reserva sin identificar") + "</small></div>" +
      (todo ? "" : C.parado ? '<button class="bt v" data-a="seguir">Que siga Claudia</button>' : '<button class="bt r" data-a="parar">Parar a Claudia</button>') + '<button class="bt" data-a="atendido">Atendido</button>';
    $("pend").innerHTML = E.avisos.filter(function (x) { return !x.cerrada && x.contacto === ID; }).map(function (x) { var g = GR.filter(function (y) { return y[0] === x.grupo; })[0]; return '<div class="pe"><span><b>' + (g ? g[1] : "") + "</b> · " + esc(x.textos[x.textos.length - 1]) + "</span>" + (puede(x) ? '<button class="bt v" data-e="' + (+x.id) + '" data-q="solucionar">✓ Solucionado</button>' : "") + "</div>"; }).join("");
    var h = C.avisos.length ? '<details class="av"' + (abierto ? " open" : "") + "><summary>Avisos que ha pasado Claudia (" + C.avisos.length + ")</summary>" + C.avisos.map(function (a) { return "<p><b>" + esc(AV[a.tipo] || a.tipo) + "</b> · " + cuando(a.ts) + (a.prueba ? " · de prueba, no salió" : "") + "<br>" + esc(a.texto) + "</p>"; }).join("") + "</details>" : "", d = "";
    C.mensajes.forEach(function (x) {
      var f = dia(x.ts); if (f !== d) { d = f; h += '<div class="dia">' + (f === dia(Date.now()) ? "Hoy" : dd(f)) + "</div>"; }
      var t = tapa(x.texto), est = { read: " · leído", delivered: " · entregado", failed: " · NO ENTREGADO" }[x.estado] || "";
      h += '<div class="m ' + (x.suyo ? "s" : x.por === "Claudia" ? "" : "p") + '"><div class="h">' + (x.suyo ? "" : "<b>" + esc(x.por) + "</b> · ") + hm(x.ts) + (x.suyo ? "" : est) + "</div>" + (x.foto ? '<span class="f" data-foto="' + (+x.id) + '"><button class="bt" data-v="' + (+x.id) + '">📷 Ver la foto</button></span>' : "") + (x.foto && /^\[imagen\]$/.test(t) ? "" : esc(t || "[" + x.tipo + "]")) + "</div>";
    });
    m.innerHTML = h; C.mensajes.forEach(function (x) { if (FOTOS[x.id] && FOTOS[x.id].u) ponFoto(x.id); }); m.scrollTop = abajo ? m.scrollHeight : y;
    $("pie").hidden = false; $("env").disabled = ENV || !C.dentro_24h; $("txt").disabled = !C.dentro_24h;
    $("nota").innerHTML = !C.dentro_24h ? ERR.fuera_de_24h : (C.borrador ? '<button class="bt" data-a="borrador">Usar lo que proponía Claudia</button> ' : "") + (todo ? "Claudia está parada en todas las conversaciones." : C.parado ? (C.fijo ? "Claudia está parada aquí" + (C.parado_por ? " por " + esc(C.parado_por) : "") + " hasta que pulses «Que siga Claudia»." : "Ha contestado " + esc(C.parado_por || "una persona") + ". Claudia vuelve si el cliente escribe y nadie le contesta en 15 minutos.") : "Contesta Claudia. Si escribes tú, ella se aparta de esta conversación.");
  }
  function ponFoto(id) { var s = document.querySelector('[data-foto="' + id + '"]'); if (!s) return; var i = new Image(); i.alt = "Foto del cliente"; i.src = FOTOS[id].u; s.replaceChildren(i); }
  async function foto(id, b) { b.disabled = true; b.textContent = "Cargando…"; try { var x = await funcion({ foto: id }); FOTOS[id] = { u: URL.createObjectURL(x) }; ponFoto(id); } catch (e) { b.disabled = false; b.textContent = "📷 Ver la foto"; if (e.codigo === "foto_no_existe") toast("La foto ya no está en WhatsApp."); else malo(e); } }
  function alto() { var t = $("txt"); t.style.height = "auto"; t.style.height = Math.min(t.scrollHeight + 2, 180) + "px"; }
  async function enviar() {
    var id = ID, t = $("txt").value.trim(); if (!t || ENV || !id) return; ENV = true; $("env").disabled = true; $("env").textContent = "Enviando…";
    try { var r = await funcion({ contacto: id, texto: t }); delete BORR[id]; if (ID === id) { $("txt").value = ""; alto(); } if (r && r.aviso) toast("Enviado, pero no ha quedado apuntado en la conversación. No lo repitas."); await cargar(true); var m = $("msgs"); m.scrollTop = m.scrollHeight; }
    catch (e) { malo(e); }
    ENV = false; $("env").textContent = "Enviar"; $("env").disabled = !(C && C.dentro_24h);
  }
  async function escalada(b) { b.disabled = true; try { await rpc("wa_panel_escalada", { p_id: +b.dataset.e, p_accion: b.dataset.q }); toast(b.dataset.q === "solucionar" ? "Solucionado. Queda tachado en «Solucionadas»." : "Vuelve a estar pendiente."); await cargar(true); } catch (e) { b.disabled = false; malo(e); } }
  async function bot(a, c, ok) { try { await rpc("wa_panel_bot", { p_accion: a, p_contacto: c }); toast(ok); await cargar(true); } catch (e) { malo(e); } }
  function volver() { ID = C = null; ULTC = ""; $("app").classList.remove("abierto"); $("pend").innerHTML = ""; $("cab").hidden = true; $("pie").hidden = true; $("msgs").innerHTML = '<p class="vacio">Elige una conversación.</p>'; pintaLista(true); }

  document.addEventListener("click", function (ev) {
    var b = ev.target.closest("button"); if (!b) return;
    if (b.dataset.e) { escalada(b); return; }
    if (b.dataset.c) { abrir(+b.dataset.c).catch(malo); return; } if (b.dataset.f) { FIL = b.dataset.f; pintaLista(true); return; } if (b.dataset.v) { foto(+b.dataset.v, b); return; }
    var a = b.dataset.a;
    if (a === "tachadas") { TACH = !TACH; pintaLista(true); } else if (a === "salir") salir(); else if (a === "volver") volver();
    else if (a === "parar") bot("parar", ID, "Claudia ya no contesta a este cliente."); else if (a === "seguir") bot("seguir", ID, "Claudia vuelve a contestar a este cliente.");
    else if (a === "atendido") bot("atendido", ID, "Marcada como atendida.");
    else if (a === "borrador" && C && C.borrador) { $("txt").value = BORR[ID] = C.borrador; alto(); $("txt").focus(); }
    else if (b.id === "env") enviar();
    else if (b.id === "bTodo") { if (L.parada) bot("seguir_todo", null, "Claudia vuelve a contestar."); else if (confirm("¿Parar a Claudia en TODAS las conversaciones? Tendréis que contestar vosotros.")) bot("parar_todo", null, "Claudia está parada en todas."); }
  });
  $("pLogin").addEventListener("submit", entrar);
  $("pAlta").addEventListener("submit", function (e) { e.preventDefault(); verificar("iAlta", "eAlta", "bAlta"); });
  $("pCod").addEventListener("submit", function (e) { e.preventDefault(); verificar("iCod", "eCod", "bCod"); });
  $("q").addEventListener("input", function () { if (L) pintaLista(); });
  $("txt").addEventListener("input", function () { if (ID) BORR[ID] = this.value; alto(); });
  $("txt").addEventListener("keydown", function (e) { if (e.key === "Enter" && (e.ctrlKey || e.metaKey)) { e.preventDefault(); enviar(); } });
  setInterval(function () { if (!document.hidden && L && (S || DEMO) && !ENV) cargar(true); }, 10000);
  document.addEventListener("visibilitychange", function () { if (!document.hidden && L && (S || DEMO)) cargar(true); });

  // ───── demostración ─────
  var D = null;
  function demo(f, a) {
    var ya = Date.now(), iso = function (min) { return new Date(ya - min * 60000).toISOString(); }, d = function (n) { return dia(ya + n * 86400000); };
    if (!D) D = { parada: false, n: 100, e: [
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
    if (a.foto) return new Promise(function (ok) { var k = document.createElement("canvas"); k.width = 320; k.height = 220; var g = k.getContext("2d"); g.fillStyle = "#8aa"; g.fillRect(0, 0, 320, 220); g.fillStyle = "#fff"; g.font = "20px sans-serif"; g.fillText("Foto de ejemplo", 85, 115); k.toBlob(ok); });
    if (f === "enviar") { c.ms.push([0, a.texto, 0, "text", "Chio"]); c.parado = true; c.por = "Chio"; return { ok: true }; }
    if (f === "wa_panel_escaladas") return { avisos: D.e.map(function (x) { var z = D.c.filter(function (y) { return y.id === x.contacto; })[0]; return Object.assign({ nombre: z.nombre, telefono: z.telefono, cerrada: null }, x); }), contestadas: D.c.filter(function (x) { return !ult(x)[0] && ult(x)[4]; }).map(function (x) { return { contacto: x.id, nombre: x.nombre, telefono: x.telefono, ts: iso(ult(x)[2]), por: ult(x)[4] }; }) };
    if (f === "wa_panel_escalada") { D.e.forEach(function (x) { if (x.id === a.p_id) { var si = a.p_accion === "solucionar"; x.cerrada = si ? iso(0) : null; x.por = si ? "Chio" : null; x.a_mano = si; } }); return null; }
    if (f === "wa_panel_bot") { if (/todo/.test(a.p_accion)) D.parada = a.p_accion === "parar_todo"; else if (a.p_accion === "atendido") c.hecho = true; else { c.parado = c.fijo = a.p_accion === "parar"; c.por = "Chio"; } return null; }
    if (f === "wa_panel_chat") return { id: c.id, nombre: c.nombre, telefono: c.telefono, parado: !!c.parado, fijo: !!c.fijo, parado_por: c.por, dentro_24h: ult(c)[2] < 1440, borrador: ult(c)[0] ? c.borr : null, avisos: c.avisos, estancia: c.piso ? { piso: c.piso, llegada: d(-1), salida: d(3) } : null, mensajes: c.ms.map(function (m, i) { return { id: c.id * 100 + i, ts: iso(m[2]), suyo: !!m[0], tipo: m[3] || "text", texto: m[1], foto: m[3] === "image", estado: m[0] ? null : "read", por: m[0] ? null : m[4] || "Claudia" }; }) };
    return { yo: "Chio", admin: true, parada: D.parada, prueba: true, chats: D.c.map(function (x) { var u = ult(x), w = !!u[0] && !x.hecho; return { id: x.id, nombre: x.nombre, telefono: x.telefono, ts: iso(u[2]), texto: u[1], tipo: u[3] || "text", suyo: !!u[0], espera: w, persona: w, parado: !!x.parado || D.parada, piso: x.piso, llegada: d(-1), salida: d(3), sin_leer: 0 }; }).sort(function (p, q) { return q.persona - p.persona || (q.ts > p.ts ? 1 : -1); }) };
  }

  function verPass(si) { $("iPass").type = si ? "text" : "password"; $("verPass").textContent = si ? "Ocultar" : "Ver"; $("verPass").setAttribute("aria-pressed", String(si)); }
  $("verPass").addEventListener("click", function () { verPass($("iPass").type === "password"); $("iPass").focus(); });
  $("pLogin").addEventListener("submit", function () { verPass(false); });
  window.LOTO_WA_V = V;
  if (DEMO) cargar();
  else {
    try { var g = JSON.parse(localStorage.getItem(GUARDA) || "null"); if (g && g.s && Date.now() - g.d < DURA) { desde = g.d; S = g.s; } else localStorage.removeItem(GUARDA); } catch (e) {}
    if (S) { paso("pEspera"); cargar(); } else paso("pLogin");
  }
})();
