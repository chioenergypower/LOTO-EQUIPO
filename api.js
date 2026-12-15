// Capa común de las webs del equipo: clave del enlace personal + llamadas a la base de datos.
(function () {
  // 15/12: cada app guarda SU clave (loto_k_<app>). Antes había una sola para todas: abrir en el mismo móvil
  // la app de otra persona (p. ej. Limpieza de José Luis) dejaba el Panel y Recepción de Chio sin cargar.
  var K = null, seg = location.pathname.split("/").filter(Boolean), APP = "raiz";
  if (seg.length) { APP = seg[seg.length - 1].indexOf(".") > 0 ? (seg[seg.length - 2] || "raiz") : seg[seg.length - 1]; }
  if (APP === "recepcion-prueba") APP = "recepcion";
  var KA = "loto_k_" + APP;
  try {
    var m = /[#&]k=([A-Za-z0-9]+)/.exec(location.hash || "");
    // 15/12 (Chio perdió el Panel): un enlace solo guarda la llave de SU app; la común «loto_k» ya no se pisa.
    if (m) { K = m[1]; try { localStorage.setItem(KA, K); if (!localStorage.getItem("loto_k")) localStorage.setItem("loto_k", K); } catch (e) {} }
    else { try { K = localStorage.getItem(KA) || localStorage.getItem("loto_k"); } catch (e) {} }
  } catch (e) {}
  // Pide al navegador que no borre lo guardado (Safari lo borra a los 7 días sin usar si no se le pide).
  try { if (navigator.storage && navigator.storage.persist) navigator.storage.persist(); } catch (e) {}
  window.lotoClave = function () { return K; };
  window.lotoGuardarClave = function (k) { try { localStorage.setItem(KA, k); } catch (e) {} K = k; };
  window.lotoProbarClave = function (k) { K = k; };
  window.lotoOlvidar = function () { try { localStorage.removeItem(KA); } catch (e) {} K = null; };
  // Todas las llaves guardadas en este móvil (la de esta app primero), para que el Panel encuentre la de Chio solo.
  window.lotoCandidatas = function () { var v = [], x; try { x = localStorage.getItem(KA); if (x) v.push(x); for (var i = 0; i < localStorage.length; i++) { var n = localStorage.key(i); if (n && n.indexOf("loto_k") === 0) { x = localStorage.getItem(n); if (x && /^[A-Za-z0-9]+$/.test(x) && v.indexOf(x) < 0) v.push(x); } } } catch (e) {} return v; };
  // rpc("mi_dia") o rpc("tarea", {p_id: 3, p_accion: "empezar"}). Devuelve los datos o lanza Error con .codigo
  window.rpc = async function (fn, args) {
    var body = Object.assign({ p_k: K }, args || {});
    var r;
    try {
      r = await fetch(window.LOTO.url + "/rest/v1/rpc/" + fn, {
        method: "POST",
        headers: { "Content-Type": "application/json", apikey: window.LOTO.anon },
        body: JSON.stringify(body)
      });
    } catch (e) { var er = new Error("sin_conexion"); er.codigo = "sin_conexion"; throw er; }
    if (r.ok) { var t = await r.text(); return t ? JSON.parse(t) : null; }
    var j = {}; try { j = await r.json(); } catch (e) {}
    var err = new Error(j.message || "error"); err.codigo = j.message || "error"; throw err;
  };
})();
