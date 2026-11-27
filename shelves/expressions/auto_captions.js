// Auto Captions expression: uses macOS Speech.framework to display spoken words
// from the first video or sound layer in real time.
// --track@window:Words Shown,1,12,4,1
function sourceText(t, k, value) {
  const src = stage.layers.find((l) => l.kind === 'video' || l.kind === 'sound');
  if (!src) return value;
  const words = src.transcribe();
  if (!words.length) return value;
  let active = -1;
  for (let i = 0; i < words.length; i++) {
    if (t >= words[i].start && t <= words[i].end + 0.35) active = i;
  }
  if (active < 0) return '';
  const from = Math.max(0, active - Math.max(1, Math.round(k.window)) + 1);
  return words.slice(from, active + 1).map((w) => w.text).join(' ');
}
