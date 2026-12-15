// Path Bend: bends split letters, copies, or group children along an Arc, Wave, or Circle curve.
const knobs = {
  mode: { value: "Arc", options: ["Arc", "Wave", "Circle"] },
  bend: { value: 0.45, min: -2, max: 2, step: 0.01 },
  span: { value: 1.6, min: 0.1, max: 6, step: 0.05 },
  offset: { value: 0, min: -1, max: 1, step: 0.01 },
};

const RAD2DEG = 180 / Math.PI;

function each(i, n, t, k, at) {
  const u = n > 1 ? i / (n - 1) : 0.5;
  const span = Math.max(0.05, k.span);
  const s = (u - 0.5) * span;
  const baseX = (at && typeof at.x === "number") ? at.x : s;
  const off = k.offset * span;
  let px = s + off;
  let py = 0;
  let rot = 0;

  if (k.mode === "Arc") {
    const phi = k.bend * Math.PI;
    if (Math.abs(phi) >= 1e-4) {
      const r = span / phi;
      const a = (s + off) / r;
      px = r * Math.sin(a);
      py = r * (Math.cos(a) - 1);
      rot = -a * RAD2DEG;
    }
  } else if (k.mode === "Circle") {
    const r = Math.max(1e-4, span / (2 * Math.PI)) * Math.exp(-k.bend);
    const a = 2 * Math.PI * (u - 0.5 + k.offset);
    px = r * Math.sin(a);
    py = r * (Math.cos(a) - 1);
    rot = -a * RAD2DEG;
  } else if (k.mode === "Wave") {
    const amp = k.bend * 0.25 * span;
    const phase = 2 * Math.PI * (u + k.offset);
    py = amp * Math.sin(phase);
    const dydx = amp * (2 * Math.PI / span) * Math.cos(phase);
    rot = Math.atan(dydx) * RAD2DEG;
  }

  return { x: px - baseX, y: py, rotate: rot };
}
