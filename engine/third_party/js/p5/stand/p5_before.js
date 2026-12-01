var __T = 0, __Q = [], __seed = 12345, __L = 0;   // (__L: the line of the sketch that draws now: script.h sketch_marked)
function __at(line, it) { __L = line; return it; }
Math.random = () => (__seed = (1664525 * __seed + 1013904223) % 4294967296) / 4294967296;   // (the same film each time it is played: p5's own _lcg, src/math/random.js, from one seed)
function __any(name) {
  const f = function () {};
  return new Proxy(f, {
    get(t, k) { if (k === Symbol.toPrimitive) return () => 0; if (k === Symbol.iterator) return function* () {}; if (k === 'length') return 0; if (k === 'name') return __any(name + '.name'); if (k === 'then') return undefined; if (k in t) return t[k]; return t[k] = __any(name + '.' + String(k)); },
    set(t, k, v) { t[k] = v; return true; },
    apply() { return __any(name + '()'); }, construct() { return __any('new ' + name); },
  });
}
// WebGL's blend numbers, by the WebGL 1.0 specification's table of enums; the names are Filament's blendFunction names where it has them.
const __gl_factors = { zero: 0, one: 1, srcColor: 0x0300, oneMinusSrcColor: 0x0301, srcAlpha: 0x0302, oneMinusSrcAlpha: 0x0303, dstAlpha: 0x0304, oneMinusDstAlpha: 0x0305, dstColor: 0x0306, oneMinusDstColor: 0x0307, srcAlphaSaturate: 0x0308 };
const __gl_equations = { add: 0x8006, min: 0x8007, max: 0x8008, subtract: 0x800a, reverseSubtract: 0x800b };
function __webgl() {
  const state = { on: false, srcRGB: 1, dstRGB: 0, srcA: 1, dstA: 0, eqRGB: 0x8006, eqA: 0x8006 }, c = __any('context');
  const enums = { BLEND: 0x0be2, ZERO: __gl_factors.zero, ONE: __gl_factors.one, SRC_COLOR: __gl_factors.srcColor, ONE_MINUS_SRC_COLOR: __gl_factors.oneMinusSrcColor, SRC_ALPHA: __gl_factors.srcAlpha, ONE_MINUS_SRC_ALPHA: __gl_factors.oneMinusSrcAlpha, DST_ALPHA: __gl_factors.dstAlpha, ONE_MINUS_DST_ALPHA: __gl_factors.oneMinusDstAlpha, DST_COLOR: __gl_factors.dstColor, ONE_MINUS_DST_COLOR: __gl_factors.oneMinusDstColor, SRC_ALPHA_SATURATE: __gl_factors.srcAlphaSaturate, CONSTANT_COLOR: 0x8001, ONE_MINUS_CONSTANT_COLOR: 0x8002, CONSTANT_ALPHA: 0x8003, ONE_MINUS_CONSTANT_ALPHA: 0x8004, FUNC_ADD: __gl_equations.add, MIN: __gl_equations.min, MAX: __gl_equations.max, MIN_EXT: __gl_equations.min, MAX_EXT: __gl_equations.max, BLEND_EQUATION: 0x8009, BLEND_EQUATION_RGB: 0x8009, FUNC_SUBTRACT: __gl_equations.subtract, FUNC_REVERSE_SUBTRACT: __gl_equations.reverseSubtract, BLEND_EQUATION_ALPHA: 0x883d, BLEND_DST_RGB: 0x80c8, BLEND_SRC_RGB: 0x80c9, BLEND_DST_ALPHA: 0x80ca, BLEND_SRC_ALPHA: 0x80cb };
  Object.assign(c, enums, {
    __blend: state,
    enable(x) { if (x === enums.BLEND) state.on = true; }, disable(x) { if (x === enums.BLEND) state.on = false; },
    blendFunc(src, dst) { state.srcRGB = state.srcA = src, state.dstRGB = state.dstA = dst; },
    blendFuncSeparate(srcRGB, dstRGB, srcA, dstA) { state.srcRGB = srcRGB, state.dstRGB = dstRGB, state.srcA = srcA, state.dstA = dstA; },
    blendEquation(eq) { state.eqRGB = state.eqA = eq; }, blendEquationSeparate(eqRGB, eqA) { state.eqRGB = eqRGB, state.eqA = eqA; },
    getExtension(name) { return name === 'EXT_blend_minmax' ? { MIN: enums.MIN, MAX: enums.MAX, MIN_EXT: enums.MIN_EXT, MAX_EXT: enums.MAX_EXT } : __any('context.' + name); },
    getParameter(x) { return x === enums.BLEND_SRC_RGB ? state.srcRGB : x === enums.BLEND_DST_RGB ? state.dstRGB : x === enums.BLEND_SRC_ALPHA ? state.srcA : x === enums.BLEND_DST_ALPHA ? state.dstA : x === enums.BLEND_EQUATION_RGB ? state.eqRGB : x === enums.BLEND_EQUATION_ALPHA ? state.eqA : x === enums.BLEND ? state.on : 16384; }
  });
  return c;
}
// A canvas with no pixels, as a 2D sketch paints on it: what the WHATWG canvas context is told, cached as numbers for ThorVG
// (canvas_sketch.h), each paint its kind (1 fill, 2 stroke, 3 words), colour, blend, line, how many numbers follow of its path
// (0 move, 1 line, 2 curve, 3 close) and of its gradient and the sketch's line that drew it, its points turned by the matrix as they are told, as the spec says. svgcanvas, which writes the same calls as SVG, took
// 45 ms a frame in QuickJS for 1161 shapes and this 6, and has no globalCompositeOperation.
const __blends = { multiply: 1, screen: 2, overlay: 3, darken: 4, lighten: 5, 'color-dodge': 6, 'color-burn': 7, 'hard-light': 8, 'soft-light': 9, difference: 10, exclusion: 11, hue: 12, saturation: 13, color: 14, luminosity: 15, lighter: 16, 'destination-out': 17, 'destination-in': 18 };   // (ThorVG's BlendMethod, then masks: canvas_sketch.h)
const __colours = new Map();
function __rgba(style) {   // (a colour as p5 itself reads it)
  let c = __colours.get(style);
  if (!c) __colours.set(style, c = p5.prototype.color.call(p5.instance, style).levels);
  return c;
}
// Whole pictures a sketch holds, loaded, built pixel by pixel or a film's: their bytes stay here, a paint says which by its number
// (canvas_sketch.h sketch_bitmap). What is built each frame goes when 300 MB of them are held: what shows it is on disk by then (canvas_cache.h).
var __bitmaps = [null], __bitmaps_owned = [], __bitmaps_held = 0;
function __bitmap_new(bytes, stays) {
  __bitmaps.push(bytes);
  if (!stays) __bitmaps_owned.push(__bitmaps.length - 1), __bitmaps_held += bytes.length;
  const maxBmp = globalThis.__motolii_limits ? globalThis.__motolii_limits.maxBitmapBytes : 3e8;
  if (maxBmp > 0) while (__bitmaps_held > maxBmp && __bitmaps_owned.length > 1) { const i = __bitmaps_owned.shift(); __bitmaps_held -= __bitmaps[i].length, __bitmaps[i] = null; }
  return __bitmaps.length - 1;
}
function __bitmap(i) { globalThis.__bytes = __bitmaps[i] || new Uint8Array(0); }
function __flat(e) {
  const keep = ['fillStyle', 'strokeStyle', 'lineWidth', 'lineCap', 'lineJoin', 'miterLimit', 'globalAlpha', 'globalCompositeOperation', 'font', 'textAlign', 'textBaseline', 'shadowBlur', 'shadowColor', 'shadowOffsetX', 'shadowOffsetY', 'filter', 'imageSmoothingEnabled', 'lineDashOffset'], saved = [];
  const HDR = 13;   // (one more than the paint header's first twelve: a stroke's miterLimit)
  let m = [1, 0, 0, 1, 0, 0], path = [], ux = 0, uy = 0, sx = 0, sy = 0, ops = [], clear = false, seen = 0, dash = [], clips = [];
  const X = (x, y) => m[0] * x + m[2] * y + m[4], Y = (x, y) => m[1] * x + m[3] * y + m[5];
  const M = (x, y) => { path.push(0, X(x, y), Y(x, y)), ux = sx = x, uy = sy = y; };
  const L = (x, y) => { if (!path.length) return M(x, y); path.push(1, X(x, y), Y(x, y)), ux = x, uy = y; };
  const C = (a, b, c, d, x, y) => { if (!path.length) M(a, b); path.push(2, X(a, b), Y(a, b), X(c, d), Y(c, d), X(x, y), Y(x, y)), ux = x, uy = y; };
  const large = () => Math.sqrt(Math.abs(m[0] * m[3] - m[1] * m[2]));
  const ramp = g => {   // (a gradient's ends where the matrix puts them when it is used, as the spec says; ThorVG's radial has them as outer and focal)
    const q = g.kind === 3 && Math.cos(g.a), s = g.kind === 3 && Math.sin(g.a);
    const out = g.kind === 3 ? [3, m[0] * q + m[2] * s, m[1] * q + m[3] * s, m[2] * q - m[0] * s, m[3] * q - m[1] * s, X(g.x0, g.y0), Y(g.x0, g.y0)]   // (a conic one: where its first ray and the one a quarter on go, and its centre)
      : [g.kind, X(g.x0, g.y0), Y(g.x0, g.y0), g.r0 * large(), X(g.x1, g.y1), Y(g.x1, g.y1), g.r1 * large()];
    for (const [at, k] of g.stops.slice().sort((a, b) => a[0] - b[0])) { const q = __rgba(k); out.push(at, q[0], q[1], q[2], q[3] * c.globalAlpha); }
    return out;
  };
  const paint = (kind, style) => {
    const g = typeof style === 'string' ? null : style, k = g ? [255, 255, 255, 255] : __rgba(style), a = k[3] * c.globalAlpha;
    let more = g && g.kind ? ramp(g) : [];
    if (kind === 2 && dash.length && !more.length) { const sc = large(); more = [4, c.lineDashOffset * sc, dash.length, ...dash.map(v => v * sc)]; }
    if (!path.length || a <= 0) return;
    affected(() => {
      const h = head(kind, path.length, more.length);
      h[1] = k[0], h[2] = k[1], h[3] = k[2], h[4] = a, h[5] = __blends[c.globalCompositeOperation] || 0, h[6] = kind === 2 ? c.lineWidth * large() : 0, h[7] = { round: 1, square: 2 }[c.lineCap] || 0, h[8] = { round: 1, bevel: 2 }[c.lineJoin] || 0, h[12] = c.miterLimit;
      ops.push(...h, ...path, ...more);
    });
  };
  const words = (t, x, y, style) => {   // (its matrix and its letters as numbers; a gradient's words white, for now)
    const k = typeof style === 'string' ? __rgba(style) : [255, 255, 255, 255], a = k[3] * c.globalAlpha, codes = Array.from(String(t), h => h.codePointAt(0));
    if (!codes.length || a <= 0) return;
    affected(() => {
      const h = head(3, 6 + codes.length);
      h[1] = k[0], h[2] = k[1], h[3] = k[2], h[4] = a, h[5] = __blends[c.globalCompositeOperation] || 0, h[6] = parseFloat((/([\d.]+)px/.exec(c.font) || [0, 10])[1]), h[7] = { center: 1, right: 2, end: 2 }[c.textAlign] || 0, h[8] = { top: 1, hanging: 1, middle: 2, bottom: 3, ideographic: 3 }[c.textBaseline] || 0;
      ops.push(...h, m[0], m[1], m[2], m[3], X(x, y), Y(x, y), ...codes);
    });
  };
  const bitmap = (id, w, h, x, y, ax = 0, ay = 0, aw = w, ah = h) => {
    const h0 = head(4, 14);
    h0[1] = h0[2] = h0[3] = 255, h0[4] = 255 * c.globalAlpha, h0[5] = __blends[c.globalCompositeOperation] || 0;
    ops.push(...h0, m[0], m[1], m[2], m[3], X(x, y), Y(x, y), id, w, h, ax, ay, aw, ah, c.imageSmoothingEnabled ? 0 : 1);
  };
  const whole_ink = k => typeof k === 'string' ? __rgba(k)[3] === 255 : k.kind && k.stops.every(q => __rgba(q[1])[3] === 255);
  const whole = (x, y, w, h) => X(x, y) <= 0 && Y(x, y) <= 0 && X(x + w, y + h) >= e.width && Y(x + w, y + h) >= e.height && !m[1] && !m[2];   // (a background(): what was painted before is gone)
  const masked = a => {
    for (let i = 0; i + HDR <= a.length; i += HDR + a[i + 9] + a[i + 10]) if (a[i + 5] === 17 || a[i + 5] === 18) return true;
    return false;
  };
  const head = (kind, n = 0, more = 0) => { const h = Array(HDR).fill(0); h[0] = kind, h[9] = n, h[10] = more, h[11] = __L; return h; };
  const effect_push = (type, params) => { const h = head(9, params.length); h[6] = type; ops.push(...h, ...params); };
  const effect_pop = () => ops.push(...head(10));
  const blur_now = () => {
    const at = /(?:^|\s)blur\(\s*([+-]?(?:\d+(?:\.\d*)?|\.\d+))px\s*\)/.exec(String(c.filter || ''));
    return at ? Math.max(0, parseFloat(at[1])) : 0;
  };
  const shadow_now = () => {
    if (typeof c.shadowColor !== 'string' || !c.shadowColor || !(c.shadowBlur > 0 || c.shadowOffsetX !== 0 || c.shadowOffsetY !== 0)) return null;
    const k = __rgba(c.shadowColor), a = k[3] * c.globalAlpha;
    return a > 0 ? [k[0], k[1], k[2], a, c.shadowOffsetX, c.shadowOffsetY, Math.max(0, c.shadowBlur)] : null;
  };
  const affected = (draw) => {   // (the filter first, then the shadow, both around only this paint: canvas_sketch.h closes them inside out)
    let depth = 0;
    const blur = blur_now(), shadow = shadow_now();
    if (blur > 0) effect_push(2, [blur]), ++depth;
    if (shadow) effect_push(1, shadow), ++depth;
    draw();
    while (depth-- > 0) effect_pop();
  };
  const box = (x, y, w, h) => { M(x, y), L(x + w, y), L(x + w, y + h), L(x, y + h), path.push(3), ux = sx, uy = sy; };
  const wipe = () => {   // (the spec's: a canvas told its size again is new; a page's own colour behind it, __adapter_canvas's sheet, is what it then shows)
    ops = [], clear = true, path = [], m = [1, 0, 0, 1, 0, 0], dash = [], clips = [];
    if (c) Object.assign(c, { fillStyle: '#000000', strokeStyle: '#000000', lineWidth: 1, globalAlpha: 1, globalCompositeOperation: 'source-over', lineDashOffset: 0 });
    if (c && e.sheet) c.fillStyle = e.sheet, c.fillRect(0, 0, e.width, e.height), c.fillStyle = '#000000';
  };
  for (const side of ['width', 'height']) { let size = e[side]; Object.defineProperty(e, side, { get: () => size, set: v => { size = v, wipe(); }, configurable: true, enumerable: true }); }
  const alone = (f) => { const was = path; path = [], f(), path = was; };   // (fillRect and its like leave the path as it was)
  const c = { canvas: e, fillStyle: '#000000', strokeStyle: '#000000', lineWidth: 1, lineCap: 'butt', lineJoin: 'miter', miterLimit: 10, globalAlpha: 1, globalCompositeOperation: 'source-over', font: '10px sans-serif', textAlign: 'start', textBaseline: 'alphabetic', shadowBlur: 0, shadowColor: '', shadowOffsetX: 0, shadowOffsetY: 0, filter: 'none', imageSmoothingEnabled: true, lineDashOffset: 0,
    save() { saved.push([m.slice(), keep.map(k => c[k]), dash.slice(), clips.length]); },
    restore() { const s = saved.pop(); if (s) { m = s[0], keep.forEach((k, i) => c[k] = s[1][i]), dash = s[2]; while (clips.length > s[3]) clips.pop(), ops.push(...head(6)); } },
    setTransform(a, b, cc, d, x, y) { m = typeof a === 'object' ? [a.a, a.b, a.c, a.d, a.e, a.f] : [a, b, cc, d, x, y]; }, resetTransform() { m = [1, 0, 0, 1, 0, 0]; }, getTransform() { return { a: m[0], b: m[1], c: m[2], d: m[3], e: m[4], f: m[5] }; },
    transform(a, b, cc, d, x, y) { const [A, B, C2, D, E, F] = m; m = [A * a + C2 * b, B * a + D * b, A * cc + C2 * d, B * cc + D * d, A * x + C2 * y + E, B * x + D * y + F]; },
    translate(x, y) { c.transform(1, 0, 0, 1, x, y); }, scale(x, y) { c.transform(x, 0, 0, y, 0, 0); }, rotate(a) { const q = Math.cos(a), s = Math.sin(a); c.transform(q, s, -s, q, 0, 0); },
    beginPath() { path = []; }, closePath() { if (path.length) path.push(3), ux = sx, uy = sy; }, moveTo: M, lineTo: L, bezierCurveTo: C, rect: box,
    quadraticCurveTo(a, b, x, y) { if (!path.length) M(a, b); C(ux + 2 / 3 * (a - ux), uy + 2 / 3 * (b - uy), x + 2 / 3 * (a - x), y + 2 / 3 * (b - y), x, y); },   // (a quadratic is the cubic with its handles 2/3 of the way)
    ellipse(x, y, rx, ry, turn, from, to, back) {   // (at most a quarter to a curve, each with handles 4/3 tan(a/4) long: Goldapp 1991)
      const two = 2 * Math.PI, co = Math.cos(turn), si = Math.sin(turn);
      let go = to - from;
      if (!back) go = go >= two ? two : (go % two + two) % two; else go = go <= -two ? -two : -((-go % two + two) % two);
      const n = Math.max(1, Math.ceil(Math.abs(go) / (Math.PI / 2) - 1e-6)), d = go / n, k = 4 / 3 * Math.tan(d / 4);
      const A = (u, v) => x + rx * u * co - ry * v * si, B = (u, v) => y + rx * u * si + ry * v * co;
      let q = Math.cos(from), s = Math.sin(from);
      if (path.length) L(A(q, s), B(q, s)); else M(A(q, s), B(q, s));
      for (let i = 1; i <= n; ++i) { const t = from + i * d, Q = Math.cos(t), S = Math.sin(t); C(A(q - k * s, s + k * q), B(q - k * s, s + k * q), A(Q + k * S, S - k * Q), B(Q + k * S, S - k * Q), A(Q, S), B(Q, S)), q = Q, s = S; }
    },
    arc(x, y, r, from, to, back) { c.ellipse(x, y, r, r, 0, from, to, back); },
    arcTo(a, b, x, y, r) {   // (the circle touching both lines, as one curve from where it touches one to where it touches the other)
      const p = Math.hypot(ux - a, uy - b) || 1, q = Math.hypot(x - a, y - b) || 1, ix = (ux - a) / p, iy = (uy - b) / p, jx = (x - a) / q, jy = (y - b) / q, wide = Math.acos(Math.max(-1, Math.min(1, ix * jx + iy * jy))), far = r / Math.tan(wide / 2), k = 4 / 3 * Math.tan((Math.PI - wide) / 4) * r;
      if (!r || !isFinite(far)) return L(a, b);
      L(a + ix * far, b + iy * far), C(a + ix * (far - k), b + iy * (far - k), a + jx * (far - k), b + jy * (far - k), a + jx * far, b + jy * far);
    },
    roundRect(x, y, w, h, r) {   // (a corner each, as p5's rect() asks them; the spec's order: from the top left, clockwise)
      const [a, b, d, e] = Array.isArray(r) ? (r.length < 4 ? [r[0], r[0], r[0], r[0]] : r) : [r, r, r, r];
      M(x + a, y), c.arcTo(x + w, y, x + w, y + h, b), c.arcTo(x + w, y + h, x, y + h, d), c.arcTo(x, y + h, x, y, e), c.arcTo(x, y, x + w, y, a), path.push(3), ux = sx, uy = sy;
    },
    fill() { paint(1, c.fillStyle); }, stroke() { paint(2, c.strokeStyle); },
    fillRect(x, y, w, h) { if (!clips.length && whole(x, y, w, h) && whole_ink(c.fillStyle) && c.globalAlpha === 1 && !__blends[c.globalCompositeOperation]) ops = [], clear = true; alone(() => { box(x, y, w, h), paint(1, c.fillStyle); }); },
    strokeRect(x, y, w, h) { alone(() => { box(x, y, w, h), paint(2, c.strokeStyle); }); },
    clearRect(x, y, w, h) { if (!clips.length && whole(x, y, w, h)) ops = [], clear = true; },
    createLinearGradient(x0, y0, x1, y1) { const g = { kind: 1, x0, y0, r0: 0, x1, y1, r1: 0, stops: [], addColorStop(at, k) { g.stops.push([at, k]); } }; return g; },
    createRadialGradient(x0, y0, r0, x1, y1, r1) { return Object.assign(c.createLinearGradient(x0, y0, x1, y1), { kind: 2, r0, r1 }); }, createConicGradient(a, x, y) { return Object.assign(c.createLinearGradient(x, y, x, y), { kind: 3, a }); }, createPattern() { return { kind: 0, stops: [] }; },
    measureText(t) {   // (the size as the page reads the font, 12px when it names none)
      const m = /([\d.]+)px/.exec(String(c.font)), size = m ? +m[1] : (parseFloat(c.font) || 12), empty = { width: String(t).length * size * 0.5, actualBoundingBoxAscent: 0, actualBoundingBoxDescent: 0, fontBoundingBoxAscent: 0, fontBoundingBoxDescent: 0 };
      if (typeof __measure_text !== 'function') return empty;
      return __measure_text(String(t), c.font, size) || empty;
    },
    getImageData(x, y, w, h) {   // (no pixels but a film's: see __film_step)
      const data = new Uint8ClampedArray(4 * w * h), b = e.bytes;
      if (w === 1 && h === 1 && !b && typeof c.fillStyle === 'string') { const k = __rgba(c.fillStyle); data[0] = k[0], data[1] = k[1], data[2] = k[2], data[3] = k[3]; return { width: 1, height: 1, data }; }   // (a dot just painted read back: how Paper.js and others read a colour's CSS name)
      if (b) for (let r = 0, W = e.width; r < h; ++r) data.set(b.subarray(4 * ((y + r) * W + x), 4 * ((y + r) * W + x + w)), 4 * r * w);
      return { width: w, height: h, data };
    },
    createImageData(w, h) { return { width: w, height: h, data: new Uint8ClampedArray(4 * w * h) }; },
    putImageData(d, x, y) {   // (ignoring the matrix, as the spec has it: what it held is gone only where these pixels are)
      const was = m, all = x <= 0 && y <= 0 && d.width >= e.width && d.height >= e.height;
      if (all) ops = [], clear = true, e.bytes = new Uint8ClampedArray(d.data);
      m = [1, 0, 0, 1, 0, 0], bitmap(__bitmap_new(all ? e.bytes : new Uint8ClampedArray(d.data)), d.width, d.height, x, y), m = was;
    },
    bytes_are(bytes, stays) { const was = m; ops = [], clear = true, e.bytes = bytes, m = [1, 0, 0, 1, 0, 0], bitmap(__bitmap_new(bytes, stays), e.width, e.height, 0, 0), m = was; },
    fillText(t, x, y) { words(t, x, y, c.fillStyle); }, strokeText(t, x, y) { words(t, x, y, c.strokeStyle); },
    drawImage(im, a, b, w, h, dx, dy, dw, dh) {   // (another canvas, a createGraphics: what it holds painted again here)
      const from = im && im.flat;
      if (!from) return;
      if (dx === undefined) dx = a, dy = b, dw = w === undefined ? im.width : w, dh = h === undefined ? im.height : h, a = b = 0, w = im.width, h = im.height;
      const o = from === c ? ops.slice() : from.held();
      affected(() => {
      const sx = dw / w, sy = dh / h, U = x => dx + (x - a) * sx, V = y => dy + (y - b) * sy, grow = large() * Math.sqrt(Math.abs(sx * sy)), P = (x, y) => { const u = U(x), v = V(y); ops.push(X(u, v), Y(u, v)); };
      const callerBlend = __blends[c.globalCompositeOperation] || 0, apart = masked(o) || callerBlend === 17 || callerBlend === 18;
      if (apart) ops.push(...head(7));
      let depth = 0;
      const copyHead = (kind, i) => {   // (what another canvas holds shows where image() says it does; isolated groups apply caller alpha/blend once on end)
        for (let j = 0; j < HDR; ++j) ops.push(j === 6 && kind === 2 ? o[i + 6] * grow : j === 11 ? __L : !apart && j === 4 && kind < 5 ? o[i + 4] * c.globalAlpha : !apart && j === 5 && kind < 5 ? (callerBlend || o[i + 5]) : o[i + j]);
      };
      for (let i = 0; i < o.length;) {
        const kind = o[i], n = o[i + 9], more = o[i + 10], end = i + HDR + n;
        if (kind === 6) {
          if (depth > 0) copyHead(kind, i), --depth;
          i = end + more;
          continue;
        }
        copyHead(kind, i);
        if (kind === 5) ++depth;
        let q = i + HDR;
        if (kind === 3 || kind === 4) {
          const part = kind === 4 ? [Math.max(o[q + 9], (a - o[q + 4]) / o[q]), Math.max(o[q + 10], (b - o[q + 5]) / o[q + 3]), Math.min(o[q + 9] + o[q + 11], (a + w - o[q + 4]) / o[q]), Math.min(o[q + 10] + o[q + 12], (b + h - o[q + 5]) / o[q + 3])] : null;   // (the part of a picture asked for: as it stands, not turned)
          ops.push(m[0] * sx * o[q] + m[2] * sy * o[q + 1], m[1] * sx * o[q] + m[3] * sy * o[q + 1], m[0] * sx * o[q + 2] + m[2] * sy * o[q + 3], m[1] * sx * o[q + 2] + m[3] * sy * o[q + 3]), P(o[q + 4], o[q + 5]), q += 6;
          if (part) ops.push(o[q], o[q + 1], o[q + 2], part[0], part[1], part[2] - part[0], part[3] - part[1], c.imageSmoothingEnabled ? 0 : 1), q = end;
          while (q < end) ops.push(o[q++]);
        } else if (kind === 9 || kind === 10) { while (q < end) ops.push(o[q++]); }
        else while (q < end) { const t = o[q++]; ops.push(t); for (let p = t === 2 ? 3 : t === 3 ? 0 : 1; p > 0; --p, q += 2) P(o[q], o[q + 1]); }
        if (more && o[q] === 3) { const L = [m[0] * sx, m[1] * sx, m[2] * sy, m[3] * sy]; ops.push(3, L[0] * o[q + 1] + L[2] * o[q + 2], L[1] * o[q + 1] + L[3] * o[q + 2], L[0] * o[q + 3] + L[2] * o[q + 4], L[1] * o[q + 3] + L[3] * o[q + 4]), P(o[q + 5], o[q + 6]); for (let j = q + 7; j < q + more; ++j) ops.push(o[j]); }
        else if (more && o[q] === 4) { ops.push(4, o[q + 1] * grow, o[q + 2]); for (let j = q + 3; j < q + more; ++j) ops.push(o[j] * grow); }
        else if (more) { ops.push(o[q]), P(o[q + 1], o[q + 2]), ops.push(o[q + 3] * grow), P(o[q + 4], o[q + 5]), ops.push(o[q + 6] * grow); for (let j = q + 7; j < q + more; ++j) ops.push(o[j]); }
        i = end + more;
      }
      while (depth > 0) ops.push(...head(6)), --depth;
      if (apart) { const end = head(8); end[4] = 255 * c.globalAlpha, end[5] = __blends[c.globalCompositeOperation] || 0; ops.push(...end); }
      });
    },
    clip(fillRule) {   // (the path stays, as the spec's clip() leaves it)
      if (!path.length) return;
      const rule = fillRule === 'evenodd' ? 1 : 0, h = head(5, path.length);
      h[6] = rule, clips.push({ rule, path: path.slice() }), ops.push(...h, ...path);
    }, setLineDash(a) { dash = Array.isArray(a) ? a.map(Number).filter(v => isFinite(v) && v >= 0) : []; }, getLineDash() { return dash.slice(); }, isPointInPath() { return false; }, isPointInStroke() { return false; }, getContextAttributes() { return {}; },
    held() { return ops; },
    take() {
      let use = ops, was = clear;
      if (masked(ops)) {
        was = true;
        if (!clear && globalThis.__canvas === c && Array.isArray(globalThis.__frames)) {
          const frames = globalThis.__frames, from = globalThis.__from || [], first = from.length ? from[from.length - 1] : 0, prior = [];
          for (let i = first; i < frames.length; ++i) if (frames[i]) for (let j = 0; j < frames[i].length; ++j) prior.push(frames[i][j]);
          use = prior.concat(ops);
        }
      }
      const o = Float64Array.from(use);
      ops = [], clear = false, seen = 0;
      return [was, o];
    },
    fresh() {
      const at = clear ? 0 : seen, delta = ops.slice(at), cuts = masked(delta);
      const o = Float64Array.from(cuts ? ops : delta), was = clear || cuts;
      clear = false, seen = ops.length;
      return [was, o];
    } };   // (what came since it was last asked, what it holds staying: another canvas's own picture)
  return c;
}
function __px(v) {
  if (v === undefined || v === null || v === '') return undefined;
  const n = parseFloat(v);
  return isFinite(n) ? n : undefined;
}
function __font_at(e) {
  let size, family;
  for (let n = e; n; n = n.parentNode) {
    const s = n.style || {};
    if (size === undefined) {
      size = __px(s.fontSize);
      if (size === undefined && s.font) {
        const at = /(\d+(?:\.\d*)?|\.\d+)px/i.exec(String(s.font));
        if (at) size = parseFloat(at[0]);
      }
    }
    if (family === undefined) {
      if (s.fontFamily) family = String(s.fontFamily);
      else if (s.font) {
        const at = /(\d+(?:\.\d*)?|\.\d+)px(?:\/\S+)?\s*/.exec(String(s.font));
        if (at) family = String(s.font).slice(at.index + at[0].length).trim();
      }
    }
  }
  size = size || 16, family = (family || 'sans-serif').replace(/^["']|["']$/g, '');
  return { size, family, css: size + 'px ' + family };
}
function __measured(words, font, size) {
  // Inline boxes stand by their font metrics; glyph ink would make them depend on the word measured.
  const m = typeof __measure_text === 'function' ? __measure_text(words, font, size) : null;
  const n = (v, d) => typeof v === 'number' && isFinite(v) ? v : d;
  return {
    width: m ? n(m.width, 0) : words.length * size * 0.5,
    ascent: m ? n(m.fontBoundingBoxAscent, n(m.actualBoundingBoxAscent, size * 0.8)) : size * 0.8,
    descent: m ? n(m.fontBoundingBoxDescent, n(m.actualBoundingBoxDescent, size * 0.2)) : size * 0.2
  };
}
function __words(e) {
  if (typeof e.textContent === 'string' && e.textContent) return e.textContent;
  if (typeof e.innerHTML === 'string') return e.innerHTML.replace(/<[^>]*>/g, '');
  return (e.childNodes || []).map(__words).join('');
}
function __text_box(e) {
  const f = __font_at(e), m = __measured(__words(e), f.css, f.size);
  return { width: m.width, height: m.ascent + m.descent, ascent: m.ascent, descent: m.descent };
}
function __font_box(e) {
  const f = __font_at(e), m = __measured('', f.css, f.size);
  return { width: 0, height: m.ascent + m.descent, ascent: m.ascent, descent: m.descent };
}
function __width(e) {
  const fixed = __px(e.style && e.style.width);
  if (fixed !== undefined) return fixed;
  if (__words(e)) return __text_box(e).width;
  return e.width || 0;
}
function __height(e) {
  const fixed = __px(e.style && e.style.height);
  if (fixed !== undefined) return fixed;
  if (__words(e)) return __text_box(e).height;
  return e.height || 0;
}
function __inline_level(e) {
  const d = e.style && e.style.display;
  return d === 'inline' || d === 'inline-block' || (!d && !['DIV', 'BODY', 'MAIN', 'HTML', 'DOCUMENT', 'HEAD'].includes(e.tagName));
}
function __inline_box(e) {
  if (__words(e)) return __text_box(e);
  const height = __height(e);
  return { width: __width(e), height, ascent: height, descent: 0 };   // (an empty inline-block's baseline is its bottom edge)
}
function __line_box(line, run) {
  // CSS inline lines start with a zero-width strut in the block's own font.
  const strut = __font_box(line);
  let ascent = strut.ascent, descent = strut.descent;
  for (const e of run) {
    if ((e.style && e.style.verticalAlign || 'baseline') !== 'baseline') continue;
    const box = __inline_box(e);
    ascent = Math.max(ascent, box.ascent), descent = Math.max(descent, box.descent);
  }
  return { ascent, descent };
}
function __layout(line) {
  const at = new Map();
  let y = 0, run = [];
  const flush = () => {
    if (!run.length) return;
    const box = __line_box(line, run);
    let x = 0;
    for (const e of run) {
      const one = __inline_box(e), align = e.style && e.style.verticalAlign || 'baseline';
      let top = box.ascent - one.ascent - (__px(align) || 0);
      if (align === 'top') top = 0;
      else if (align === 'middle') top = (box.ascent + box.descent - one.height) / 2;
      else if (align === 'bottom') top = box.ascent + box.descent - one.height;
      at.set(e, { x, y: y + top });
      x += one.width;
    }
    y += box.ascent + box.descent, run = [];
  };
  for (const e of line.childNodes || []) {
    if (__inline_level(e)) run.push(e);
    else {
      flush();
      at.set(e, { x: 0, y });
      y += __height(e);
    }
  }
  flush();
  return at;
}
function __point(e) {
  if (!e.parentNode || ['BODY', 'HTML', 'DOCUMENT'].includes(e.tagName)) return { x: 0, y: 0 };
  const parent = e.parentNode, at = __point(parent), own = __layout(parent).get(e) || { x: 0, y: 0 };
  return { x: at.x + own.x, y: at.y + own.y };
}
function __element(tag) {
  const kids = [], name = String(tag).toUpperCase();
  const e = { tagName: name, nodeName: name, style: {}, width: 100, height: 100, id: '', className: '', dataset: {}, childNodes: kids, children: kids, classList: { add() {}, remove() {}, contains() { return false; } },
    appendChild(c) { if (c.parentNode && c.parentNode.childNodes) { const at = c.parentNode.childNodes.indexOf(c); if (at >= 0) c.parentNode.childNodes.splice(at, 1); } kids.push(c); c.parentNode = e; return c; },
    removeChild(c) { const at = kids.indexOf(c); if (at >= 0) kids.splice(at, 1), c.parentNode = null; return c; },
    remove() { if (e.parentNode && e.parentNode.removeChild) e.parentNode.removeChild(e); },
    setAttribute() {}, getAttribute() { return null; }, hasAttribute() { return false; }, addEventListener() {}, removeEventListener() {},
    getBoundingClientRect() { const at = __point(e), width = __width(e), height = __height(e); return { left: at.x, top: at.y, width, height, right: at.x + width, bottom: at.y + height }; },
    querySelector() { return __element('div'); }, querySelectorAll() { return []; }, getElementsByTagName() { return []; }, focus() {}, blur() {},
    append(...c) { c.forEach(k => typeof k === 'object' && e.appendChild(k)); }, prepend() {}, replaceChildren(...c) { while (kids.length) e.removeChild(kids[0]); c.forEach(k => typeof k === 'object' && e.appendChild(k)); }, replaceWith() {},
    insertBefore(c, before) { const at = kids.indexOf(before); if (at < 0) return e.appendChild(c); if (c.parentNode && c.parentNode.removeChild) c.parentNode.removeChild(c); kids.splice(at, 0, c); c.parentNode = e; return c; },
    insertAdjacentHTML() {}, insertAdjacentElement() {}, after() {}, before() {},
    closest() { return null; }, matches() { return false; }, contains(c) { for (let n = c; n; n = n.parentNode) if (n === e) return true; return false; }, click() {}, cloneNode() { return __element(tag); }, removeAttribute() {}, toggleAttribute() {}, scrollIntoView() {}, dispatchEvent() {}, setPointerCapture() {}, releasePointerCapture() {},
    getContext(kind) { if (kind === '2d') return e.flat = e.flat || __flat(e); return e.gl = e.gl || __webgl(); } };   // (one context per canvas, as a browser has it)
  Object.defineProperties(e, {
    offsetWidth: { get: () => Math.round(__width(e)) }, offsetHeight: { get: () => Math.round(__height(e)) },
    offsetLeft: { get: () => Math.round(__point(e).x) }, offsetTop: { get: () => Math.round(__point(e).y) },
    offsetParent: { get: () => { const body = globalThis.document && globalThis.document.body; if (!body || e === body) return null; for (let n = e.parentNode; n; n = n.parentNode) if (n === body) return body; return null; } }
  });
  e.scrollWidth = e.clientWidth = 100, e.parentNode = globalThis.__main || null;
  return e;
}

// The clock is the sketch's, not the wall's: Date, setTimeout and setInterval as timesnap has them (lib/overwrite-time.js), its
// frames stepped by hand; what waits on them comes when the frames reach them. The wall's is cached for how long to wait for a sketch.
const __wall = Date.now, __began = __wall(), __WallDate = Date;
globalThis.Date = class extends __WallDate { constructor(...a) { if (a.length) super(...a); else super(__began + __T); } static now() { return __began + __T; } };
var __timers = [], __timer = 0;
function __later(f, ms, every, args) { __timers.push({ id: ++__timer, at: __T + (+ms || 0), f, every: every ? Math.max(+ms || 0, 1) : 0, args }); return __timer; }
function __unlater(id) { __timers = __timers.filter(t => t.id !== id); }
function __timers_due() {
  for (const t of __timers.filter(q => q.at <= __T).sort((p, q) => p.at - q.at)) {
    if (t.every) t.at += t.every * Math.ceil((__T - t.at + 1) / t.every); else __unlater(t.id);
    if (typeof t.f === 'function') t.f(...t.args);
  }
}
// UTF-8 as the web's TextEncoder/TextDecoder have it; QuickJS itself has neither, and p5's ASCII STL reader asks for TextDecoder.
function __utf8_encode(text) {
  const out = [], s = String(text);
  for (let i = 0; i < s.length; ++i) {
    let cp = s.charCodeAt(i);
    if (cp >= 0xd800 && cp <= 0xdbff && i + 1 < s.length) {
      const low = s.charCodeAt(i + 1);
      if (low >= 0xdc00 && low <= 0xdfff) cp = 0x10000 + ((cp - 0xd800) << 10) + low - 0xdc00, ++i;
    }
    if (cp >= 0xd800 && cp <= 0xdfff) cp = 0xfffd;
    if (cp < 0x80) out.push(cp);
    else if (cp < 0x800) out.push(0xc0 | cp >> 6, 0x80 | cp & 0x3f);
    else if (cp < 0x10000) out.push(0xe0 | cp >> 12, 0x80 | cp >> 6 & 0x3f, 0x80 | cp & 0x3f);
    else out.push(0xf0 | cp >> 18, 0x80 | cp >> 12 & 0x3f, 0x80 | cp >> 6 & 0x3f, 0x80 | cp & 0x3f);
  }
  return Uint8Array.from(out);
}
function __utf8_decode(bytes) {
  let out = '';
  for (let i = 0; i < bytes.length;) {
    const a = bytes[i++];
    if (a < 0x80) { out += String.fromCharCode(a); continue; }
    let need = 0, cp = 0, min = 0;
    if (a >= 0xc2 && a <= 0xdf) need = 1, cp = a & 0x1f, min = 0x80;
    else if (a >= 0xe0 && a <= 0xef) need = 2, cp = a & 0x0f, min = 0x800;
    else if (a >= 0xf0 && a <= 0xf4) need = 3, cp = a & 0x07, min = 0x10000;
    else { out += '\ufffd'; continue; }
    let bad = false;
    for (let j = 0; j < need; ++j) {
      const b = bytes[i];
      if (b < 0x80 || b > 0xbf) { bad = true; break; }
      cp = (cp << 6) | (b & 0x3f), ++i;
    }
    out += bad || cp < min || cp >= 0xd800 && cp <= 0xdfff || cp > 0x10ffff ? '\ufffd' : String.fromCodePoint(cp);
  }
  return out;
}
class __TextEncoder {
  encode(text) { return __utf8_encode(text ?? ''); }
  encodeInto(text, into) {
    const s = String(text ?? '');
    let read = 0, written = 0;
    while (read < s.length) {
      let cp = s.charCodeAt(read), units = 1;
      if (cp >= 0xd800 && cp <= 0xdbff && read + 1 < s.length) {
        const low = s.charCodeAt(read + 1);
        if (low >= 0xdc00 && low <= 0xdfff) cp = 0x10000 + ((cp - 0xd800) << 10) + low - 0xdc00, units = 2;
      }
      if (cp >= 0xd800 && cp <= 0xdfff) cp = 0xfffd;
      const bytes = __utf8_encode(String.fromCodePoint(cp));
      if (written + bytes.length > into.length) break;
      into.set(bytes, written), written += bytes.length, read += units;
    }
    return { read, written };
  }
}
class __TextDecoder {
  constructor(label, options) { const which = String(label || 'utf-8').toLowerCase(); if (!['utf-8', 'utf8', 'unicode-1-1-utf-8'].includes(which)) throw new RangeError('unsupported encoding: ' + which); this.encoding = 'utf-8', this.fatal = !!(options && options.fatal), this.ignoreBOM = !!(options && options.ignoreBOM); }
  decode(input) { let view = input instanceof ArrayBuffer ? new Uint8Array(input) : ArrayBuffer.isView(input) ? new Uint8Array(input.buffer, input.byteOffset, input.byteLength) : new Uint8Array(0); if (!this.ignoreBOM && view[0] === 0xef && view[1] === 0xbb && view[2] === 0xbf) view = view.subarray(3); return __utf8_decode(view); }
}
function __bytes_view(one) {
  if (one instanceof ArrayBuffer) return new Uint8Array(one);
  if (ArrayBuffer.isView(one)) return new Uint8Array(one.buffer, one.byteOffset, one.byteLength);
  if (one instanceof __Blob) return one._bytes;
  if (typeof one === 'string') return __utf8_encode(one);
  return new Uint8Array(0);
}
class __Blob {
  constructor(parts = [], options = {}) {
    const views = Array.from(parts, __bytes_view), size = views.reduce((n, one) => n + one.length, 0), all = new Uint8Array(size);
    let at = 0;
    for (const one of views) all.set(one, at), at += one.length;
    this._bytes = all, this.size = size, this.type = options.type || '';
  }
  async arrayBuffer() { return this._bytes.slice().buffer; }
  async text() { return __utf8_decode(this._bytes); }
  slice(from = 0, to = this.size, type = '') { return new __Blob([this._bytes.slice(Math.max(0, from), Math.max(0, to))], { type }); }
}
class __XMLHttpRequest {
  constructor() { this.readyState = 0, this.status = 0, this.statusText = '', this.response = null, this.responseText = '', this.responseType = '', this.upload = {}; }
  open(method, url, async = true) { this._method = method, this._url = url, this._async = async !== false, this.readyState = 1; }
  setRequestHeader() {}
  send() {
    const finish = () => {
      const bytes = typeof this._url === 'string' ? __bytes_read(this._url) : null, head = String(this._method).toUpperCase() === 'HEAD';
      this.status = bytes === null ? 404 : 200, this.statusText = bytes === null ? 'Not Found' : 'OK', this.readyState = 4;
      const body = bytes === null || head ? new ArrayBuffer(0) : bytes;
      if (this.responseType === 'arraybuffer') this.response = body;
      else if (this.responseType === 'blob') this.response = new __Blob([body]);
      else {
        const text = bytes === null || head ? '' : __text_read(this._url) ?? __utf8_decode(new Uint8Array(body));
        this.responseText = this.responseType === '' || this.responseType === 'text' ? text : '';
        if (this.responseType === 'json') { try { this.response = JSON.parse(text); } catch { this.response = null; } }
        else if (!this.responseType || this.responseType === 'text') this.response = this.responseText;
      }
      if (typeof this.onreadystatechange === 'function') this.onreadystatechange();
      if (typeof this.onload === 'function') this.onload();
    };
    if (this._async === false) finish(); else Promise.resolve().then(finish);
  }
  abort() { this.readyState = 0; }
  getResponseHeader() { return null; }
  getAllResponseHeaders() { return ''; }
}
var __main = __element('main'), __ids = {};   // (a page's parts it asks for by name: there, and nothing comes of them. p5 counts up its own canvases' names until one is not there)
var __page = { window: globalThis, self: globalThis, document: Object.assign(__element('document'), { readyState: 'complete', body: __element('body'), documentElement: __element('html'), head: __element('head'), createElement: __element, createElementNS: (_, t) => __element(t), createTextNode: () => __element('text'), getElementById: id => /^(defaultCanvas|p5_loading)/.test(id) ? null : __ids[id] = __ids[id] || Object.assign(__element('div'), { id, parentNode: __main }), getElementsByTagName: t => t === 'main' ? [__main] : [], hasFocus: () => true, fonts: __any('fonts'), hidden: false }),
  location: { href: '', search: '', pathname: '/', hostname: 'localhost', protocol: 'file:', origin: 'file://' }, screen: { width: 1920, height: 1080 }, navigator: { userAgent: '', platform: '', language: 'en' },
  mocha: true,   // (p5 starts by itself after a promise, not when it is run under a test: new p5() below is the start)
  innerWidth: 1920, innerHeight: 1080, devicePixelRatio: 1, pageXOffset: 0, pageYOffset: 0, scrollX: 0, scrollY: 0,
  addEventListener() {}, removeEventListener() {}, dispatchEvent() {}, getComputedStyle: () => ({ getPropertyValue: () => '' }), matchMedia: () => ({ matches: false, addListener() {}, addEventListener() {} }),
  requestAnimationFrame: f => (__Q.push(f), __Q.length), cancelAnimationFrame() {}, setTimeout: (f, ms, ...a) => __later(f, ms, false, a), clearTimeout: __unlater, setInterval: (f, ms, ...a) => __later(f, ms, true, a), clearInterval: __unlater,
  performance: { now: () => __T, mark() {}, measure() {} }, console: { log() {}, warn() {}, error() {}, info() {}, debug() {}, trace() {}, table() {}, group() {}, groupCollapsed() {}, groupEnd() {}, time() {}, timeEnd() {}, timeLog() {}, assert() {}, count() {}, countReset() {}, dir() {}, clear() {} }, URL: { createObjectURL: () => '' },
  fetch: (r, o) => {   // (a file that came with it, by the last part of its name, as loadImage's: p5's loadTable, loadJSON and loadStrings, d3.csv and the like. No net)
    const u = typeof r === 'string' ? r : r && r.url, method = String(o && o.method || r && r.method || 'GET').toUpperCase(), head = method === 'HEAD';
    const bytes = typeof u === 'string' ? __bytes_read(u) : null;
    if (bytes === null) return Promise.resolve({ ok: false, status: 404, statusText: 'Not Found', url: u, body: null, headers: { get: () => null }, text: async () => '', json: async () => { throw new Error('not found: ' + u); }, arrayBuffer: async () => new ArrayBuffer(0), blob: async () => new __Blob(), clone() { return this; } });
    const t = head ? '' : __text_read(u) ?? '', body = head ? new ArrayBuffer(0) : bytes;
    return Promise.resolve({ ok: true, status: 200, statusText: 'OK', url: u, body: t, headers: { get: () => null }, text: async () => t, json: async () => JSON.parse(t), arrayBuffer: async () => body.slice(0), blob: async () => new __Blob([body]), clone() { return this; } });
  },
  Request: function (u, o) { this.url = u, Object.assign(this, o); },
  Blob: __Blob, XMLHttpRequest: __XMLHttpRequest, TextEncoder: __TextEncoder, TextDecoder: __TextDecoder,
  Image: function () { return __element('img'); } };
for (const k of ['Headers', 'Response', 'HTMLElement', 'HTMLCanvasElement', 'Element', 'Node', 'ImageData', 'FileReader', 'DOMMatrix', 'Path2D', 'WebGL2RenderingContext', 'WebGLRenderingContext', 'Event', 'MouseEvent', 'TouchEvent', 'KeyboardEvent', 'WheelEvent', 'CustomEvent', 'FontFace']) __page[k] = function () {};
for (const k in __page) Object.defineProperty(globalThis, k, { value: __page[k], writable: true, configurable: true });
