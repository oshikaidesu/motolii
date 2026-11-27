// Timecode Counter: live SMPTE timecode / frame counter via sourceText()
// --select@mode:Mode:timecode frames seconds
// --track@offset:Offset (s):-3600 3600 0

function pad(n, w) {
  return String(Math.floor(Math.abs(n))).padStart(w, '0');
}

function sourceText(t, k, value) {
  const fps = Math.max(1, Math.round(k.fps || 60));
  const sec = Math.max(0, (k.time !== undefined ? k.time : t) + (k.offset || 0));
  if (k.mode === 'frames') return 'F ' + pad(Math.floor(sec * fps), 5);
  if (k.mode === 'seconds') return sec.toFixed(2) + 's';
  const totalFrames = Math.floor(sec * fps);
  const f = totalFrames % fps;
  const s = Math.floor(sec) % 60;
  const m = Math.floor(sec / 60) % 60;
  const h = Math.floor(sec / 3600);
  return pad(h, 2) + ':' + pad(m, 2) + ':' + pad(s, 2) + ':' + pad(f, 2);
}
