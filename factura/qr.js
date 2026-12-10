/* LOTOQR — generador de códigos QR propio, sin librerías ni conexión.
   Sirve para imprimir el QR «VeriFactu» de la AEAT en las facturas.
   Norma ISO/IEC 18004: modo byte (UTF-8), corrección de errores nivel M,
   versiones 1 a 15 (hasta ~410 caracteres). Elige sola la versión más
   pequeña que cabe y la mejor máscara (penalizaciones N1–N4).
   Uso:  LOTOQR.matrix(texto)            -> filas de true/false (true = negro)
         LOTOQR.svg(texto, {size:'36mm'}) -> texto SVG (margen 4 módulos) */
(function (global) {
  'use strict';

  // Tablas del nivel M (índice = versión 1..15)
  var ECC_PER_BLOCK = [0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24];
  var NUM_BLOCKS    = [0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10];
  var MAX_VERSION = 15;
  var ECL_M_BITS = 0; // L=01, M=00, Q=11, H=10

  // Las 8 máscaras (x = columna, y = fila)
  var MASKS = [
    function (x, y) { return (x + y) % 2 === 0; },
    function (x, y) { return y % 2 === 0; },
    function (x, y) { return x % 3 === 0; },
    function (x, y) { return (x + y) % 3 === 0; },
    function (x, y) { return (Math.floor(x / 3) + Math.floor(y / 2)) % 2 === 0; },
    function (x, y) { return x * y % 2 + x * y % 3 === 0; },
    function (x, y) { return (x * y % 2 + x * y % 3) % 2 === 0; },
    function (x, y) { return ((x + y) % 2 + x * y % 3) % 2 === 0; }
  ];

  // ---- Texto a bytes UTF-8 ----
  function utf8(str) {
    var out = [], i, c, d;
    for (i = 0; i < str.length; i++) {
      c = str.charCodeAt(i);
      if (c >= 0xD800 && c <= 0xDBFF && i + 1 < str.length) {
        d = str.charCodeAt(i + 1);
        if (d >= 0xDC00 && d <= 0xDFFF) { c = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00); i++; }
      }
      if (c < 0x80) out.push(c);
      else if (c < 0x800) out.push(0xC0 | c >> 6, 0x80 | c & 63);
      else if (c < 0x10000) out.push(0xE0 | c >> 12, 0x80 | c >> 6 & 63, 0x80 | c & 63);
      else out.push(0xF0 | c >> 18, 0x80 | c >> 12 & 63, 0x80 | c >> 6 & 63, 0x80 | c & 63);
    }
    return out;
  }

  // ---- Capacidades ----
  function rawModules(ver) { // módulos libres para datos + corrección
    var r = (16 * ver + 128) * ver + 64;
    if (ver >= 2) {
      var n = Math.floor(ver / 7) + 2;
      r -= (25 * n - 10) * n - 55;
      if (ver >= 7) r -= 36;
    }
    return r;
  }
  function dataCodewords(ver) {
    return Math.floor(rawModules(ver) / 8) - ECC_PER_BLOCK[ver] * NUM_BLOCKS[ver];
  }
  function alignPositions(ver) {
    if (ver === 1) return [];
    var n = Math.floor(ver / 7) + 2, size = ver * 4 + 17;
    var step = Math.ceil((ver * 4 + 4) / (n * 2 - 2)) * 2, res = [6], pos;
    for (pos = size - 7; res.length < n; pos -= step) res.splice(1, 0, pos);
    return res;
  }

  // ---- Reed–Solomon en GF(256), polinomio 0x11D ----
  function gfMul(x, y) {
    var z = 0, i;
    for (i = 7; i >= 0; i--) {
      z = (z << 1) ^ ((z >>> 7) * 0x11D);
      z ^= ((y >>> i) & 1) * x;
    }
    return z;
  }
  function rsDivisor(degree) {
    var res = [], i, j, root = 1;
    for (i = 0; i < degree - 1; i++) res.push(0);
    res.push(1);
    for (i = 0; i < degree; i++) {
      for (j = 0; j < res.length; j++) {
        res[j] = gfMul(res[j], root);
        if (j + 1 < res.length) res[j] ^= res[j + 1];
      }
      root = gfMul(root, 0x02);
    }
    return res;
  }
  function rsRemainder(data, div) {
    var res = [], i, j, f;
    for (i = 0; i < div.length; i++) res.push(0);
    for (i = 0; i < data.length; i++) {
      f = data[i] ^ res.shift();
      res.push(0);
      for (j = 0; j < div.length; j++) res[j] ^= gfMul(div[j], f);
    }
    return res;
  }

  // ---- Penalización de una matriz (N1–N4) ----
  function countAll(s, pat) {
    var n = 0, i = s.indexOf(pat);
    while (i >= 0) { n++; i = s.indexOf(pat, i + 1); }
    return n;
  }
  function penalty(m) {
    var size = m.length, score = 0, dark = 0, x, y, lines = [], row, col, runs, k;
    for (y = 0; y < size; y++) {
      row = ''; col = '';
      for (x = 0; x < size; x++) { row += m[y][x] ? '1' : '0'; col += m[x][y] ? '1' : '0'; }
      lines.push(row, col);
    }
    for (k = 0; k < lines.length; k++) {
      runs = lines[k].match(/0{5,}|1{5,}/g) || [];                       // N1
      for (x = 0; x < runs.length; x++) score += runs[x].length - 2;
      score += 40 * (countAll(lines[k], '10111010000') + countAll(lines[k], '00001011101')); // N3
    }
    for (y = 0; y < size; y++) for (x = 0; x < size; x++) {
      if (m[y][x]) dark++;
      if (x < size - 1 && y < size - 1 && m[y][x] === m[y][x + 1] &&
          m[y][x] === m[y + 1][x] && m[y][x] === m[y + 1][x + 1]) score += 3;  // N2
    }
    return score + 10 * Math.floor(Math.abs(dark * 20 - size * size * 10) / (size * size)); // N4
  }

  // ---- Construcción del símbolo ----
  function matrix(text) {
    var bytes = utf8(String(text)), ver, cap, i, j, x, y;
    for (ver = 1; ; ver++) {
      if (ver > MAX_VERSION) throw new Error('LOTOQR: texto demasiado largo (' + bytes.length + ' bytes)');
      cap = dataCodewords(ver) * 8;
      if (4 + (ver < 10 ? 8 : 16) + bytes.length * 8 <= cap) break;
    }

    // Cadena de bits: modo byte, longitud, datos, fin y relleno
    var bits = [];
    function put(val, len) { for (var k = len - 1; k >= 0; k--) bits.push((val >>> k) & 1); }
    put(4, 4);
    put(bytes.length, ver < 10 ? 8 : 16);
    for (i = 0; i < bytes.length; i++) put(bytes[i], 8);
    put(0, Math.min(4, cap - bits.length));
    put(0, (8 - bits.length % 8) % 8);
    for (var pad = 0xEC; bits.length < cap; pad ^= 0xEC ^ 0x11) put(pad, 8);
    var data = [];
    for (i = 0; i < bits.length; i += 8) {
      for (x = 0, j = 0; j < 8; j++) x = (x << 1) | bits[i + j];
      data.push(x);
    }

    // Bloques, corrección de errores e intercalado
    var nb = NUM_BLOCKS[ver], ecc = ECC_PER_BLOCK[ver], raw = Math.floor(rawModules(ver) / 8);
    var nShort = nb - raw % nb, shortLen = Math.floor(raw / nb), div = rsDivisor(ecc);
    var blocks = [], pos = 0, words = [];
    for (i = 0; i < nb; i++) {
      var d = data.slice(pos, pos + shortLen - ecc + (i < nShort ? 0 : 1));
      pos += d.length;
      blocks.push({ d: d, e: rsRemainder(d, div) });
    }
    for (i = 0; i <= shortLen - ecc; i++)
      for (j = 0; j < nb; j++) if (i < blocks[j].d.length) words.push(blocks[j].d[i]);
    for (i = 0; i < ecc; i++) for (j = 0; j < nb; j++) words.push(blocks[j].e[i]);

    // Dibujo de los patrones fijos
    var size = ver * 4 + 17, mod = [], fn = [];
    for (y = 0; y < size; y++) {
      mod.push([]); fn.push([]);
      for (x = 0; x < size; x++) { mod[y].push(false); fn[y].push(false); }
    }
    function set(x, y, dark) { mod[y][x] = dark; fn[y][x] = true; }
    for (i = 0; i < size; i++) { set(6, i, i % 2 === 0); set(i, 6, i % 2 === 0); } // temporización
    function finder(cx, cy) { // localizador 7x7 con su separador blanco
      for (var dy = -4; dy <= 4; dy++) for (var dx = -4; dx <= 4; dx++) {
        var dist = Math.max(Math.abs(dx), Math.abs(dy)), fx = cx + dx, fy = cy + dy;
        if (fx >= 0 && fx < size && fy >= 0 && fy < size) set(fx, fy, dist !== 2 && dist !== 4);
      }
    }
    finder(3, 3); finder(size - 4, 3); finder(3, size - 4);
    var al = alignPositions(ver), na = al.length;
    for (i = 0; i < na; i++) for (j = 0; j < na; j++) {
      if ((i === 0 && j === 0) || (i === 0 && j === na - 1) || (i === na - 1 && j === 0)) continue;
      for (var dy = -2; dy <= 2; dy++) for (var dx = -2; dx <= 2; dx++)
        set(al[i] + dx, al[j] + dy, Math.max(Math.abs(dx), Math.abs(dy)) !== 1);
    }
    function drawFormat(mask) { // información de formato (dos copias) + módulo oscuro
      var dat = (ECL_M_BITS << 3) | mask, rem = dat, k;
      for (k = 0; k < 10; k++) rem = (rem << 1) ^ ((rem >>> 9) * 0x537);
      var b = ((dat << 10) | rem) ^ 0x5412;
      function bit(n) { return ((b >>> n) & 1) !== 0; }
      for (k = 0; k <= 5; k++) set(8, k, bit(k));
      set(8, 7, bit(6)); set(8, 8, bit(7)); set(7, 8, bit(8));
      for (k = 9; k < 15; k++) set(14 - k, 8, bit(k));
      for (k = 0; k < 8; k++) set(size - 1 - k, 8, bit(k));
      for (k = 8; k < 15; k++) set(8, size - 15 + k, bit(k));
      set(8, size - 8, true);
    }
    drawFormat(0); // reserva el sitio
    if (ver >= 7) { // información de versión (dos copias)
      var rem = ver;
      for (i = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >>> 11) * 0x1F25);
      var vb = (ver << 12) | rem;
      for (i = 0; i < 18; i++) {
        var on = ((vb >>> i) & 1) !== 0, a = size - 11 + i % 3, c = Math.floor(i / 3);
        set(a, c, on); set(c, a, on);
      }
    }

    // Colocación de los datos en zigzag
    var bi = 0, right, v, upward;
    for (right = size - 1; right >= 1; right -= 2) {
      if (right === 6) right = 5;
      upward = ((right + 1) & 2) === 0;
      for (v = 0; v < size; v++) for (j = 0; j < 2; j++) {
        x = right - j; y = upward ? size - 1 - v : v;
        if (!fn[y][x] && bi < words.length * 8) {
          mod[y][x] = ((words[bi >>> 3] >>> (7 - (bi & 7))) & 1) === 1;
          bi++;
        }
      }
    }

    // Elegir la máscara con menos penalización
    function applyMask(mk) {
      for (y = 0; y < size; y++) for (x = 0; x < size; x++)
        if (!fn[y][x] && MASKS[mk](x, y)) mod[y][x] = !mod[y][x];
    }
    var best = 0, bestScore = Infinity, mk, sc;
    for (mk = 0; mk < 8; mk++) {
      applyMask(mk); drawFormat(mk);
      sc = penalty(mod);
      if (sc < bestScore) { best = mk; bestScore = sc; }
      applyMask(mk); // deshacer (XOR)
    }
    applyMask(best); drawFormat(best);
    return mod;
  }

  // ---- SVG listo para imprimir ----
  function svg(text, opts) {
    opts = opts || {};
    var m = matrix(text), q = opts.margin == null ? 4 : opts.margin;
    var n = m.length + 2 * q, size = opts.size || '36mm', d = '', x, y, run;
    for (y = 0; y < m.length; y++) for (x = 0; x < m.length; x++) {
      if (!m[y][x]) continue;
      for (run = 1; x + run < m.length && m[y][x + run]; run++) {}
      d += 'M' + (x + q) + ',' + (y + q) + 'h' + run + 'v1h-' + run + 'z';
      x += run - 1;
    }
    return '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + n + ' ' + n +
      '" width="' + size + '" height="' + size + '" shape-rendering="crispEdges" role="img" aria-label="Código QR">' +
      '<rect width="' + n + '" height="' + n + '" fill="#fff"/><path d="' + d + '" fill="#000"/></svg>';
  }

  global.LOTOQR = { matrix: matrix, svg: svg };
})(typeof window !== 'undefined' ? window : this);
