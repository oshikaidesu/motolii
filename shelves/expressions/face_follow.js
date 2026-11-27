// Face Follow: tracks detected face/landmark on another layer via Vision.framework
// --track@target:Target Layer:1 100 1
// --select@part:Anchor:face nose leftEye rightEye mouth
// --track@offset_y:Offset Y:-2 2 0

function each(i, n, t, k) {
  const src = layer(Math.round(k.target || 1));
  if (!src.exists) return {};
  const det = src.detect('face', k.time);
  let nx = 0.5, ny = 0.5, found = false;
  if (k.part && k.part !== 'face') {
    const pt = det.points.find((p) => p.name === k.part);
    if (pt) { nx = pt.x; ny = pt.y; found = true; }
  }
  if (!found && det.boxes.length > 0) {
    const b = det.boxes[0];
    nx = b.cx; ny = b.cy; found = true;
  }
  if (!found) return { opacity: 0 };
  const world = src.toWorld([nx * det.width, ny * det.height, 0], k.time);
  if (Number.isNaN(world[0])) return {};
  return {
    x: world[0],
    y: world[1] + (k.offset_y || 0),
    z: world[2],
    opacity: 1,
  };
}
