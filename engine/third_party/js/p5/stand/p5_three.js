// A three.js scene with no WebGLRenderer: three.core.js makes everything else. What its renderer is told to draw is taken
// mesh by mesh, each pair of a shape and a material one part, a solid of its own in the world, its meshes that solid's copies
// (document/scripts/adapter.h). Seen as its camera sees it: the eye's view brought to the world's, so the sketch's camera moves its solids
// and the world's own camera stays free.
var __parts = [], __part_of = new Map(), __three = null, __lights = new Map(), __lights_at = -1;
function __orbit(camera) {   // (what OrbitControls does to a camera it is given: it looks at the target, three.js's examples/jsm/controls; the hand on it is the world's camera here)
  const c = __any('controls');
  c.target = new THREE.Vector3(), c.update = () => { camera.lookAt(c.target); return true; };
  c.update();
  return c;
}
const __any_names = new Proxy({ OrbitControls: __orbit, MapControls: __orbit }, { get: (t, k) => k in t ? t[k] : __any(String(k)) });
function __three_stand() {
  const stand = { domElement: drawingContext.canvas, shadowMap: {}, capabilities: __any('capabilities'), info: __any('info'), xr: __any('xr'), getPixelRatio: () => 1, getSize: v => v.set(1920, 1080),
    setAnimationLoop(f) { if (f) { const go = t => { f(t), requestAnimationFrame(go); }; requestAnimationFrame(go); } }, render: (scene, camera) => __three_render(scene, camera) };
  const WebGLRenderer = function () { return new Proxy(stand, { get: (t, k) => k in t ? t[k] : () => undefined, set: (t, k, v) => (t[k] = v, true) }); };
  globalThis.THREE = new Proxy(Object.assign({}, THREE, { WebGLRenderer, WebGLRenderTarget: THREE.RenderTarget }), { get: (t, k) => k in t ? t[k] : __any(String(k)) });   // (what lives with the renderer, not in three.core.js)
}
function __three_at(g, i) { return [g.attributes.position.getX(i), g.attributes.position.getY(i), g.attributes.position.getZ(i)]; }
function __three_order(g) {
  const n = g.index ? g.index.count : g.attributes.position.count, out = new Array(n);
  for (let i = 0; i < n; ++i) out[i] = g.index ? g.index.getX(i) : i;
  return out;
}
function __three_cross(a, b) { return [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]]; }
function __three_unit(v) { const n = Math.hypot(v[0], v[1], v[2]) || 1; return [v[0] / n, v[1] / n, v[2] / n]; }
function __three_colour(g, i) {
  const c = g.attributes.color;
  if (!c || i >= c.count) return null;
  const out = [c.getX(i), c.getY(i), c.getZ(i)];
  if (c.itemSize > 3) out.push(c.getW(i));
  return out;
}
function __three_has_colour(g) {
  const c = g.attributes.color;
  return !!(c && c.count >= g.attributes.position.count);
}
function __three_span(g) {
  g.computeBoundingBox();
  const b = g.boundingBox;
  return Math.max(b.max.x - b.min.x, b.max.y - b.min.y, b.max.z - b.min.z, 1e-6);
}
function __three_segments(g, kind) {
  const order = __three_order(g), out = [];
  if (kind === 'segments') for (let i = 0; i + 1 < order.length; i += 2) out.push([order[i], order[i + 1]]);
  else {
    for (let i = 0; i + 1 < order.length; ++i) out.push([order[i], order[i + 1]]);
    if (kind === 'loop' && order.length > 2) out.push([order[order.length - 1], order[0]]);
  }
  return out;
}
function __three_tube(g, kind, r) {   // (glTF lines and points do not reach Filament's triangles; they are rebuilt as mesh here)
  const pos = [], nrm = [], col = [], idx = [], hasCol = __three_has_colour(g), colourSize = g.attributes.color && g.attributes.color.itemSize > 3 ? 4 : 3, none = colourSize === 4 ? [1, 1, 1, 1] : [1, 1, 1];
  const push = (p, n, c) => (pos.push(p[0], p[1], p[2]), nrm.push(n[0], n[1], n[2]), hasCol && col.push(...(c || none)), pos.length / 3 - 1);
  for (const [ia, ib] of __three_segments(g, kind)) {
    const A = __three_at(g, ia), B = __three_at(g, ib), along = [B[0] - A[0], B[1] - A[1], B[2] - A[2]];
    if (Math.hypot(along[0], along[1], along[2]) < 1e-12) continue;
    const d = __three_unit(along), side = Math.abs(d[1]) < 0.9 ? [0, 1, 0] : [1, 0, 0];
    const u = __three_unit(__three_cross(d, side)), v = __three_cross(d, u), ca = __three_colour(g, ia), cb = __three_colour(g, ib), ring = [];
    for (let k = 0; k < 4; ++k) {
      const q = Math.cos(k * Math.PI / 2), s = Math.sin(k * Math.PI / 2), n = [u[0] * q + v[0] * s, u[1] * q + v[1] * s, u[2] * q + v[2] * s];
      ring.push(push([A[0] + n[0] * r, A[1] + n[1] * r, A[2] + n[2] * r], n, ca));
    }
    for (let k = 0; k < 4; ++k) {
      const q = Math.cos(k * Math.PI / 2), s = Math.sin(k * Math.PI / 2), n = [u[0] * q + v[0] * s, u[1] * q + v[1] * s, u[2] * q + v[2] * s];
      ring.push(push([B[0] + n[0] * r, B[1] + n[1] * r, B[2] + n[2] * r], n, cb));
    }
    const endA = push(A, [-d[0], -d[1], -d[2]], ca), endB = push(B, d, cb), first = ring[0];
    for (let k = 0; k < 4; ++k) {
      const a = first + k, b = first + (k + 1) % 4, c = first + 4 + k, e = first + 4 + (k + 1) % 4;
      idx.push(a, c, b, b, c, e, endA, b, a, endB, e, c);
    }
  }
  return { pos, nrm, col: hasCol ? col : null, idx, colourSize };
}
function __three_octahedra(g, m) {
  const span = __three_span(g), size = m && m.size > 0 ? m.size : 1, r = Math.min(span * 0.008 * size, span * 0.05);
  const maxPts = globalThis.__motolii_limits ? globalThis.__motolii_limits.maxPoints : 20000;
  const fullOrder = __three_order(g), order = maxPts > 0 ? fullOrder.slice(0, maxPts) : fullOrder, pos = [], nrm = [], col = [], idx = [], hasCol = __three_has_colour(g), colourSize = g.attributes.color && g.attributes.color.itemSize > 3 ? 4 : 3, none = colourSize === 4 ? [1, 1, 1, 1] : [1, 1, 1];
  const corners = [[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]], tris = [[0, 2, 4], [2, 1, 4], [1, 3, 4], [3, 0, 4], [2, 0, 5], [1, 2, 5], [3, 1, 5], [0, 3, 5]];
  for (const at of order) {
    const p = __three_at(g, at), c = __three_colour(g, at), first = pos.length / 3;
    for (const q of corners) pos.push(p[0] + q[0] * r, p[1] + q[1] * r, p[2] + q[2] * r), nrm.push(q[0], q[1], q[2]), hasCol && col.push(...(c || none));
    for (const t of tris) idx.push(first + t[0], first + t[1], first + t[2]);
  }
  return { pos, nrm, col: hasCol ? col : null, idx, colourSize };
}
function __three_expand(g, m, kind) {
  if (kind === 'points') return __three_octahedra(g, m);
  if (kind !== 'mesh') return __three_tube(g, kind, __three_span(g) * 0.004);
  return null;
}
function __three_part(mesh, material) {
  const key = mesh.geometry.uuid + '|' + material.uuid;
  let p = __part_of.get(key);
  if (p === undefined) {
    const g = mesh.geometry, kind = mesh.isPoints ? 'points' : mesh.isLineSegments ? 'segments' : mesh.isLineLoop ? 'loop' : mesh.isLine ? 'line' : 'mesh';
    g.computeBoundingBox();
    const b = g.boundingBox, c = b.getCenter(new THREE.Vector3()), made = __three_expand(g, material, kind);
    let high = Math.max(b.max.y - b.min.y, 1e-6);
    if (made) {
      const low = [Infinity, Infinity, Infinity], top = [-Infinity, -Infinity, -Infinity];
      for (let i = 0; i < made.pos.length; i += 3) for (let k = 0; k < 3; ++k) low[k] = Math.min(low[k], made.pos[i + k]), top[k] = Math.max(top[k], made.pos[i + k]);
      high = Math.max(top[1] - low[1], 1e-6), c.set((low[0] + top[0]) / 2, (low[1] + top[1]) / 2, (low[2] + top[2]) / 2);
    }
    if (made && !made.pos.length) return -1;
    __part_of.set(key, p = __parts.length), __parts.push({ geometry: g, material, kind, made, c, high, most: 0, now: 0, frame: -1 });
  }
  return p;
}
function __three_light(o, V) {
  const deg = 180 / Math.PI, s = __three.s, pos = new THREE.Vector3().setFromMatrixPosition(o.matrixWorld).applyMatrix4(V);
  let way = new THREE.Vector3(0, 0, -1).transformDirection(o.matrixWorld);
  if ((o.isDirectionalLight || o.isSpotLight) && o.target) {
    o.target.updateMatrixWorld();
    const from = new THREE.Vector3().setFromMatrixPosition(o.matrixWorld), to = new THREE.Vector3().setFromMatrixPosition(o.target.matrixWorld);
    if (from.distanceToSquared(to) > 1e-12) way = to.sub(from).normalize();
  }
  way.transformDirection(V);
  // Motolii turns local -Z by rotate(z) * rotate_y(y) * rotate_x(x); with z = 0, y = atan2(-x, -z) and x = asin(y).
  const aimed = o.isDirectionalLight || o.isSpotLight;
  const rx = aimed ? Math.asin(Math.max(-1, Math.min(1, way.y))) * deg : 0, ry = aimed ? Math.atan2(-way.x, -way.z) * deg : 0;
  const type = o.isDirectionalLight ? 'sun' : o.isSpotLight ? 'spot' : 'point', out = {
    type, color: o.color.getHexString(), intensity: Math.max(0, Math.min(100, o.intensity || 0)),
    x: pos.x * s, y: pos.y * s, z: (pos.z + __three.d) * s, rx, ry, rz: 0, shadows: o.castShadow ? 1 : 0
  };
  if (type !== 'sun') out.falloff = o.distance > 0 ? Math.max(0.01, Math.min(1000, o.distance * s)) : 10;
  if (type === 'spot') out.cone = Math.max(1, Math.min(89, (o.angle !== undefined ? o.angle : Math.PI / 3) * deg));
  return out;
}
function __three_render(scene, camera) {
  scene.updateMatrixWorld();
  if (!camera.parent) camera.updateMatrixWorld();
  const V = camera.matrixWorldInverse, deg = 180 / Math.PI, w = new THREE.Matrix4(), A = new THREE.Matrix4(), T = new THREE.Matrix4(), one = new THREE.Matrix4(), P = new THREE.Vector3();
  if (!__three) {   // (the distance its things stand from its eye is the stage: what its camera shows there fills it)
    const far = [];
    scene.traverseVisible(o => { if ((o.isMesh || o.isLine || o.isPoints) && o.geometry) { const z = -P.setFromMatrixPosition(o.matrixWorld).applyMatrix4(V).z; if (z > 0) far.push(z); } });
    far.sort((a, b) => a - b);
    const d = Math.max(far.length ? far[far.length >> 1] : 5, 1e-3), high = camera.isPerspectiveCamera ? 2 * d * Math.tan(camera.fov * Math.PI / 360) / (camera.zoom || 1) : (camera.top - camera.bottom) / (camera.zoom || 1);
    __three = { d, s: 3.2154 / high };   // (the height the world's own camera sees at its stage: 2 · 6 · tan 15°)
  }
  const say = (mesh, m, world) => {
    const p = __three_part(mesh, m);
    if (p < 0) return;
    const q = __parts[p], e = A.copy(V).multiply(world).multiply(T.makeTranslation(q.c.x, q.c.y, q.c.z)).scale(P.set(q.high, q.high, q.high)).elements, s = __three.s;
    const sx = Math.hypot(e[0], e[1], e[2]) || 1, sy = Math.hypot(e[4], e[5], e[6]) || 1, sz = Math.hypot(e[8], e[9], e[10]) || 1;
    if (q.frame !== __T) q.frame = __T, q.now = 0;
    q.most = Math.max(q.most, ++q.now);
    __placed.push(e[12] * s, e[13] * s, (e[14] + __three.d) * s, sx * s, sy * s, sz * s, Math.atan2(e[1] / sx, e[0] / sx) * deg, Math.asin(Math.max(-1, Math.min(1, -e[2] / sx))) * deg, Math.atan2(e[6] / sy, e[10] / sz) * deg, p, -1);
  };
  const skipShaderMat = globalThis.__motolii_limits && globalThis.__motolii_limits.shaderMaterial === 'skip';
  if (__lights_at !== __T) __lights.clear(), __lights_at = __T;
  scene.traverseVisible(o => {
    if (o.isDirectionalLight || o.isPointLight || o.isSpotLight) return void __lights.set(o.uuid, __three_light(o, V));
    if (!(o.isMesh || o.isLine || o.isPoints) || !o.geometry || !o.geometry.attributes.position || !o.geometry.attributes.position.count) return;
    const m = Array.isArray(o.material) ? o.material[0] : o.material;
    if (!m || (skipShaderMat && m.isShaderMaterial)) return;
    if (o.isInstancedMesh) for (let i = 0; i < o.count; ++i) o.getMatrixAt(i, one), say(o, m, w.copy(o.matrixWorld).multiply(one));
    else say(o, m, o.matrixWorld);
  });
}
var __whole = null;
function __three_whole() {
  if (__whole) return __whole;
  __to(60);
  const maxParts = globalThis.__motolii_limits ? globalThis.__motolii_limits.maxParts : 48;
  const tone = q => { const c = __three_color_of(q.material); return c ? [c.r, c.g, c.b].map(v => Math.floor(Math.min(v, 0.99) * 3)).join('') : ''; };
  for (const by of [(q, i) => i, q => q.geometry.uuid + tone(q), q => q.geometry.uuid]) {
    const of = new Map();
    __whole = { of: __parts.map((q, i) => { const k = by(q, i); if (!of.has(k)) of.set(k, of.size); return of.get(k); }), first: [], most: [] };
    if (maxParts <= 0 || of.size <= maxParts) break;
  }
  __whole.of.forEach((w, i) => { if (__whole.first[w] === undefined) __whole.first[w] = i; __whole.most[w] = (__whole.most[w] || 0) + __parts[i].most; });
  return __whole;
}
function __three_lights() {
  __three_whole();
  return JSON.stringify([...__lights.values()]);
}
function __three_attr(a, n, size) {
  const o = new Float32Array(n * size);
  for (let i = 0; i < n; ++i) {
    o[i * size] = a.getX(i), o[i * size + 1] = a.getY(i);
    if (size > 2) o[i * size + 2] = a.getZ(i);
    if (size > 3) o[i * size + 3] = a.getW(i);
  }
  return o;
}
function __three_pixels(map) {
  const im = map && map.image, data = im && (im.data || im.bytes), w = im && im.width | 0, h = im && im.height | 0;
  if (!data || w <= 0 || h <= 0) return null;
  const count = w * h, channels = data.length === count * 4 ? 4 : data.length === count * 3 ? 3 : 0;
  if (!channels) return null;
  const floats = data instanceof Float32Array || data instanceof Float64Array, rgba = new Uint8Array(count * 4), flip = map.flipY === false;
  for (let y = 0; y < h; ++y) {
    const dstY = flip ? h - 1 - y : y;
    for (let x = 0; x < w; ++x) {
      const si = (y * w + x) * channels, di = (dstY * w + x) * 4;
      for (let k = 0; k < 4; ++k) {
        const v = k < channels ? data[si + k] : 255;
        rgba[di + k] = Math.max(0, Math.min(255, Math.round(floats ? v * 255 : v)));
      }
    }
  }
  return { rgba, w, h };
}
function __three_same_pixels(a, b) {
  if (a === b) return true;
  if (!a || !b || a.w !== b.w || a.h !== b.h || a.rgba.length !== b.rgba.length) return false;
  for (let i = 0; i < a.rgba.length; ++i) if (a.rgba[i] !== b.rgba[i]) return false;
  return true;
}
function __three_map_pixels(map, cache) {
  const im = map && map.image;
  if (!im || (typeof im !== 'object' && typeof im !== 'function')) return __three_pixels(map);
  const flip = map.flipY === false ? 1 : 0;
  let by = cache.get(im);
  if (!by) cache.set(im, by = [null, null]);
  if (by[flip] === null) by[flip] = __three_pixels(map);
  return by[flip];
}
function __three_pack_metallic_roughness(roughness, metalness) {
  const w = Math.max(roughness ? roughness.w : 0, metalness ? metalness.w : 0), h = Math.max(roughness ? roughness.h : 0, metalness ? metalness.h : 0);
  if (!w || !h) return null;
  const rgba = new Uint8Array(w * h * 4), at = (p, x, y, c) => {
    const sx = Math.min(p.w - 1, Math.floor((x + 0.5) * p.w / w)), sy = Math.min(p.h - 1, Math.floor((y + 0.5) * p.h / h));
    return p.rgba[(sy * p.w + sx) * 4 + c];
  };
  for (let y = 0; y < h; ++y) for (let x = 0; x < w; ++x) {
    const i = (y * w + x) * 4;
    rgba[i] = 255, rgba[i + 1] = roughness ? at(roughness, x, y, 1) : 255, rgba[i + 2] = metalness ? at(metalness, x, y, 2) : 255, rgba[i + 3] = 255;
  }
  return { rgba, w, h };
}
function __three_metallic_roughness_pixels(m, pixels) {
  if (!m.roughnessMap && !m.metalnessMap) return null;
  const r = pixels(m.roughnessMap), b = pixels(m.metalnessMap), R = m.roughnessMap, B = m.metalnessMap;
  if (!r && !b) return null;
  if (R && B && r && (R === B || (R.image === B.image && (R.flipY === false) === (B.flipY === false)))) return r;   // (three.js and glTF both read roughness from G and metalness from B)
  return __three_pack_metallic_roughness(r, b);
}
function __three_crc32(bytes, from, to) {
  if (!__three_crc32.table) __three_crc32.table = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; ++k) c = c & 1 ? 0xEDB88320 ^ c >>> 1 : c >>> 1; return c >>> 0; });
  let c = 0xFFFFFFFF;
  for (let i = from; i < to; ++i) c = __three_crc32.table[(c ^ bytes[i]) & 255] ^ c >>> 8;
  return ~c >>> 0;
}
function __three_png(pixels) {
  const { rgba, w, h } = pixels, scan = new Uint8Array(h * (1 + w * 4));
  for (let y = 0; y < h; ++y) scan.set(rgba.subarray(y * w * 4, (y + 1) * w * 4), y * (1 + w * 4) + 1);
  const blocks = Math.max(1, Math.ceil(scan.length / 65535)), z = new Uint8Array(2 + scan.length + blocks * 5 + 4);
  let at = 0, inAt = 0;
  z[at++] = 0x78, z[at++] = 0x01;
  do {
    const n = Math.min(65535, scan.length - inAt);
    z[at++] = inAt + n >= scan.length ? 1 : 0, z[at++] = n & 255, z[at++] = n >>> 8 & 255, z[at++] = ~n & 255, z[at++] = ~n >>> 8 & 255;
    z.set(scan.subarray(inAt, inAt + n), at), at += n, inAt += n;
  } while (inAt < scan.length);
  let a = 1, b = 0;
  for (let i = 0; i < scan.length; ++i) a = (a + scan[i]) % 65521, b = (b + a) % 65521;
  z[at++] = b >>> 8 & 255, z[at++] = b & 255, z[at++] = a >>> 8 & 255, z[at++] = a & 255;
  const big = (out, at, v) => { out[at] = v >>> 24 & 255, out[at + 1] = v >>> 16 & 255, out[at + 2] = v >>> 8 & 255, out[at + 3] = v & 255; };
  const chunk = (type, data) => {
    const out = new Uint8Array(12 + data.length);
    big(out, 0, data.length);
    for (let i = 0; i < 4; ++i) out[4 + i] = type.charCodeAt(i);
    out.set(data, 8), big(out, 8 + data.length, __three_crc32(out, 4, 8 + data.length));
    return out;
  };
  const head = new Uint8Array(13);
  big(head, 0, w), big(head, 4, h), head[8] = 8, head[9] = 6;
  const chunks = [[137, 80, 78, 71, 13, 10, 26, 10], chunk('IHDR', head), chunk('IDAT', z.subarray(0, at)), chunk('IEND', new Uint8Array(0))], n = chunks.reduce((n, c) => n + c.length, 0), png = new Uint8Array(n);
  for (let at = 0, i = 0; i < chunks.length; ++i) png.set(chunks[i], at), at += chunks[i].length;
  return png;
}
function __three_color_of(m) {
  if (m && m.color) return m.color;
  if (m && m.uniforms) for (const k of Object.keys(m.uniforms)) {
    const v = m.uniforms[k] && m.uniforms[k].value;
    if (v && v.isColor) return v;
  }
  return null;
}
function __three_map_of(m) {
  if (m && m.map) return m.map;
  if (m && m.uniforms) for (const k of Object.keys(m.uniforms)) {
    const v = m.uniforms[k] && m.uniforms[k].value;
    if (v && v.isTexture) return v;
  }
  return null;
}
function __three_texture_book(put) {
  const cache = new Map(), crcs = new Map(), used = [], book = { images: [], textures: [] };
  const crc = p => {
    let c = crcs.get(p);
    if (c === undefined) crcs.set(p, c = __three_crc32(p.rgba, 0, p.rgba.length));
    return c;
  };
  const use = p => {
    if (!p) return -1;
    const sum = crc(p);
    for (const u of used) if (u.sum === sum && __three_same_pixels(u.p, p)) return u.texture;
    const view = put(__three_png(p)), image = book.images.length, texture = book.textures.length;
    book.images.push({ bufferView: view, mimeType: 'image/png' }), book.textures.push({ source: image }), used.push({ p, sum, texture });
    return texture;
  };
  book.pixels = map => __three_map_pixels(map, cache), book.use = use, book.useMap = map => use(book.pixels(map));
  return book;
}
function __three_part_pixels(q) {
  if (!('pixels' in q)) q.pixels = __three_pixels(__three_map_of(q.material));
  return q.pixels;
}
function __three_material(m, textures, uv1) {
  const c = __three_color_of(m) || new THREE.Color(1, 1, 1), opacity = m.opacity === undefined ? 1 : m.opacity, pbr = {
    baseColorFactor: [c.r, c.g, c.b, opacity],
    metallicFactor: m.metalness === undefined ? 0 : m.metalness,
    roughnessFactor: m.roughness === undefined ? 1 : m.roughness,
  };
  const base = textures.useMap(__three_map_of(m));
  if (base >= 0) pbr.baseColorTexture = { index: base };
  const out = { pbrMetallicRoughness: pbr }, extensions = {};
  const normal = textures.useMap(m.normalMap);
  if (normal >= 0) {
    out.normalTexture = { index: normal };
    if (m.normalScale && m.normalScale.x !== undefined && m.normalScale.x !== 1) out.normalTexture.scale = m.normalScale.x;
  }
  const metallicRoughness = textures.use(__three_metallic_roughness_pixels(m, textures.pixels));
  if (metallicRoughness >= 0) pbr.metallicRoughnessTexture = { index: metallicRoughness };
  const occlusion = textures.useMap(m.aoMap);
  if (occlusion >= 0) {
    out.occlusionTexture = { index: occlusion, texCoord: uv1 ? 1 : 0 };
    if (m.aoMapIntensity !== undefined && m.aoMapIntensity !== 1) out.occlusionTexture.strength = m.aoMapIntensity;
  }
  const emissiveMap = textures.useMap(m.emissiveMap);
  if (emissiveMap >= 0) out.emissiveTexture = { index: emissiveMap };
  if (m.emissive) {
    const power = m.emissiveIntensity === undefined ? 1 : m.emissiveIntensity, clamp = v => Math.max(0, Math.min(1, v));
    if (power > 1 && (m.emissive.r || m.emissive.g || m.emissive.b)) {
      out.emissiveFactor = [clamp(m.emissive.r), clamp(m.emissive.g), clamp(m.emissive.b)];
      extensions.KHR_materials_emissive_strength = { emissiveStrength: power };
    } else out.emissiveFactor = [clamp(m.emissive.r * power), clamp(m.emissive.g * power), clamp(m.emissive.b * power)];
  }
  if (m.ior !== undefined && m.ior !== 1.5) extensions.KHR_materials_ior = { ior: m.ior };
  if (m.clearcoat > 0) {
    extensions.KHR_materials_clearcoat = { clearcoatFactor: m.clearcoat };
    if (m.clearcoatRoughness !== undefined) extensions.KHR_materials_clearcoat.clearcoatRoughnessFactor = m.clearcoatRoughness;
  }
  if (m.transmission > 0) extensions.KHR_materials_transmission = { transmissionFactor: m.transmission };
  if (m.sheen > 0) {
    const s = m.sheenColor || new THREE.Color(1, 1, 1), clamp = v => Math.max(0, Math.min(1, v));
    extensions.KHR_materials_sheen = { sheenColorFactor: [clamp(s.r * m.sheen), clamp(s.g * m.sheen), clamp(s.b * m.sheen)], sheenRoughnessFactor: m.sheenRoughness === undefined ? 1 : m.sheenRoughness };
  }
  if (m.isMeshBasicMaterial) extensions.KHR_materials_unlit = {};
  if (Object.keys(extensions).length) out.extensions = extensions;
  if (m.alphaTest > 0) out.alphaMode = 'MASK', out.alphaCutoff = m.alphaTest;
  else if (m.transparent || opacity < 1) out.alphaMode = 'BLEND';
  if (m.side === 2) out.doubleSided = true;
  return out;
}
function __three_own(q) {
  const m = q.material;
  return !!(__three_part_pixels(q) || __three_has_colour(q.geometry) || m.transparent || m.alphaTest > 0 || (m.opacity !== undefined && m.opacity < 1) || m.side === 2 || (m.emissive && (m.emissive.r || m.emissive.g || m.emissive.b)) ||
    m.normalMap || m.roughnessMap || m.metalnessMap || m.aoMap || m.emissiveMap || m.isMeshBasicMaterial || m.flatShading || m.clearcoat > 0 || m.transmission > 0 || m.sheen > 0 || (m.ior !== undefined && m.ior !== 1.5) || (m.emissiveIntensity !== undefined && m.emissiveIntensity > 1));
}
function __three_glb(w) {   // (a part's shape as a .glb, what a solid is read from: the glTF 2.0 container's chunks, written out)
  const q = __parts[__three_whole().first[w]], g = q.geometry, m = q.material;
  let pos, nrm = null, uv = null, uv1 = null, col = null, idx, colourSize = 3;
  if (q.made) {
    pos = Float32Array.from(q.made.pos), idx = Uint32Array.from(q.made.idx);
    if (!m.flatShading) nrm = Float32Array.from(q.made.nrm);
    if (q.made.col) col = Float32Array.from(q.made.col), colourSize = q.made.colourSize;
  } else {
    const n = g.attributes.position.count;
    pos = __three_attr(g.attributes.position, n, 3);
    if (!m.flatShading) {
      if (!g.attributes.normal) g.computeVertexNormals();
      nrm = __three_attr(g.attributes.normal, n, 3);
    }
    const order = __three_order(g), triangles = order.length - order.length % 3;
    idx = Uint32Array.from(order.slice(0, triangles));
    if (g.attributes.uv && g.attributes.uv.count >= n) {
      uv = __three_attr(g.attributes.uv, n, 2);
      for (let i = 1; i < uv.length; i += 2) uv[i] = 1 - uv[i];   // (glTF UV origin is top-left; three.js is bottom-left)
    }
    if (g.attributes.uv1 && g.attributes.uv1.count >= n) {
      uv1 = __three_attr(g.attributes.uv1, n, 2);
      for (let i = 1; i < uv1.length; i += 2) uv1[i] = 1 - uv1[i];
    }
    if (g.attributes.color && g.attributes.color.count >= n) colourSize = g.attributes.color.itemSize > 3 ? 4 : 3, col = __three_attr(g.attributes.color, n, colourSize);
  }
  const n = pos.length / 3, low = [0, 1, 2].map(k => { let v = Infinity; for (let i = k; i < pos.length; i += 3) v = Math.min(v, pos[i]); return v; }), high = [0, 1, 2].map(k => { let v = -Infinity; for (let i = k; i < pos.length; i += 3) v = Math.max(v, pos[i]); return v; });
  const pieces = [], views = [];
  let size = 0;
  const bytes = a => new Uint8Array(a.buffer, a.byteOffset, a.byteLength);
  const put = a => {
    const pad = (4 - size % 4) % 4;
    if (pad) pieces.push({ at: size, bytes: new Uint8Array(pad) }), size += pad;
    views.push({ buffer: 0, byteOffset: size, byteLength: a.byteLength }), pieces.push({ at: size, bytes: bytes(a) }), size += a.byteLength;
    return views.length - 1;
  };
  const vp = put(pos), vn = nrm && put(nrm), vt = uv && put(uv), vt1 = uv1 && put(uv1), vc = col && put(col), vi = put(idx);
  const textures = __three_texture_book(put), material = __three_material(m, textures, !!uv1);
  const tail = (4 - size % 4) % 4;
  if (tail) pieces.push({ at: size, bytes: new Uint8Array(tail) }), size += tail;
  const attributes = { POSITION: 0 }, accessors = [{ bufferView: vp, componentType: 5126, count: n, type: 'VEC3', min: low, max: high }];
  if (nrm) attributes.NORMAL = accessors.length, accessors.push({ bufferView: vn, componentType: 5126, count: n, type: 'VEC3' });
  if (uv) attributes.TEXCOORD_0 = accessors.length, accessors.push({ bufferView: vt, componentType: 5126, count: n, type: 'VEC2' });
  if (uv1) attributes.TEXCOORD_1 = accessors.length, accessors.push({ bufferView: vt1, componentType: 5126, count: n, type: 'VEC2' });
  if (col) attributes.COLOR_0 = accessors.length, accessors.push({ bufferView: vc, componentType: 5126, count: n, type: colourSize === 4 ? 'VEC4' : 'VEC3' });
  const ii = accessors.length;
  accessors.push({ bufferView: vi, componentType: 5125, count: idx.length, type: 'SCALAR' });
  const gltf = { asset: { version: '2.0' }, scene: 0, scenes: [{ nodes: [0] }], nodes: [{ mesh: 0 }], meshes: [{ primitives: [{ attributes, indices: ii, material: 0 }] }], materials: [material],
    buffers: [{ byteLength: size }], bufferViews: views, accessors };
  if (textures.images.length) gltf.images = textures.images, gltf.textures = textures.textures;
  if (material.extensions) gltf.extensionsUsed = Object.keys(material.extensions);
  const json = JSON.stringify(gltf), pad = (4 - json.length % 4) % 4, J = json.length + pad, B = size, all = new Uint8Array(12 + 8 + J + 8 + B), d = new DataView(all.buffer);
  d.setUint32(0, 0x46546C67, true), d.setUint32(4, 2, true), d.setUint32(8, all.length, true), d.setUint32(12, J, true), d.setUint32(16, 0x4E4F534A, true);
  for (let i = 0; i < J; ++i) all[20 + i] = i < json.length ? json.charCodeAt(i) : 32;
  d.setUint32(20 + J, B, true), d.setUint32(24 + J, 0x004E4942, true);
  for (const piece of pieces) all.set(piece.bytes, 28 + J + piece.at);
  return globalThis.__bytes = all, all.length;
}
function __three_says(w) {   // (what a part is, for document/scripts/adapter.h)
  const q = __parts[__three_whole().first[w]], m = q.material, c = __three_color_of(m) || new THREE.Color(1, 1, 1);
  return [__whole.most[w], c.getHexString(), m.metalness === undefined ? 0 : m.metalness, m.roughness === undefined ? 1 : m.roughness, __three_own(q) ? 1 : 0].join(' ');
}
function __three_plain(v, seen) {
  if (typeof v === 'number') return Number.isFinite(v) ? v : null;
  if (typeof v === 'boolean' || typeof v === 'string' || v === null) return v;
  if (typeof v !== 'object') return null;
  if (seen.has(v) || v.isTexture || typeof v.nodeType === 'number') return null;
  if (v.isColor) return { r: v.r, g: v.g, b: v.b };
  if (typeof v.x === 'number' && typeof v.y === 'number') {
    const out = { x: v.x, y: v.y };
    if (typeof v.z === 'number') out.z = v.z;
    if (typeof v.w === 'number') out.w = v.w;
    return out;
  }
  if (Array.isArray(v) || ArrayBuffer.isView(v)) {
    seen.add(v);
    const out = [], n = typeof v.length === 'number' ? v.length : 0;
    for (let i = 0; i < n; ++i) out.push(__three_plain(v[i], seen));
    seen.delete(v);
    return out;
  }
  const proto = Object.getPrototypeOf(v);
  if (proto !== Object.prototype && proto !== null) return null;
  seen.add(v);
  const out = {};
  for (const k of Object.keys(v)) out[k] = __three_plain(v[k], seen);
  seen.delete(v);
  return out;
}
function __three_uniforms(uniforms) {
  const out = {};
  for (const k of Object.keys(uniforms || {})) {
    const u = uniforms[k], v = u && typeof u === 'object' && 'value' in u ? u.value : u;
    out[k] = __three_plain(v, new WeakSet());
  }
  return out;
}
function __three_shader(w) {
  const q = __parts[__three_whole().first[w]], m = q && q.material;
  if (!m || !m.isShaderMaterial || typeof m.vertexShader !== 'string' || typeof m.fragmentShader !== 'string') return '';
  const defines = __three_plain(m.defines || {}, new WeakSet()) || {};
  return JSON.stringify({ vert: m.vertexShader, frag: m.fragmentShader, defines, uniforms: __three_uniforms(m.uniforms), transparent: !!m.transparent, side: m.side | 0, raw: !!m.isRawShaderMaterial });
}
