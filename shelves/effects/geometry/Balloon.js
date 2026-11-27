// Balloon: inflates any 2D vector shape, text, or logo into a glossy 3D pillow/Mylar balloon mesh.
// Uses continuous vector contours (`k.contours`) when available so sharp spikes stay razor-clean,
// falling back to the alpha distance field (`k.alpha`) for raster images and videos.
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

// 2D Bowyer-Watson Delaunay triangulation over `px, py` (length `n`).
// Appends super-triangle vertices transiently and returns flat triangle indices.
function delaunay2d(px, py) {
  const n = px.length;
  if (n < 3) return [];
  let minX = px[0], maxX = px[0], minY = py[0], maxY = py[0];
  for (let i = 1; i < n; i++) {
    if (px[i] < minX) minX = px[i];
    if (px[i] > maxX) maxX = px[i];
    if (py[i] < minY) minY = py[i];
    if (py[i] > maxY) maxY = py[i];
  }
  const dx = maxX - minX, dy = maxY - minY;
  const dmax = Math.max(dx, dy, 1e-4) * 10;
  const mx = (minX + maxX) * 0.5, my = (minY + maxY) * 0.5;
  const x = new Float64Array(n + 3);
  const y = new Float64Array(n + 3);
  for (let i = 0; i < n; i++) { x[i] = px[i]; y[i] = py[i]; }
  x[n] = mx - 2 * dmax; y[n] = my - dmax;
  x[n + 1] = mx + 2 * dmax; y[n + 1] = my - dmax;
  x[n + 2] = mx; y[n + 2] = my + 2 * dmax;

  // Compute circumcircle (cx, cy, r2) of triangle (a, b, c).
  const makeTri = (a, b, c) => {
    const ax = x[a], ay = y[a], bx = x[b], by = y[b], cx = x[c], cy = y[c];
    const D = 2 * (ax * (by - cy) + bx * (cy - ay) + cx * (ay - by));
    if (Math.abs(D) < 1e-18) return null;
    const a2 = ax * ax + ay * ay, b2 = bx * bx + by * by, c2 = cx * cx + cy * cy;
    const ux = (a2 * (by - cy) + b2 * (cy - ay) + c2 * (ay - by)) / D;
    const uy = (a2 * (cx - bx) + b2 * (ax - cx) + c2 * (bx - ax)) / D;
    const r2 = (ux - ax) * (ux - ax) + (uy - ay) * (uy - ay);
    return { a, b, c, ux, uy, r2 };
  };

  let tris = [makeTri(n, n + 1, n + 2)];
  const order = new Int32Array(n);
  for (let i = 0; i < n; i++) order[i] = i;
  order.sort((i, j) => (x[i] - x[j]) || (y[i] - y[j]));

  const badEdges = [];
  for (let oi = 0; oi < n; oi++) {
    const p = order[oi];
    const qx = x[p], qy = y[p];
    const next = [];
    badEdges.length = 0;
    for (let t = 0; t < tris.length; t++) {
      const tr = tris[t];
      const ex = qx - tr.ux, ey = qy - tr.uy;
      if (ex * ex + ey * ey <= tr.r2 + 1e-12) {
        badEdges.push(tr.a, tr.b, tr.b, tr.c, tr.c, tr.a);
      } else {
        next.push(tr);
      }
    }
    // Keep only non-shared boundary edges of the cavity.
    const m = badEdges.length;
    for (let i = 0; i < m; i += 2) {
      const ea = badEdges[i], eb = badEdges[i + 1];
      let shared = false;
      for (let j = 0; j < m; j += 2) {
        if (i !== j && badEdges[j] === eb && badEdges[j + 1] === ea) {
          shared = true;
          break;
        }
      }
      if (!shared) {
        const nt = makeTri(ea, eb, p);
        if (nt) next.push(nt);
      }
    }
    tris = next;
  }

  const out = [];
  for (let t = 0; t < tris.length; t++) {
    const tr = tris[t];
    if (tr.a >= n || tr.b >= n || tr.c >= n) continue;
    const area = (x[tr.b] - x[tr.a]) * (y[tr.c] - y[tr.a]) -
                 (y[tr.b] - y[tr.a]) * (x[tr.c] - x[tr.a]);
    if (area > 1e-12) out.push(tr.a, tr.b, tr.c);
    else if (area < -1e-12) out.push(tr.a, tr.c, tr.b);
  }
  return out;
}

