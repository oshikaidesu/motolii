// Evaluates a script's relate() across the copies of a single layer.
function __copies_by_relate(n, t, k, laid) {
  const names = ['x', 'y', 'z', 'size', 'rotate', 'rotate_x', 'rotate_y', 'opacity'], many = names.length, by = [];
  const things = [];
  for (let i = 0; i < n; ++i) { const o = { i, w: 0, h: 0, id: 0, near: 1, from: { x: NaN, y: NaN } }; names.forEach((name, j) => o[name] = laid[i * many + j]); things.push(o); }
  (relate(things, t, k) || things).forEach((o, m) => by[o && o.i !== undefined ? o.i : m] = o);
  const out = new Float64Array(many * n);
  for (let i = 0; i < n; ++i) names.forEach((name, j) => {
    const was = laid[i * many + j], is = by[i] && by[i][name], to = typeof is === 'number' && isFinite(is) ? is : was;
    out[i * many + j] = name === 'size' || name === 'opacity' ? (was ? to / was : 1) : to - was;
  });
  return out;
}
