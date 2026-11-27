// Spring: damped harmonic overshoot behaviour (hot-reloaded from shelves/behaviours/)
export function all(n, t, k) {
  const out = new Float64Array(n);
  const freq = Math.max(0.1, k.frequency || 2.0);
  const decay = 3.5;
  for (let i = 0; i < n; ++i) {
    const delay = (k.apart || 0) * i / 360.0;
    const local = Math.max(0, t + (k.offset || 0) - delay);
    const v = 1.0 - Math.exp(-decay * local) * Math.cos(2 * Math.PI * freq * local);
    out[i] = v;
  }
  return out;
}
