// Impact Lyric: manga/PV-style per-letter reveal inspired by frame-by-frame comic typography.
// Supports Stamp (1-2f oversized punch -> crisp snap landing), Slide (glide-in), and Flash (rapid fill),
// with optional Kanji emphasis, BPM beat-snapping, stepped frame rate, and vertical/horizontal axes.
const knobs = {
  mode: { value: "Stamp", options: ["Stamp", "Slide", "Flash"] },
  start_delay: { value: 0.0, min: 0, max: 10, step: 0.01 },
  delay: { value: 0.08, min: 0.005, max: 0.5, step: 0.005 },
  impact_sec: { value: 0.06, min: 0.01, max: 0.6, step: 0.005 },
  punch_scale: { value: 1.75, min: 0.2, max: 4.0, step: 0.05 },
  snap: { value: 0.85, min: 0, max: 1, step: 0.05 },
  Rhythm: folder({
    rhythm: { value: "Even", options: ["Even", "KanjiHold", "Accel", "BeatSnap"] },
    beat_div: { value: 4, min: 1, max: 16, step: 1 },
    kanji_hold: { value: 0.04, min: 0, max: 0.3, step: 0.005 },
    kanji_punch: { value: 1.15, min: 0.5, max: 2.5, step: 0.05 },
    step_fps: { value: 24, min: 0, max: 60, step: 1 },
  }, { collapsed: true }),
  Motion: folder({
    direction: { value: "Horizontal", options: ["Horizontal", "Vertical", "None"] },
    slide: { value: 0.25, min: -4, max: 4, step: 0.05 },
    rotate_punch: { value: 0, min: -45, max: 45, step: 1 },
    shake: { value: 0.0, min: 0, max: 0.5, step: 0.01 },
    drift: { value: 0.0, min: -0.5, max: 0.5, step: 0.01 },
    out: false,
  }, { collapsed: true }),
};

function _charClass(ch) {
  if (!ch) return "other";
  var cp = ch.codePointAt(0);
  if ((cp >= 0x4E00 && cp <= 0x9FFF) || (cp >= 0x3400 && cp <= 0x4DBF) || cp === 0x3005) return "kanji";
  if (ch === "!" || ch === "！" || ch === "ッ" || ch === "っ" || ch === "『" || ch === "』") return "accent";
  if (cp >= 0x3040 && cp <= 0x309F) return "hiragana";
  if (cp >= 0x30A0 && cp <= 0x30FF) return "katakana";
  return "other";
}

function _hash(seed, idx) {
  var h = Math.sin(seed * 127.1 + idx * 311.7) * 43758.5453;
  return h - Math.floor(h);
}

function _letterOnset(idx, n, chars, k) {
  var t0 = Math.max(0, k.start_delay);
  var baseStep = Math.max(0.001, k.delay);
  if (k.rhythm === "BeatSnap" && k.bpm > 0) {
    var div = Math.max(1, Math.round(k.beat_div));
    var grid = 60.0 / (k.bpm * div);
    return t0 + Math.round((idx * baseStep) / grid) * grid;
  }
  if (k.rhythm === "Accel" && n > 1) {
    var acc = 0;
    for (var j = 0; j < idx; j++) {
      var u = j / Math.max(1, n - 1);
      acc += baseStep * (1.4 - 0.8 * u);
    }
    return t0 + acc;
  }
  if (k.rhythm === "KanjiHold") {
    var sum = 0;
    for (var j = 0; j < idx; j++) {
      var clsPrev = _charClass(j < chars.length ? chars[j] : "");
      var hold = (clsPrev === "kanji" || clsPrev === "accent") ? k.kanji_hold : 0;
      sum += baseStep + hold;
    }
    return t0 + sum;
  }
  return t0 + idx * baseStep;
}

function each(i, n, t, k) {
  var chars = typeof k.text === "string" ? Array.from(k.text.replace(/[\r\n]/g, "")) : [];
  var ch = i < chars.length ? chars[i] : "";
  var cls = _charClass(ch);
  var isStrong = cls === "kanji" || cls === "accent";

  var clock = k.step_fps > 0 ? Math.floor(t * k.step_fps + 1e-6) / k.step_fps : t;
  var onset = _letterOnset(i, n, chars, k);
  var local = clock - onset;

  if (local < -1e-6) {
    return { x: 0, y: 0, size: 1, rotate: 0, opacity: 0 };
  }

  var dur = Math.max(0.01, k.impact_sec);
  var u = Math.min(1, Math.max(0, local / dur));

  // Optional out fade near end of layer.
  var outAlpha = 1;
  if (k.out) {
    var totalDur = k.duration > 0 ? k.duration : 4;
    var outStart = Math.max(onset + dur, totalDur - dur - Math.max(0, n - 1 - i) * k.delay * 0.5);
    if (clock > outStart) {
      outAlpha = Math.max(0, 1 - (clock - outStart) / dur);
    }
  }

  // Sharpness blends smooth ExpoOut (snap=0) into a 1-frame comic stamp hold->snap (snap=1).
  var expo = u >= 1 ? 1 : 1 - Math.pow(2, -10 * u);
  var stepped = u < 0.55 ? 0 : 1;
  var snapMix = Math.max(0, Math.min(1, k.snap));
  var settle = expo * (1 - snapMix) + stepped * snapMix;
  var active = 1 - settle;

  var punchTarget = k.mode === "Flash" ? 1.0
    : k.mode === "Slide" ? (1 + (k.punch_scale - 1) * 0.25)
    : k.punch_scale;
  if (isStrong) {
    punchTarget = 1 + (punchTarget - 1) * k.kanji_punch;
  }

  var sz = 1 + (punchTarget - 1) * active;
  var op = k.mode === "Stamp"
    ? (u < 0.1 ? Math.min(1, 0.75 + u * 2.5) : 1)
    : Math.min(1, u * (k.mode === "Flash" ? 4.0 : 2.2));
  op = Math.max(0, Math.min(1, op)) * outAlpha;

  var slideAmt = k.mode === "Slide" ? k.slide
    : k.mode === "Stamp" ? k.slide * 0.35
    : 0;
  var dx = 0, dy = 0;
  if (k.direction === "Horizontal") {
    dx = slideAmt * active;
  } else if (k.direction === "Vertical") {
    dy = slideAmt * active;
  }

  if (k.shake > 0 && active > 1e-4) {
    var sx = (_hash(13 + Math.floor(clock * 60), i) - 0.5) * 2;
    var sy = (_hash(29 + Math.floor(clock * 60), i) - 0.5) * 2;
    dx += sx * k.shake * active;
    dy += sy * k.shake * active;
  }

  if (k.drift !== 0 && local > 0) {
    var driftOff = k.drift * Math.min(local, 2.0);
    if (k.direction === "Vertical") dy -= driftOff;
    else dx += driftOff;
  }

  var rot = k.rotate_punch * active * (i % 2 === 0 ? 1 : -1);

  return { x: dx, y: dy, size: sz, rotate: rot, opacity: op };
}
