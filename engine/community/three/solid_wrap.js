(() => {
// Runs after the shape script is imported. It calls solid(k) and leaves the
// result in globals as flat typed arrays: __pos, __nrm, __uv, __idx and
// __repeat. Normals are computed if the geometry has none, and an unindexed
// geometry gets a sequential index. On failure it sets __why.
// three.js and shapes from the web call console.warn/log; QuickJS has no console, so a warning would throw.
globalThis.console ??= { log() {}, info() {}, warn() {}, error() {}, debug() {} };
const solid = globalThis.__solids?.[globalThis.__solidKey];
const k = globalThis.__k;
if (globalThis.__cover) k.alpha = { width: k.coverW, height: k.coverH, values: new Uint8Array(globalThis.__cover) };
if (globalThis.__contours) k.contours = globalThis.__contours.map(b => new Float32Array(b));
const readAttr = (attr, n, comps) => {
    const out = new Float32Array(n * comps);
    if (!attr || !n) return out;
    if (!attr.isInterleavedBufferAttribute && attr.array && attr.array.length === n * comps) {
        out.set(attr.array);
        return out;
    }
    for (let i = 0; i < n; i++) {
        out[i * comps] = attr.getX(i);
        if (comps > 1) out[i * comps + 1] = attr.getY(i);
        if (comps > 2) out[i * comps + 2] = attr.getZ(i);
    }
    return out;
};
try {
    if (typeof solid !== 'function') throw new Error('solid export is not a function');
    const g = solid(k), n = g.attributes.position ? g.attributes.position.count : 0;
    if (n && !g.attributes.normal) g.computeVertexNormals();
    globalThis.__pos = readAttr(g.attributes.position, n, 3);
    globalThis.__nrm = readAttr(g.attributes.normal, n, 3);
    globalThis.__uv = readAttr(g.attributes.uv, n, 2);
    if (g.index) {
        const ic = g.index.count, idx = new Uint32Array(ic);
        for (let i = 0; i < ic; i++) idx[i] = g.index.getX(i);
        globalThis.__idx = idx;
    } else {
        globalThis.__idx = Uint32Array.from({ length: n }, (_, i) => i);
    }
    globalThis.__repeat = !!g.userData.repeat;
} catch (e) { globalThis.__why = String(e) + ' ' + (e.stack || ''); }
})();
