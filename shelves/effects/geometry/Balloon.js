// Balloon: inflates any 2D text, logo, or shape into a glossy 3D pillow/Mylar balloon mesh from its alpha distance field.
// --label:3d
// --about:Inflates any 2D text, logo, or shape into a glossy 3D balloon.
// --track@inflate:Inflate,0.02,1.5,0.45,0.01
// --track@roundness:Roundness,0.2,1.5,0.48,0.01
// --track@roughness:Roughness,0.02,1,0.12,0.01
// --track@metallic:Metallic,0,1,0.35,0.01
// --group:Advanced
// --track@seam:Seam,0,0.25,0.015,0.005
// --track@precision:Detail,40,220,140,2
// --check@lit:Lit,1
import * as THREE from '../../../engine/third_party/js/three/three.core.js';

// Exact 1D squared Euclidean distance transform (Felzenszwalb & Huttenlocher).
function edt1d(f, n, v, z, out) {
  let k = 0;
  v[0] = 0;
  z[0] = -1e20;
  z[1] = 1e20;
  for (let q = 1; q < n; q++) {
    let s = ((f[q] + q * q) - (f[v[k]] + v[k] * v[k])) / (2 * q - 2 * v[k]);
    while (s <= z[k]) {
      k--;
      s = ((f[q] + q * q) - (f[v[k]] + v[k] * v[k])) / (2 * q - 2 * v[k]);
    }
    k++;
    v[k] = q;
    z[k] = s;
    z[k + 1] = 1e20;
  }
  k = 0;
  for (let q = 0; q < n; q++) {
    while (z[k + 1] < q) k++;
    const d = q - v[k];
    out[q] = d * d + f[v[k]];
  }
}

