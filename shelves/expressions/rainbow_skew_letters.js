// Rainbow Skew Letters: per-copy RGB tint + italic skew wave
// --track@speed:Speed:0 10 2
// --track@skew:Skew (deg):-45 45 18
// --track@wave:Wave Y:0 2 0.12

function hslToHex(h, s, l) {
  h = ((h % 1) + 1) % 1;
  const q = l < 0.5 ? l * (1 + s) : l + s - l * s;
  const p = 2 * l - q;
  const f = (t) => {
    t = ((t % 1) + 1) % 1;
    if (t < 1 / 6) return p + (q - p) * 6 * t;
    if (t < 1 / 2) return q;
    if (t < 2 / 3) return p + (q - p) * (2 / 3 - t) * 6;
    return p;
  };
  const r = Math.round(f(h + 1 / 3) * 255);
  const g = Math.round(f(h) * 255);
  const b = Math.round(f(h - 1 / 3) * 255);
  return (r << 16) | (g << 8) | b;
}

function each(i, n, t, k) {
  const u = n > 1 ? i / (n - 1) : 0;
  const phase = t * (k.speed || 2) - u * 3.0;
  return {
    y: Math.sin(phase) * (k.wave || 0.12),
    skew_x: Math.cos(phase) * (k.skew || 18),
    colour: hslToHex(u + t * 0.25, 0.9, 0.6),
  };
}