// Continuous vector balloon: preserves exact floating-point spike vertices and
// silhouette edges, with a smoothly relaxed pneumatic interior dome.
function solidFromContours(k) {
  const segs = [];
  let minX = 1e9, maxX = -1e9, minY = 1e9, maxY = -1e9;
  for (const ring of k.contours) {
    const m = ring.length >> 1;
    if (m < 3) continue;
    for (let i = 0; i < m; i++) {
      const ax = ring[2 * i], ay = ring[2 * i + 1];
      const ni = (i + 1) % m;
      const bx = ring[2 * ni], by = ring[2 * ni + 1];
      if (Math.hypot(bx - ax, by - ay) < 1e-6) continue;
      segs.push(ax, ay, bx, by);
      if (ax < minX) minX = ax;
      if (ax > maxX) maxX = ax;
      if (ay < minY) minY = ay;
      if (ay > maxY) maxY = ay;
    }
  }
  const nSeg = segs.length >> 2;
  if (nSeg < 3) return new THREE.BufferGeometry();

  const span = Math.max(maxX - minX, maxY - minY, 1e-4);
  const res = Math.max(24, Math.min(84, Math.round((k.precision || 140) * 0.45)));
  const step = span / res;

  const pointIn = (qx, qy) => {
    let inside = false;
    for (let i = 0; i < segs.length; i += 4) {
      const ax = segs[i], ay = segs[i + 1], bx = segs[i + 2], by = segs[i + 3];
      if ((ay > qy) !== (by > qy)) {
        const ix = ax + ((qy - ay) * (bx - ax)) / (by - ay);
        if (qx < ix) inside = !inside;
      }
    }
    return inside;
  };
  const distToSegs = (qx, qy) => {
    let best2 = 1e20;
    for (let i = 0; i < segs.length; i += 4) {
      const ax = segs[i], ay = segs[i + 1], bx = segs[i + 2], by = segs[i + 3];
      const dx = bx - ax, dy = by - ay;
      const l2 = dx * dx + dy * dy;
      let t = l2 > 0 ? ((qx - ax) * dx + (qy - ay) * dy) / l2 : 0;
      if (t < 0) t = 0;
      else if (t > 1) t = 1;
      const ex = qx - (ax + t * dx), ey = qy - (ay + t * dy);
      const d2 = ex * ex + ey * ey;
      if (d2 < best2) best2 = d2;
    }
    return Math.sqrt(best2);
  };

  // Sample continuous boundary edges (preserving exact corner/spike apices).
  const px = [], py = [], isRim = [], dist = [];
  const keyMap = new Map();
  const addPt = (x, y, rim, d) => {
    const key = Math.round(x * 1e4) + ',' + Math.round(y * 1e4);
    const prev = keyMap.get(key);
    if (prev !== undefined) return prev;
    const id = px.length;
    keyMap.set(key, id);
    px.push(x); py.push(y); isRim.push(rim ? 1 : 0); dist.push(d);
    return id;
  };

  const rimPairs = [];
  for (let i = 0; i < segs.length; i += 4) {
    const ax = segs[i], ay = segs[i + 1], bx = segs[i + 2], by = segs[i + 3];
    const len = Math.hypot(bx - ax, by - ay);
    const sub = Math.max(1, Math.min(48, Math.ceil(len / (step * 0.85))));
    let prevId = addPt(ax, ay, true, 0);
    for (let s = 1; s <= sub; s++) {
      const t = s / sub;
      const id = addPt(ax + (bx - ax) * t, ay + (by - ay) * t, true, 0);
      if (id !== prevId) rimPairs.push([prevId, id]);
      prevId = id;
    }
  }

  // Add interior Steiner grid points well inside the continuous contour.
  const nx = Math.ceil((maxX - minX) / step);
  const ny = Math.ceil((maxY - minY) / step);
  const margin = step * 0.42;
  for (let iy = 1; iy < ny; iy++) {
    const y = minY + iy * step;
    for (let ix = 1; ix < nx; ix++) {
      const x = minX + (ix + (iy & 1) * 0.5) * step;
      if (!pointIn(x, y)) continue;
      const d = distToSegs(x, y);
      if (d > margin) addPt(x, y, false, d);
    }
  }

  // Triangulate and refine any missing rim segment once so sharp spikes stay
  // 100% faithful to the continuous contour.
  let rawTris = delaunay2d(px, py);
  const hasEdge = (tris) => {
    const set = new Set();
    for (let i = 0; i < tris.length; i += 3) {
      const a = tris[i], b = tris[i + 1], c = tris[i + 2];
      set.add(a < b ? a * 65536 + b : b * 65536 + a);
      set.add(b < c ? b * 65536 + c : c * 65536 + b);
      set.add(c < a ? c * 65536 + a : a * 65536 + c);
    }
    return set;
  };
  for (let pass = 0; pass < 2; pass++) {
    const edges = hasEdge(rawTris);
    let split = false;
    const nextPairs = [];
    for (let i = 0; i < rimPairs.length; i++) {
      const [a, b] = rimPairs[i];
      const key = a < b ? a * 65536 + b : b * 65536 + a;
      if (!edges.has(key) && Math.hypot(px[b] - px[a], py[b] - py[a]) > step * 0.08) {
        const mid = addPt((px[a] + px[b]) * 0.5, (py[a] + py[b]) * 0.5, true, 0);
        nextPairs.push([a, mid], [mid, b]);
        split = true;
      } else {
        nextPairs.push([a, b]);
      }
    }
    rimPairs.length = 0;
    for (const p of nextPairs) rimPairs.push(p);
    if (!split) break;
    rawTris = delaunay2d(px, py);
  }

  // Keep only triangles strictly inside the continuous contour (checks centroid
  // and all 3 edge midpoints so no triangle bridges across concave spikes).
  const onTol = step * 0.05;
  const okMid = (ax, ay, bx, by) => {
    const mx = (ax + bx) * 0.5, my = (ay + by) * 0.5;
    return distToSegs(mx, my) <= onTol || pointIn(mx, my);
  };
  const kept = [];
  for (let i = 0; i < rawTris.length; i += 3) {
    const a = rawTris[i], b = rawTris[i + 1], c = rawTris[i + 2];
    const cx = (px[a] + px[b] + px[c]) / 3;
    const cy = (py[a] + py[b] + py[c]) / 3;
    if (!pointIn(cx, cy)) continue;
    if (!okMid(px[a], py[a], px[b], py[b])) continue;
    if (!okMid(px[b], py[b], px[c], py[c])) continue;
    if (!okMid(px[c], py[c], px[a], py[a])) continue;
    kept.push(a, b, c);
  }
  if (kept.length === 0) return new THREE.BufferGeometry();

  // Build neighbor graph & boundary edges from the kept interior triangles.
  const n = px.length;
  const nbrSet = Array.from({ length: n }, () => new Set());
  const edgeCnt = new Map();
  const addTriEdge = (u, v) => {
    nbrSet[u].add(v);
    nbrSet[v].add(u);
    const key = u + ',' + v;
    edgeCnt.set(key, (edgeCnt.get(key) || 0) + 1);
  };
  for (let i = 0; i < kept.length; i += 3) {
    const a = kept[i], b = kept[i + 1], c = kept[i + 2];
    addTriEdge(a, b); addTriEdge(b, c); addTriEdge(c, a);
  }
  const nbrs = nbrSet.map((s) => Array.from(s));

  // Smooth the exact continuous distance field across mesh neighbors while
  // keeping the continuous rim pinned at 0 (no bumps on thin spikes).
  let hA = Float64Array.from(dist);
  let hB = new Float64Array(n);
  for (let pass = 0; pass < 10; pass++) {
    for (let i = 0; i < n; i++) {
      if (isRim[i] || nbrs[i].length === 0) {
        hB[i] = 0;
        continue;
      }
      const nb = nbrs[i];
      let sum = 0;
      for (let j = 0; j < nb.length; j++) sum += hA[nb[j]];
      hB[i] = hA[i] * 0.3 + (sum / nb.length) * 0.7;
    }
    const tmp = hA; hA = hB; hB = tmp;
  }
  let maxD = 1e-4;
  for (let i = 0; i < n; i++) if (hA[i] > maxD) maxD = hA[i];

  const puff = k.inflate * k.h * 0.5;
  const seamH = k.seam * k.h * 0.5;
  const power = Math.max(0.15, k.roundness);
  const halfW = k.w * 0.5, halfH = k.h * 0.5;

  const pos = [];
  const uv = [];
  const indices = [];
  const fId = new Int32Array(n).fill(-1);
  const bId = new Int32Array(n).fill(-1);
  const emitVert = (v, isFront) => {
    const table = isFront ? fId : bId;
    if (table[v] >= 0) return table[v];
    const u = isRim[v] ? 0 : Math.max(0, Math.min(1, hA[v] / maxD));
    const z = isRim[v] ? seamH : seamH + puff * Math.pow(u, power);
    const id = pos.length / 3;
    pos.push(px[v], py[v], isFront ? z : -z);
    uv.push(
      Math.max(0, Math.min(1, (px[v] + halfW) / k.w)),
      Math.max(0, Math.min(1, (py[v] + halfH) / k.h)),
    );
    table[v] = id;
    return id;
  };

  for (let i = 0; i < kept.length; i += 3) {
    const a = kept[i], b = kept[i + 1], c = kept[i + 2];
    indices.push(emitVert(a, true), emitVert(b, true), emitVert(c, true));
    indices.push(emitVert(a, false), emitVert(c, false), emitVert(b, false));
  }
  // Stitch outer/hole seam boundary edges cleanly between +seamH and -seamH.
  for (let i = 0; i < kept.length; i += 3) {
    const tri = [kept[i], kept[i + 1], kept[i + 2]];
    for (let e = 0; e < 3; e++) {
      const u = tri[e], v = tri[(e + 1) % 3];
      if (!edgeCnt.has(v + ',' + u)) {
        const fu = emitVert(u, true), fv = emitVert(v, true);
        const bu = emitVert(u, false), bv = emitVert(v, false);
        indices.push(fu, bu, bv, fu, bv, fv);
      }
    }
  }

  const g = new THREE.BufferGeometry();
  g.setAttribute('position', new THREE.Float32BufferAttribute(pos, 3));
  g.setAttribute('uv', new THREE.Float32BufferAttribute(uv, 2));
  g.setIndex(indices);
  g.computeVertexNormals();
  return g;
}

export function solid(k) {
  if (k.contours && k.contours.length > 0) return solidFromContours(k);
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