export function solid(k) {
  if (!k.alpha) return new THREE.BufferGeometry();
  const { width: gw, height: gh, values } = k.alpha;
  if (gw < 2 || gh < 2) return new THREE.BufferGeometry();

  const N = gw * gh;
  const INF = 1e12;
  const inside = new Uint8Array(N);
  const grid = new Float32Array(N);
  let anyInside = false;
  for (let i = 0; i < N; i++) {
    if (values[i] >= 128) {
      inside[i] = 1;
      grid[i] = INF;
      anyInside = true;
    } else {
      grid[i] = 0;
    }
  }
  if (!anyInside) return new THREE.BufferGeometry();

  // Separable 2D EDT: columns then rows.
  const maxDim = Math.max(gw, gh);
  const f = new Float32Array(maxDim);
  const out = new Float32Array(maxDim);
  const v = new Int32Array(maxDim);
  const z = new Float32Array(maxDim + 1);

  for (let x = 0; x < gw; x++) {
    for (let y = 0; y < gh; y++) f[y] = grid[y * gw + x];
    edt1d(f, gh, v, z, out);
    for (let y = 0; y < gh; y++) grid[y * gw + x] = out[y];
  }
  let distA = new Float32Array(N);
  for (let y = 0; y < gh; y++) {
    const row = y * gw;
    for (let x = 0; x < gw; x++) f[x] = grid[row + x];
    edt1d(f, gw, v, z, out);
    for (let x = 0; x < gw; x++) distA[row + x] = Math.sqrt(out[x]);
  }

  // Multi-pass Poisson/Laplacian diffusion softens medial ridges into a plush
  // pneumatic pillow dome (like Blender Cloth Pressure).
  let distB = new Float32Array(N);
  for (let pass = 0; pass < 6; pass++) {
    for (let y = 1; y < gh - 1; y++) {
      const row = y * gw;
      for (let x = 1; x < gw - 1; x++) {
        const idx = row + x;
        if (!inside[idx]) {
          distB[idx] = 0;
          continue;
        }
        distB[idx] =
          (distA[idx] * 2 +
            distA[idx - 1] +
            distA[idx + 1] +
            distA[idx - gw] +
            distA[idx + gw] +
            0.5 *
              (distA[idx - gw - 1] +
                distA[idx - gw + 1] +
                distA[idx + gw - 1] +
                distA[idx + gw + 1])) /
          8;
      }
    }
    const tmp = distA;
    distA = distB;
    distB = tmp;
  }

  let maxD = 1e-4;
  for (let i = 0; i < N; i++) {
    if (distA[i] > maxD) maxD = distA[i];
  }

  // Mark interior cells (2x2 quads where at least 3 corners are inside).
  const cw = gw - 1;
  const ch = gh - 1;
  const cell = new Uint8Array(cw * ch);
  for (let y = 0; y < ch; y++) {
    for (let x = 0; x < cw; x++) {
      const c =
        inside[y * gw + x] +
        inside[y * gw + x + 1] +
        inside[(y + 1) * gw + x] +
        inside[(y + 1) * gw + x + 1];
      if (c >= 3) cell[y * cw + x] = 1;
    }
  }

  // Track grid vertices used by interior cells and their boundary edges so we
  // can smooth diagonal silhouette staircases before emitting triangles.
  const used = new Uint8Array(N);
  const rimAdj = new Map();
  const addRimEdge = (a, b) => {
    let la = rimAdj.get(a);
    if (!la) rimAdj.set(a, (la = []));
    la.push(b);
    let lb = rimAdj.get(b);
    if (!lb) rimAdj.set(b, (lb = []));
    lb.push(a);
  };
  for (let y = 0; y < ch; y++) {
    for (let x = 0; x < cw; x++) {
      if (!cell[y * cw + x]) continue;
      const tl = y * gw + x;
      const tr = tl + 1;
      const bl = tl + gw;
      const br = bl + 1;
      used[tl] = used[tr] = used[bl] = used[br] = 1;
      if (x === 0 || !cell[y * cw + x - 1]) addRimEdge(tl, bl);
      if (y === ch - 1 || !cell[(y + 1) * cw + x]) addRimEdge(bl, br);
      if (x === cw - 1 || !cell[y * cw + x + 1]) addRimEdge(br, tr);
      if (y === 0 || !cell[(y - 1) * cw + x]) addRimEdge(tr, tl);
    }
  }

  const scaleX = k.w / (gw - 1);
  const scaleY = k.h / (gh - 1);
  const halfW = k.w * 0.5;
  const halfH = k.h * 0.5;

  const vx = new Float32Array(N);
  const vy = new Float32Array(N);
  for (let y = 0; y < gh; y++) {
    for (let x = 0; x < gw; x++) {
      const idx = y * gw + x;
      vx[idx] = x * scaleX - halfW;
      vy[idx] = halfH - y * scaleY;
    }
  }

  // Smooth silhouette rim vertices along the contour (eliminates diagonal
  // staircase notches), then gently relax 1-ring interior neighbors.
  const rimVerts = [...rimAdj.keys()];
  const nx = new Float32Array(N);
  const ny = new Float32Array(N);
  for (let pass = 0; pass < 5; pass++) {
    for (const idx of rimVerts) {
      const nb = rimAdj.get(idx);
      if (!nb || nb.length === 0) continue;
      let sx = 0;
      let sy = 0;
      for (let j = 0; j < nb.length; j++) {
        sx += vx[nb[j]];
        sy += vy[nb[j]];
      }
      nx[idx] = vx[idx] * 0.45 + (sx / nb.length) * 0.55;
      ny[idx] = vy[idx] * 0.45 + (sy / nb.length) * 0.55;
    }
    for (const idx of rimVerts) {
      vx[idx] = nx[idx];
      vy[idx] = ny[idx];
    }
  }
  // Relax interior vertices adjacent to the smoothed rim so quads stay clean.
  for (let pass = 0; pass < 2; pass++) {
    for (let y = 1; y < gh - 1; y++) {
      for (let x = 1; x < gw - 1; x++) {
        const idx = y * gw + x;
        if (!used[idx] || rimAdj.has(idx)) continue;
        if (
          used[idx - 1] &&
          used[idx + 1] &&
          used[idx - gw] &&
          used[idx + gw]
        ) {
          nx[idx] =
            (vx[idx] * 2 +
              vx[idx - 1] +
              vx[idx + 1] +
              vx[idx - gw] +
              vx[idx + gw]) /
            6;
          ny[idx] =
            (vy[idx] * 2 +
              vy[idx - 1] +
              vy[idx + 1] +
              vy[idx - gw] +
              vy[idx + gw]) /
            6;
        } else {
          nx[idx] = vx[idx];
          ny[idx] = vy[idx];
        }
      }
    }
    for (let y = 1; y < gh - 1; y++) {
      for (let x = 1; x < gw - 1; x++) {
        const idx = y * gw + x;
        if (!used[idx] || rimAdj.has(idx)) continue;
        vx[idx] = nx[idx];
        vy[idx] = ny[idx];
      }
    }
  }

  const frontId = new Int32Array(N).fill(-1);
  const backId = new Int32Array(N).fill(-1);
  const pos = [];
  const uv = [];
  const indices = [];

  const puff = k.inflate * k.h * 0.5;
  const seamH = k.seam * k.h * 0.5;
  const power = Math.max(0.15, k.roundness);

  const vert = (gx, gy, isFront) => {
    const idx = gy * gw + gx;
    const table = isFront ? frontId : backId;
    if (table[idx] >= 0) return table[idx];
    const isRim = rimAdj.has(idx);
    const u = isRim ? 0 : Math.max(0, Math.min(1, distA[idx] / maxD));
    const h = isRim ? seamH : seamH + puff * Math.pow(u, power);
    const id = pos.length / 3;
    pos.push(vx[idx], vy[idx], isFront ? h : -h);
    // Clamp UVs slightly inside the alpha mask so rim vertices sample clean color.
    const uCoord = Math.max(0, Math.min(1, (vx[idx] + halfW) / k.w));
    const vCoord = Math.max(0, Math.min(1, (vy[idx] + halfH) / k.h));
    uv.push(uCoord, vCoord);
    table[idx] = id;
    return id;
  };

  for (let y = 0; y < ch; y++) {
    for (let x = 0; x < cw; x++) {
      if (!cell[y * cw + x]) continue;
      const ftl = vert(x, y, true);
      const ftr = vert(x + 1, y, true);
      const fbl = vert(x, y + 1, true);
      const fbr = vert(x + 1, y + 1, true);
      indices.push(ftl, fbl, fbr, ftl, fbr, ftr);

      const btl = vert(x, y, false);
      const btr = vert(x + 1, y, false);
      const bbl = vert(x, y + 1, false);
      const bbr = vert(x + 1, y + 1, false);
      indices.push(btl, bbr, bbl, btl, btr, bbr);

      if (x === 0 || !cell[y * cw + x - 1])
        indices.push(ftl, btl, bbl, ftl, bbl, fbl);
      if (y === ch - 1 || !cell[(y + 1) * cw + x])
        indices.push(fbl, bbl, bbr, fbl, bbr, fbr);
      if (x === cw - 1 || !cell[y * cw + x + 1])
        indices.push(fbr, bbr, btr, fbr, btr, ftr);
      if (y === 0 || !cell[(y - 1) * cw + x])
        indices.push(ftr, btr, btl, ftr, btl, ftl);
    }
  }

  const g = new THREE.BufferGeometry();
  g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
  g.setAttribute('uv', new THREE.Float32BufferAttribute(uv, 2));
  g.setIndex(indices);
  g.computeVertexNormals();
  return g;
}
