// Prepara los vídeos dentro del propio móvil para que WhatsApp los acepte: MP4, H.264 sencillo, AAC y menos de 16 MB. Quita el lugar donde se grabó.
// (mediabunny 1.66.8, licencia MPL-2.0: mediabunny-LICENSE.txt). El vídeo no sale a ninguna otra web.
"use strict";
importScripts("mediabunny-1.66.8.js");
// WhatsApp en Android no abre algunos H.264 de perfil alto: se pide siempre el perfil básico.
if (self.VideoEncoder) {
  var basico = function (c) { return c && /^avc1\.64/.test(c.codec) ? Object.assign({}, c, { codec: "avc1.42e0" + c.codec.slice(-2) }) : c; };
  var conf = VideoEncoder.prototype.configure, mira = VideoEncoder.isConfigSupported.bind(VideoEncoder);
  VideoEncoder.prototype.configure = function (c) { return conf.call(this, basico(c)); };
  VideoEncoder.isConfigSupported = function (c) { return mira(basico(c)); };
}
var TOPE = 15.5e6;
async function pasar(f, factor) {
  var M = Mediabunny, ent = new M.Input({ formats: M.ALL_FORMATS, source: new M.BlobSource(f) });
  try {
    var v, s; try { v = await ent.getPrimaryVideoTrack(); s = await ent.getPrimaryAudioTrack(); } catch (e) { /* no es un vídeo */ } if (!v) throw new Error("malo");
    var dur = await ent.computeDuration(), w = await v.getDisplayWidth(), h = await v.getDisplayHeight();
    var bits = Math.min(2.5e6, 14e6 * 8 / Math.max(dur, 1) - 2e5) * factor; if (bits < 3e5) throw new Error("largo");
    var k = Math.min(1, (bits > 9e5 ? 1280 : 848) / Math.max(w, h)), par = function (n) { return Math.max(2, Math.round(n * k / 2) * 2); };
    var sal = new M.Output({ format: new M.Mp4OutputFormat({ fastStart: "in-memory" }), target: new M.BufferTarget() });
    var c = await M.Conversion.init({ input: ent, output: sal, tracks: "primary", tags: {}, showWarnings: false,
      video: { codec: "avc", width: par(w), height: par(h), fit: "fill", bitrate: Math.round(bits), forceTranscode: true, allowTransformationMetadata: false },
      audio: { codec: "aac" } });
    if (!c.isValid || c.discardedTracks.some(function (d) { return d.track === v || d.track === s; })) throw new Error("no_puede");
    c.onProgress = function (p) { postMessage({ p: p }); };
    await c.execute(); return sal.target.buffer;
  } finally { ent.dispose(); }
}
onmessage = async function (e) {
  try {
    var b = await pasar(e.data, 1); if (b.byteLength > TOPE) b = await pasar(e.data, 0.8 * TOPE / b.byteLength); if (b.byteLength > TOPE) throw new Error("largo");
    postMessage({ b: b }, [b]);
  } catch (x) { postMessage({ error: /^(malo|largo|no_puede)$/.test(x && x.message) ? x.message : "no_puede", d: String(x && x.message).slice(0, 200) }); }
};
