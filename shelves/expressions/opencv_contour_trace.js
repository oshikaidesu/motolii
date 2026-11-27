// OpenCV Contour Trace: traces live silhouette polygons from any image/video/shape via OpenCV findContours
// --picture@target:Source Layer
// --track@threshold:Threshold,0.05,0.95,0.45,0.02
// --track@detail:Simplify,0.001,0.05,0.008,0.001
// --track@pulse:Pulse Scale,0,0.6,0.2,0.01

function each(i, n, t, k) {
  const ref = k.target > 0
    ? layer(k.target)
    : stage.layers.find((l) => l.kind === 'image' || l.kind === 'video' || l.kind === 'shape');
  if (!ref || !ref.exists) return {};
  const traced = ref.traceContours(k.threshold, k.detail);
  const poly = traced.contours && traced.contours.length ? traced.contours[0] : null;
  if (!poly || poly.length < 2) return { opacity: 0 };
  const idx = Math.floor((i / Math.max(1, n)) * poly.length) % poly.length;
  const pt = poly[idx];
  const b = ref.bounds;
  const halfX = b ? b.halfX * ref.size * ref.scaleX : 1.0;
  const halfY = b ? b.halfY * ref.size * ref.scaleY : 1.0;
  const x = ref.x + (pt[0] * 2 - 1) * halfX;
  const y = ref.y + (1 - pt[1] * 2) * halfY;
  const pulse = 1 + Math.sin(t * 6 + i * 0.6) * k.pulse;
  return { x, y, size: pulse };
}
