// Nota de voz: el navegador graba en WebM y WhatsApp solo la acepta en OGG. Aquí se cambia el envoltorio; el sonido (Opus) es el mismo.
(function (raiz) {
  "use strict";
  var MADRES = { 0x1A45DFA3: 1, 0x18538067: 1, 0x1F43B675: 1, 0x1654AE6B: 1, 0xAE: 1, 0xA0: 1 };
  function leerWebm(b) {
    var i = 0, cab = null, p = [];
    function vint(marca) { var x = b[i], n = 1, m = 128; if (!x) throw new Error("webm"); while (!(x & m)) { m >>= 1; n++; } var v = marca ? x : x & (m - 1), unos = (x & (m - 1)) === m - 1; for (var k = 1; k < n; k++) { var y = b[i + k]; if (y !== 255) unos = false; v = v * 256 + y; } i += n; return { v: v, sinFin: unos }; }
    while (i < b.length - 1) {
      var id = vint(true).v, t = vint(false); if (MADRES[id]) { if (id === 0x1A45DFA3) i += t.v; continue; }
      if (t.sinFin) throw new Error("webm"); var fin = i + t.v; if (fin > b.length) break;
      if (id === 0x63A2) cab = b.slice(i, fin);
      else if (id === 0xA3 || id === 0xA1) { vint(false); if (b[i + 2] & 6) throw new Error("webm"); p.push(b.slice(i + 3, fin)); }
      i = fin;
    }
    if (!cab || String.fromCharCode.apply(null, cab.slice(0, 8)) !== "OpusHead" || !p.length) throw new Error("webm");
    return { cab: cab, paquetes: p };
  }
  function muestras(p) {
    var c = p[0] >> 3, ms = c < 12 ? [10, 20, 40, 60][c & 3] : c < 16 ? [10, 20][c & 1] : [2.5, 5, 10, 20][c & 3], n = p[0] & 3;
    return ms * 48 * (n === 0 ? 1 : n < 3 ? 2 : p[1] & 63);
  }
  var TABLA = (function () { var t = new Uint32Array(256); for (var i = 0; i < 256; i++) { var r = i << 24; for (var j = 0; j < 8; j++) r = r & 0x80000000 ? (r << 1) ^ 0x04C11DB7 : r << 1; t[i] = r >>> 0; } return t; })();
  function pagina(ps, marca, grano, serie, n) {
    var seg = []; ps.forEach(function (p) { var l = p.length; while (l >= 255) { seg.push(255); l -= 255; } seg.push(l); });
    var o = new Uint8Array(27 + seg.length + ps.reduce(function (s, p) { return s + p.length; }, 0)), d = new DataView(o.buffer), k = 27 + seg.length;
    o.set([79, 103, 103, 83, 0, marca]); d.setUint32(6, grano >>> 0, true); d.setUint32(10, Math.floor(grano / 4294967296), true); d.setUint32(14, serie, true); d.setUint32(18, n, true); o[26] = seg.length; o.set(seg, 27);
    ps.forEach(function (p) { o.set(p, k); k += p.length; });
    var c = 0; for (var i = 0; i < o.length; i++) c = ((c << 8) ^ TABLA[((c >>> 24) ^ o[i]) & 255]) >>> 0; d.setUint32(22, c, true); return o;
  }
  function webmAOgg(b) {
    var w = leerWebm(b), cab = w.cab.slice(0, 19), serie = 1280266063, pag = [], n = 0; cab[9] = 1; cab[18] = 0;   // siempre mono: WhatsApp no acepta otra cosa
    var marca = "OpusTags\u0004\0\0\0Loto\0\0\0\0".split("").map(function (c) { return c.charCodeAt(0); });
    pag.push(pagina([cab], 2, 0, serie, n++), pagina([Uint8Array.from(marca)], 0, 0, serie, n++));
    var g = 0, cola = [], huecos = 0;
    w.paquetes.forEach(function (p, i) {
      var h = Math.floor(p.length / 255) + 1; if (huecos + h > 255 || cola.length >= 50) { pag.push(pagina(cola, 0, g, serie, n++)); cola = []; huecos = 0; }
      cola.push(p); huecos += h; g += muestras(p); if (i === w.paquetes.length - 1) pag.push(pagina(cola, 4, g, serie, n++));
    });
    var o = new Uint8Array(pag.reduce(function (s, p) { return s + p.length; }, 0)), k = 0; pag.forEach(function (p) { o.set(p, k); k += p.length; }); return o;
  }
  raiz.LotoVoz = { webmAOgg: webmAOgg };
})(typeof window === "undefined" ? globalThis : window);
