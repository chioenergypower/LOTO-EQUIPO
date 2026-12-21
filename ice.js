/* 21/12/2026 · Orden de Chio: cambiar una reserva en ICNEA desde el panel de Chio y desde la app de Recepción.
   La base hace el trabajo (public.rec_icnea, sql/181 → privado.icnea_claude, la misma puerta que usa Claude recepción).
   Siempre en dos pasos: «Comprobar» (no cambia nada) y luego «Hacerlo». Después se vuelve a leer la ficha.
   Solo necesita window.rpc (api.js). Lo que se escribe se guarda en ICE, así que si la app se repinta no se pierde. */
(function () {
  var ICE = window.ICE = { num: "", fi: null, carga: false, msg: "", cls: "", acc: "", f: {}, plan: null };
  var EST = { requested: "Pedida (sin confirmar)", to_be_paid: "Por pagar", pre_paid: "Prepagada (sin confirmar)", confirmed: "Confirmada", reminded: "Confirmada", arrived: "Alojado", departed: "Ya salió", closed: "Cerrada", cancelled: "CANCELADA" };
  var ACC = [
    ["cambiar_piso", "🏠 Cambiar de piso"], ["confirmar_reserva", "✅ Confirmar"], ["cambiar_fechas", "📅 Fechas / quitar noches"],
    ["cambiar_total", "💶 Cambiar el total"], ["apuntar_pago", "💳 Apuntar un pago"], ["cancelar_reserva", "✖ Cancelar"]];
  var CSS = ".ice{margin-top:4px}.ice input,.ice select{font:inherit;padding:9px;border:1px solid #c9bccf;border-radius:10px;width:100%;box-sizing:border-box;background:#fff;color:#2d2433;min-height:40px}" +
    ".ice .ib{font:inherit;font-size:14px;padding:9px 12px;border-radius:10px;border:1px solid #c9bccf;background:#f6f1f8;color:#2d2433;cursor:pointer;margin:6px 6px 0 0;min-height:40px}" +
    ".ice .ib.on{background:#5b3f6b;color:#fff;border-color:#5b3f6b}.ice .ib.go{background:#1f7a3a;color:#fff;border-color:#1f7a3a}.ice .ib.no{background:#b3261e;color:#fff;border-color:#b3261e}.ice .ib[disabled]{opacity:.5}" +
    ".ice .im{margin-top:10px;padding:9px 11px;border-radius:10px;background:#eef0fb;color:#2d2433;white-space:pre-line}.ice .im.ok{background:#e5f4ea}.ice .im.mal{background:#fdeceb}" +
    ".ice .ig{display:grid;grid-template-columns:1fr 1fr;gap:8px;margin-top:8px}.ice .il{font-size:13px;opacity:.75;display:block;margin-bottom:2px}" +
    ".ice .ifi{margin-top:10px;padding:10px;border-radius:10px;background:#faf7fb;border:1px solid #eee3f1;line-height:1.55;color:#2d2433}.ice .row1{display:flex;gap:6px;align-items:center}";
  function css() { if (document.getElementById("icecss")) return; var s = document.createElement("style"); s.id = "icecss"; s.textContent = CSS; document.head.appendChild(s); }
  function e(s) { return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) { return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]; }); }
  function fd(d) { if (!d) return "—"; var p = String(d).slice(0, 10).split("-"); return p[2] + "/" + p[1] + "/" + p[0]; }
  function eur(n) { return n == null || n === "" ? "—" : (Math.round(+n * 100) / 100).toLocaleString("es-ES") + " €"; }
  function num(v) { v = String(v == null ? "" : v).replace(/[\s€]/g, ""); if (v.indexOf(",") >= 0) v = v.replace(/\./g, "").replace(",", "."); return v === "" ? null : (/^\d+(\.\d+)?$/.test(v) ? +v : NaN); }
  function pinta() { css(); var z = document.getElementById("icez"); if (z) z.innerHTML = window.iceZona(); }
  function campo(k, lab, extra) { return '<div><span class="il">' + lab + '</span><input data-ice="' + k + '" value="' + e(ICE.f[k] == null ? "" : ICE.f[k]) + '"' + (extra || "") + ' oninput="iceIn(this)"></div>'; }
  window.iceIn = function (el) { ICE.f[el.getAttribute("data-ice")] = el.value; if (ICE.plan) { ICE.plan = null; ICE.msg = ""; var b = document.getElementById("icego"); if (b) b.remove(); var m = document.getElementById("icem"); if (m) m.remove(); } };
  window.iceZona = function () {
    css();
    var h = '<div class="row1"><input inputmode="numeric" placeholder="Nº de reserva de ICNEA" value="' + e(ICE.num) + '" oninput="ICE.num=this.value"><button type="button" class="ib" style="margin:0;white-space:nowrap" onclick="iceVer()"' + (ICE.carga ? " disabled" : "") + '>🔎 Ver</button></div>';
    var r = ICE.fi;
    if (r) {
      var d = r.dinero || {}, pe = r.personas || {}, gente = (+pe.adultos || 0) + (+pe.ninos || 0);
      h += '<div class="ifi"><b>🏠 ' + e(r.apartamento) + '</b> · ' + e(EST[r.estado] || r.estado) + '<br>👤 ' + e((r.cliente && r.cliente.nombre) || "—") + (gente ? " · " + gente + (gente === 1 ? " persona" : " personas") : "") +
        '<br>📅 ' + fd(r.entrada) + ' → ' + fd(r.salida) + ' · ' + (r.noches || "?") + (r.noches === 1 ? " noche" : " noches") +
        '<br>💶 Total ' + eur(d.total) + ' · pagado ' + eur(d.pagado) + ' · falta ' + eur(d.pendiente) + '<br><span style="opacity:.75">Canal: ' + e(r.canal || "—") + '</span></div>';
      if (r.estado === "cancelled") h += '<div class="im">Esta reserva está cancelada: no se puede cambiar.</div>';
      else {
        h += '<div>' + ACC.filter(function (a) { return !(a[0] === "confirmar_reserva" && /confirmed|reminded|arrived|departed|closed/.test(r.estado)); })
          .map(function (a) { return '<button type="button" class="ib' + (ICE.acc === a[0] ? " on" : "") + '" onclick="iceAcc(\'' + a[0] + '\')">' + a[1] + '</button>'; }).join("") + '</div>';
        var a = ICE.acc;
        if (a === "cambiar_piso") h += '<div style="margin-top:8px"><span class="il">Piso nuevo (mismas fechas y mismo precio)</span><select data-ice="destino" onchange="iceIn(this)"><option value="">Elige el piso…</option>' +
          (ICE.pisos || []).filter(function (p) { return p !== r.apartamento; }).map(function (p) { return '<option' + (ICE.f.destino === p ? " selected" : "") + '>' + e(p) + '</option>'; }).join("") + '</select></div>';
        if (a === "cambiar_fechas") h += '<div class="ig">' + campo("entrada", "Entrada", ' type="date"') + campo("salida", "Salida", ' type="date"') + '</div><div class="ig">' + campo("total", "Total nuevo (€)", ' inputmode="decimal" placeholder="Ej.: 350"') + '<div></div></div>';
        if (a === "cambiar_total") h += '<div class="ig">' + campo("total", "Total nuevo (€)", ' inputmode="decimal" placeholder="Ej.: 350"') + '<div></div></div>';
        if (a === "apuntar_pago") h += '<div class="ig">' + campo("importe", "Importe pagado (€)", ' inputmode="decimal" placeholder="Ej.: 100"') + '<div></div></div><div class="im">Ojo: ICNEA a veces tarda en enseñar el pago. Apúntalo UNA sola vez.</div>';
        if (a === "cancelar_reserva") h += '<div style="margin-top:8px">' + campo("motivo", "Motivo (para el registro, sin datos del cliente)", ' placeholder="Ej.: no pagó a tiempo"') + '</div>';
        if (a) h += '<div><button type="button" class="ib" onclick="iceHacer(true)"' + (ICE.carga ? " disabled" : "") + '>🔍 Comprobar</button>' +
          (ICE.plan ? '<button type="button" id="icego" class="ib ' + (a === "cancelar_reserva" ? "no" : "go") + '" onclick="iceHacer(false)"' + (ICE.carga ? " disabled" : "") + '>✔ Hacerlo en ICNEA</button>' : '') + '</div>';
      }
    }
    if (ICE.msg) h += '<div id="icem" class="im ' + (ICE.cls || "") + '">' + e(ICE.msg) + '</div>';
    return h;
  };
  window.iceAcc = function (a) { ICE.acc = ICE.acc === a ? "" : a; ICE.plan = null; ICE.msg = ""; ICE.f = {};
    if (a === "cambiar_fechas" && ICE.fi) { ICE.f.entrada = ICE.fi.entrada; ICE.f.salida = ICE.fi.salida; }
    pinta(); };
  window.iceDesde = function (n) { ICE.num = String(n || ""); iceVer(); };
  window.iceVer = async function () {
    var n = String(ICE.num || "").replace(/\D/g, "");
    if (!/^\d{3,9}$/.test(n)) { ICE.msg = "Escribe el nº de reserva de ICNEA (solo cifras)."; ICE.cls = "mal"; pinta(); return; }
    if (ICE.carga) return; ICE.carga = true; ICE.fi = null; ICE.acc = ""; ICE.plan = null; ICE.f = {}; ICE.msg = "Mirando en ICNEA…"; ICE.cls = ""; pinta();
    try {
      var r = await rpc("rec_icnea", { p_accion: "ver", p: { numero: n } });
      ICE.pisos = r && r.pisos || [];
      if (r && r.ok && r.reserva && r.reserva.encontrada !== false) { ICE.fi = r.reserva; ICE.msg = ""; }
      else { ICE.msg = (r && (r.motivo || r.error)) || "No encuentro esa reserva en ICNEA."; ICE.cls = "mal"; }
    } catch (x) { ICE.msg = x.codigo === "sin_conexion" ? "Sin conexión." : "No se ha podido mirar (" + (x.codigo || "error") + ")."; ICE.cls = "mal"; }
    ICE.carga = false; pinta();
  };
  function datos() {
    var a = ICE.acc, f = ICE.f, p = { numero: String(ICE.num).replace(/\D/g, "") };
    if (a === "cambiar_piso") { if (!f.destino) return "Elige el piso nuevo."; p.apartamento_destino = f.destino; }
    if (a === "cambiar_fechas" || a === "cambiar_total") {
      var t = num(f.total); if (t === null || isNaN(t) || t <= 0) return "Escribe el total nuevo, solo el número (ej.: 350,50).";
      p.total = t;
      if (a === "cambiar_fechas") { if (!f.entrada || !f.salida) return "Pon la entrada y la salida."; if (f.salida <= f.entrada) return "La salida tiene que ser después de la entrada."; p.entrada = f.entrada; p.salida = f.salida; }
    }
    if (a === "apuntar_pago") { var i = num(f.importe); if (i === null || isNaN(i) || i <= 0) return "Escribe el importe, solo el número."; p.importe = i; }
    if (a === "cancelar_reserva") { if (String(f.motivo || "").trim().length < 3) return "Escribe el motivo."; p.motivo = String(f.motivo).trim(); }
    return p;
  }
  function plan(r, a) {
    var q = r.quedaria || r.despues, t = [];
    if (q) t.push("Quedaría: " + (q.apartamento || "") + " · " + fd(q.entrada) + " → " + fd(q.salida) + (q.total != null ? " · " + eur(q.total) : ""));
    if (r.noches_que_se_quitan && r.noches_que_se_quitan.length) t.push("Se quitan las noches: " + r.noches_que_se_quitan.map(fd).join(", "));
    if (a === "cambiar_total" && r.total_pedido != null) t.push("Total: " + eur(r.total_antes) + " → " + eur(r.total_pedido));
    if (a === "apuntar_pago") t.push("Se apuntaría un pago de " + eur(r.importe) + " (ahora pagado " + eur(r.pagado_antes) + ")");
    if (a === "cancelar_reserva") t.push("Se CANCELA la reserva en ICNEA" + (r.pagado ? " (tiene " + eur(r.pagado) + " pagados: la devolución la decide Chio)" : "") + ".");
    if (a === "confirmar_reserva") t.push("Pasa a «confirmada».");
    return "Se puede hacer. " + (t.join("\n") || "") + "\nSi está bien, pulsa «Hacerlo en ICNEA».";
  }
  window.iceHacer = async function (ensayo) {
    var a = ICE.acc, p = datos();
    if (typeof p === "string") { ICE.msg = p; ICE.cls = "mal"; ICE.plan = null; pinta(); return; }
    if (ICE.carga) return; p.ensayo = !!ensayo;
    ICE.carga = true; ICE.msg = ensayo ? "Comprobando en ICNEA… (no se cambia nada)" : "Cambiando en ICNEA… puede tardar un poco."; ICE.cls = ""; pinta();
    var r = null, err = "";
    try { r = await rpc("rec_icnea", { p_accion: a, p: p }); } catch (x) { err = x.codigo === "sin_conexion" ? "Sin conexión." : "Error (" + (x.codigo || "error") + ")."; }
    ICE.carga = false;
    if (err) { ICE.msg = err + (ensayo ? "" : " Puede que sí se haya hecho: pulsa «Ver» antes de repetir."); ICE.cls = "mal"; ICE.plan = null; pinta(); return; }
    if (!r || !r.ok) { ICE.msg = String((r && (r.motivo || r.aviso || r.error || r.icnea_dice)) || "No se ha podido."); ICE.cls = "mal"; ICE.plan = null; pinta(); return; }
    if (ensayo) { ICE.plan = r; ICE.msg = r.sin_cambios ? "No hace falta: " + (r.motivo || "ya está así") + "." : plan(r, a); ICE.cls = r.sin_cambios ? "" : "ok"; if (r.sin_cambios) ICE.plan = null; pinta(); return; }
    var txt = "✔ Hecho en ICNEA." + (r.siguiente ? "\n" + r.siguiente : "") + (r.ojo ? "\n" + r.ojo : "") + (r.campos_cambiados ? "\n⚠️ ICNEA cambió también: " + [].concat(r.campos_cambiados).join(", ") + ". Avisa a Chio." : "");
    ICE.acc = ""; ICE.plan = null; ICE.f = {};
    await iceVer(); ICE.msg = txt; ICE.cls = "ok"; pinta();
  };
})();
