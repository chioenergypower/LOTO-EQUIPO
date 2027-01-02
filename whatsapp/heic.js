// Convierte las fotos HEIC de la cámara dentro del propio móvil (libheif 1.23.7, licencia LGPL-3.0: libheif-LICENSE.txt). La foto no sale a ninguna otra web.
"use strict";
importScripts("libheif-1.23.7.js");
onmessage = async function (e) {
  var l = [];
  try {
    var h = await libheif(); l = new h.HeifDecoder().decode(new Uint8Array(e.data));
    var i = l.filter(function (x) { return x.is_primary && x.is_primary(); })[0] || l[0], w = i.get_width(), a = i.get_height();
    if (!w || !a || w * a > 64e6) throw new Error("tamaño");
    var d = { data: new Uint8ClampedArray(w * a * 4), width: w, height: a };
    await new Promise(function (ok, no) { i.display(d, function (r) { if (r) ok(); else no(new Error("heic")); }); });
    postMessage({ w: w, a: a, d: d.data.buffer }, [d.data.buffer]);
  } catch (x) { postMessage({ error: true }); }
};
