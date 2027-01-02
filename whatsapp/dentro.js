// Mete la pantalla de WhatsApp dentro de otra app nuestra (Recepción y panel de Chio).
// Es la misma pantalla, con su propia entrada: la app que la enseña no ve ni guarda ningún dato de clientes, solo cuántos esperan.
(function () {
  "use strict";
  var V = "2027-01-02-w15", caja = null, marco = null, visto = false, abierto = false, listo = false, API = window.LotoWA = { n: 0, cambia: null };
  var DEMO = /[?&]wademo=1(&|$)/.test(location.search);
  function crea() {
    if (caja) return;
    var s = document.createElement("style"); s.textContent = "#wafr{position:fixed;left:0;right:0;z-index:22;background:#0f141b}#wafr[hidden]{display:none}#wafr iframe{display:block;width:100%;height:100%;border:0}body.wa-on{overflow:hidden}body.wa-on #fab,body.wa-on #clb{display:none!important}";
    document.head.appendChild(s); caja = document.createElement("div"); caja.id = "wafr"; caja.hidden = true;
    marco = document.createElement("iframe"); marco.title = "WhatsApp de clientes"; marco.allow = "microphone; camera"; marco.src = "../whatsapp/?dentro=1" + (DEMO ? "&demo=1" : "");
    caja.appendChild(marco); document.body.appendChild(caja);
  }
  function di() { if (marco && listo) marco.contentWindow.postMessage({ loto_wa_ver: visto }, location.origin); }
  function mide() {
    if (!visto) return; var nav = document.querySelector("nav"), v = window.visualViewport, alto = v ? v.height : innerHeight, y = v ? v.offsetTop : 0;
    var top = abierto && innerWidth <= 760 ? 0 : Math.max(0, nav ? nav.getBoundingClientRect().bottom : 0);
    caja.style.top = (y + top) + "px"; caja.style.height = Math.max(200, alto - top) + "px";
  }
  API.ver = function (si) {
    si = !!si; if (si) crea(); if (!caja) return; if (si === visto) { mide(); return; }
    visto = si; caja.hidden = !si; document.body.classList.toggle("wa-on", si); if (si) { window.scrollTo(0, 0); var on = document.querySelector("nav .on"); if (on) on.scrollIntoView({ block: "nearest", inline: "center" }); } mide(); di();
  };
  API.ocupado = function () { try { return !!(listo && marco.contentWindow.lotoWaOcupado()); } catch (e) { return false; } };
  // Si en este aparato ya se ha entrado, se deja abierta por detrás para poder avisar de cuántos esperan.
  API.avisar = function () { var hay = false; try { hay = !!localStorage.getItem("loto_wa"); } catch (e) {} if (hay || DEMO) crea(); };
  addEventListener("message", function (e) {
    if (!marco || e.source !== marco.contentWindow || e.origin !== location.origin || !e.data || e.data.loto_wa !== 1) return;
    var n = +e.data.n || 0; if (!listo) { listo = true; di(); } abierto = !!e.data.abierto; mide();
    if (n !== API.n) { API.n = n; if (API.cambia) API.cambia(n); }
  });
  addEventListener("resize", mide); if (window.visualViewport) { visualViewport.addEventListener("resize", mide); visualViewport.addEventListener("scroll", mide); }
  API.v = V;
})();
