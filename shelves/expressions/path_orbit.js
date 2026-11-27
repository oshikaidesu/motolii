// Path Orbit: distributes copies along any target shape or text layer's vector outline
// --picture@target:Path Layer
// --track@speed:Orbit Speed,-2,2,0.25,0.01
// --track@offset:Normal Offset,-1,1,0.0,0.01
// --check@align:Align to Tangent,1

function each(i, n, t, k) {
  const ref = k.target > 0 ? layer(k.target) : stage.layers.find((l) => l.kind === 'shape' || l.kind === 'text');
  if (!ref || !ref.exists) return {};
  const u = (i / Math.max(1, n) + t * k.speed) % 1;
  const pt = ref.pointOnPath(u < 0 ? u + 1 : u);
  const tan = ref.tangentOnPath(u < 0 ? u + 1 : u);
  const nx = -tan[1], ny = tan[0];
  const angle = k.align > 0.5 ? Math.atan2(tan[1], tan[0]) * 180 / Math.PI : 0;
  return {
    x: pt[0] + nx * k.offset,
    y: pt[1] + ny * k.offset,
    z: pt[2],
    rotate: angle,
  };
}
