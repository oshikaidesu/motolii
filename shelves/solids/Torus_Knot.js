// Torus Knot: sculpted 3D knot with 3-axis twist, organic warp, and cell cutouts (three.js TorusKnotGeometry: MIT)
// --track@radius:Radius,0.05,3,0.9,0.01
// --track@tube:Tube,0.03,0.6,0.24,0.01
// --track@p:Winds P,1,8,2,1
// --track@q:Winds Q,1,12,3,1
// --track@twist:Twist,-4,4,1.2,0.05
// --track@warp:Warp,0,1,0.2,0.01
// --track@cutout:Cutout,0,0.8,0,0.01
// --track@seed:Seed,0,100,1,1
// --check@lit:Lit,1
import * as THREE from '../../engine/third_party/js/three/three.core.js';

function cellNoise(x, y, z, s) {
    const a = Math.sin(x * 3.1 + s * 1.7) * Math.cos(y * 2.9 - s * 1.3);
    const b = Math.sin(y * 3.7 + z * 2.3 + s * 2.1);
    const c = Math.cos(z * 4.1 - x * 2.7 + s * 0.9);
    return (a + b + c) / 6 + 0.5;
}

export function solid(k) {
    const r = k.radius * k.h * 0.32;
    const tube = Math.max(k.tube * r, 0.005);
    const p = Math.max(1, Math.round(k.p));
    const q = Math.max(1, Math.round(k.q));
    let g = new THREE.TorusKnotGeometry(r, tube, 144, 24, p, q);

    const twist = k.twist;
    const warp = k.warp;
    const seed = k.seed;
    const invR = 1 / Math.max(r, 0.001);
    const pos = g.attributes.position;

    if (Math.abs(twist) > 1e-4 || warp > 1e-4) {
        for (let i = 0; i < pos.count; i++) {
            let x = pos.getX(i);
            let y = pos.getY(i);
            let z = pos.getZ(i);

            // Three-stage axial twist (Y, then X, then Z) for sculpted glass silhouettes.
            if (Math.abs(twist) > 1e-4) {
                const ay = y * invR * twist * 0.75;
                const cy = Math.cos(ay), sy = Math.sin(ay);
                const x1 = x * cy - z * sy;
                const z1 = x * sy + z * cy;
                x = x1; z = z1;

                const ax = x * invR * twist * 0.45;
                const cx = Math.cos(ax), sx = Math.sin(ax);
                const y2 = y * cx - z * sx;
                const z2 = y * sx + z * cx;
                y = y2; z = z2;

                const az = z * invR * twist * 0.35;
                const cz = Math.cos(az), sz = Math.sin(az);
                const x3 = x * cz - y * sz;
                const y3 = x * sz + y * cz;
                x = x3; y = y3;
            }

            if (warp > 1e-4) {
                const nx = x * invR, ny = y * invR, nz = z * invR;
                const amp = warp * tube * 0.85;
                x += Math.sin(ny * 3.2 + nz * 2.1 + seed) * amp;
                y += Math.cos(nz * 3.5 + nx * 2.4 - seed * 0.7) * amp;
                z += Math.sin(nx * 2.8 - ny * 3.1 + seed * 1.3) * amp;
            }

            pos.setXYZ(i, x, y, z);
        }
        pos.needsUpdate = true;
    }

    // Compute smooth normals on the indexed mesh before optional triangle cutout.
    g.computeVertexNormals();

    if (k.cutout > 0.005) {
        const nonIdx = g.index ? g.toNonIndexed() : g;
        const srcPos = nonIdx.attributes.position;
        const srcNorm = nonIdx.attributes.normal;
        const srcUv = nonIdx.attributes.uv;
        const keptPos = [];
        const keptNorm = [];
        const keptUv = [];
        const freq = 2.6 * invR;
        const thresh = k.cutout;
        for (let i = 0; i < srcPos.count; i += 3) {
            const cx = (srcPos.getX(i) + srcPos.getX(i + 1) + srcPos.getX(i + 2)) / 3;
            const cy = (srcPos.getY(i) + srcPos.getY(i + 1) + srcPos.getY(i + 2)) / 3;
            const cz = (srcPos.getZ(i) + srcPos.getZ(i + 1) + srcPos.getZ(i + 2)) / 3;
            if (cellNoise(cx * freq, cy * freq, cz * freq, seed) < thresh) continue;
            for (let j = 0; j < 3; j++) {
                keptPos.push(srcPos.getX(i + j), srcPos.getY(i + j), srcPos.getZ(i + j));
                if (srcNorm) keptNorm.push(srcNorm.getX(i + j), srcNorm.getY(i + j), srcNorm.getZ(i + j));
                if (srcUv) keptUv.push(srcUv.getX(i + j), srcUv.getY(i + j));
            }
        }
        if (keptPos.length > 0) {
            g = new THREE.BufferGeometry();
            g.setAttribute('position', new THREE.Float32BufferAttribute(keptPos, 3));
            if (keptNorm.length > 0) {
                g.setAttribute('normal', new THREE.Float32BufferAttribute(keptNorm, 3));
            } else {
                g.computeVertexNormals();
            }
            if (keptUv.length > 0) {
                g.setAttribute('uv', new THREE.Float32BufferAttribute(keptUv, 2));
            }
        }
    }

    return g;
}
