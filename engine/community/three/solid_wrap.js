// Compiled once per QuickJS runtime; solid_three.cpp calls globalThis.__runSolid()
// after setting __solidKey, __k, __cover, __contours, and __why.
// three.js and shapes from the web call console.warn/log; QuickJS has no console, so a warning would throw.
globalThis.console ??= { log() {}, info() {}, warn() {}, error() {}, debug() {} };
const __readSolidAttr = (attr, n, comps) => {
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
globalThis.__runSolid = () => {
    const solid = globalThis.__solids?.[globalThis.__solidKey];
    const k = globalThis.__k;
    if (globalThis.__cover) k.alpha = { width: k.coverW, height: k.coverH, values: new Uint8Array(globalThis.__cover) };
    if (globalThis.__contours) k.contours = globalThis.__contours.map(b => new Float32Array(b));
    try {
        if (typeof solid !== 'function') throw new Error('solid export is not a function');
        const g = solid(k), n = g.attributes.position ? g.attributes.position.count : 0;
        if (n && !g.attributes.normal) g.computeVertexNormals();
        globalThis.__pos = __readSolidAttr(g.attributes.position, n, 3);
        globalThis.__nrm = __readSolidAttr(g.attributes.normal, n, 3);
        globalThis.__uv = __readSolidAttr(g.attributes.uv, n, 2);
        if (g.index) {
            const ic = g.index.count;
            if (!g.index.isInterleavedBufferAttribute && g.index.array && g.index.array.length === ic) {
                globalThis.__idx = new Uint32Array(g.index.array);
            } else {
                const idx = new Uint32Array(ic);
                for (let i = 0; i < ic; i++) idx[i] = g.index.getX(i);
                globalThis.__idx = idx;
            }
        } else {
            const idx = new Uint32Array(n);
            for (let i = 0; i < n; i++) idx[i] = i;
            globalThis.__idx = idx;
        }
        globalThis.__repeat = !!g.userData.repeat;
    } catch (e) { globalThis.__why = String(e) + ' ' + (e.stack || ''); }
};
