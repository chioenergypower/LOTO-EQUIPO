// Catálogo público de pisos: idioma, filtro por personas, selección (?v=luna,sol) y fotos ampliadas. «Me gusta este» abre WhatsApp con el mensaje escrito; lo envía el cliente. Las fechas se recuerdan solo mientras la pestaña está abierta.
(function () {
  "use strict";
  var H = document.documentElement, $ = function (i) { return document.getElementById(i); }, q = new URLSearchParams(location.search), todo = function (s) { return [].slice.call(document.querySelectorAll(s)); };
  function pon(l) { H.lang = l; todo(".idi button").forEach(function (b) { b.setAttribute("aria-pressed", b.value === l); }); todo("a[data-i]").forEach(function (a) { var u = new URL(a.href); u.searchParams.set("l", l); a.href = u; }); }
  var l = (q.get("l") || navigator.language || "es").slice(0, 2).toLowerCase(); pon(/^(es|en|fr)$/.test(l) ? l : /^(ca|gl|eu)$/.test(l) ? "es" : "en");
  todo(".idi button").forEach(function (b) { b.onclick = function () { pon(b.value); }; });
  var L = $("lista");
  if (L) {
    var v = (q.get("v") || "").toLowerCase().split(",").filter(Boolean), li = [].slice.call(L.children), sel = li.filter(function (x) { return v.indexOf(x.dataset.s) >= 0; });
    var filtra = function (n) { var k = 0; li.forEach(function (x) { var si = sel.length ? sel.indexOf(x) >= 0 : n === "p" ? x.dataset.p === "1" : n === "0" || x.dataset.n === n || x.dataset.t === n; x.hidden = !si; k += si; }); $("fil").querySelectorAll("button").forEach(function (b) { b.setAttribute("aria-pressed", b.value === n); }); };
    if (sel.length) { sel.sort(function (a, b) { return v.indexOf(a.dataset.s) - v.indexOf(b.dataset.s); }).forEach(function (x) { L.appendChild(x); }); $("fil").hidden = true; $("todos").hidden = false; }
    $("fil").onclick = function (e) { var b = e.target.closest("button"); if (b) filtra(b.value); }; filtra("0");
  }
  var G = $("gus");
  if (G) {
    var gl = $("gl"), gs = $("gs"), gp = $("gp"), hoy = new Date(), dos = function (x) { return (x < 10 ? "0" : "") + x; }, iso = function (d) { return d.getFullYear() + "-" + dos(d.getMonth() + 1) + "-" + dos(d.getDate()); };
    try { var M = JSON.parse(sessionStorage.getItem("loto_fechas") || "{}"); if (M.l >= iso(hoy)) { gl.value = M.l; gs.value = M.s || ""; } gp.value = M.p || ""; if (gp.selectedIndex < 0) gp.value = ""; } catch (e) { /* sin memoria */ }
    gl.min = iso(hoy);
    var mira = function () { if (gl.value) { var d = new Date(gl.value + "T12:00"); d.setDate(d.getDate() + 1); gs.min = iso(d); } var mal = !!(gl.value && gs.value && gs.value <= gl.value); $("gm").hidden = !mal; try { sessionStorage.setItem("loto_fechas", JSON.stringify({ l: gl.value, s: gs.value, p: gp.value })); } catch (e) { /* sin memoria */ } return !mal; };
    G.addEventListener("change", mira); mira();
    G.onsubmit = function (e) {
      e.preventDefault(); if (!mira()) { gs.focus(); return; }
      var T = { es: ["¡Hola! Me gusta este apartamento: ", "Llegada", "Salida", "Personas"], en: ["Hi! I like this apartment: ", "Arrival", "Departure", "Guests"], fr: ["Bonjour ! J’aime cet appartement : ", "Arrivée", "Départ", "Personnes"] }[H.lang], f = function (x) { return x.split("-").reverse().join("/"); };
      var m = T[0] + G.dataset.n + " 😊" + (gl.value ? "\n" + T[1] + ": " + f(gl.value) : "") + (gs.value ? "\n" + T[2] + ": " + f(gs.value) : "") + (gp.value ? "\n" + T[3] + ": " + gp.value : "") + "\n" + G.dataset.u;
      location.href = "https://wa.me/" + G.dataset.wa + "?text=" + encodeURIComponent(m);
    };
  }
  var V = $("v"), F = todo(".pase button"), i = 0, de = null;
  if (!V) return;
  function ve(n) { i = (n + F.length) % F.length; var m = F[i].firstElementChild; $("vi").src = m.src; $("vi").alt = m.alt; $("vn").textContent = i + 1 + " / " + F.length; }
  function cierra() { V.hidden = true; document.body.style.overflow = ""; if (de) de.focus(); }
  F.forEach(function (b, n) { b.onclick = function () { de = b; ve(n); V.hidden = false; document.body.style.overflow = "hidden"; $("vx").focus(); }; });
  $("vx").onclick = cierra; $("va").onclick = function () { ve(i - 1); }; $("vs").onclick = function () { ve(i + 1); }; V.onclick = function (e) { if (e.target === V) cierra(); };
  document.addEventListener("keydown", function (e) { if (V.hidden) return; if (e.key === "Escape") cierra(); if (e.key === "ArrowLeft") ve(i - 1); if (e.key === "ArrowRight") ve(i + 1); });
  var x0 = null; V.addEventListener("touchstart", function (e) { x0 = e.touches.length === 1 ? e.touches[0].clientX : null; }, { passive: true }); V.addEventListener("touchend", function (e) { if (x0 === null) return; var d = e.changedTouches[0].clientX - x0; if (Math.abs(d) > 50) ve(i + (d < 0 ? 1 : -1)); x0 = null; });
})();
