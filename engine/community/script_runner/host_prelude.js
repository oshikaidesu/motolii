// Concise, typed host API over project_reads.cpp natives (see shelves/motolii-host.d.ts).
// Keeps expression code idiomatic JS rather than raw C-style bridge calls.
(function (g) {
  function hostK() {
    return g.__hostK || {};
  }
  function now(t) {
    if (t !== undefined) return t;
    if (typeof g.__hostT === 'number') return g.__hostT;
    const k = hostK();
    return typeof k.time === 'number' ? k.time : 0;
  }
  function resolveId(ref) {
    if (ref === undefined || ref === null) {
      const k = hostK();
      return typeof k.id === 'number' ? k.id : 0;
    }
    if (typeof ref === 'number') return ref | 0;
    if (typeof ref === 'string') return g.layerNamed ? g.layerNamed(ref) : 0;
    if (typeof ref === 'object' && typeof ref.id === 'number') return ref.id | 0;
    return 0;
  }

  function makeLayer(id, fixedT, copyIdx, explicitZero) {
    const exists = explicitZero ? id === 0 : id > 0;
    const tOf = (t) => (t !== undefined ? t : fixedT !== undefined ? fixedT : now());
    const num = (prop, fallback, t) => {
      if (!exists || !g.layerValue) return fallback;
      const v = g.layerValue(id, prop, tOf(t), fallback, copyIdx);
      return Number.isNaN(v) ? fallback : v;
    };
    const word = (prop) => (exists && g.layerWord ? g.layerWord(id, prop) : '');
    const handle = {
      id,
      exists,
      at(t) { return makeLayer(id, t, copyIdx, explicitZero); },
      copy(i) { return makeLayer(id, fixedT, i | 0, explicitZero); },
      get(prop, fallback, t) { return num(prop, fallback === undefined ? 0 : fallback, t); },
      word(prop) { return word(prop); },
      keys(prop) { return exists && g.layerKeys ? g.layerKeys(id, prop) : []; },
      fx(effectName, paramName, fallback, t) {
        const fb = fallback === undefined ? 0 : fallback;
        if (!exists || !g.layerEffect) return fb;
        const v = g.layerEffect(id, String(effectName), String(paramName), tOf(t));
        return Number.isNaN(v) ? fb : v;
      },
      toWorld(point, t) {
        return exists && g.toWorld ? g.toWorld(id, point, tOf(t)) : [NaN, NaN, NaN];
      },
      fromWorld(point, t) {
        return exists && g.fromWorld ? g.fromWorld(id, point, tOf(t)) : [NaN, NaN];
      },
      sample(point, radius, postEffect, t) {
        if (!exists || !g.sampleImage) return [0, 0, 0, 0];
        return g.sampleImage(
          id,
          point,
          radius === undefined ? [0.5, 0.5] : radius,
          postEffect === undefined ? true : postEffect,
          tOf(t)
        );
      },
      sampleImage(point, radius, postEffect, t) {
        return handle.sample(point, radius, postEffect, t);
      },
      detect(task, t) {
        if (!exists || !g.layerDetect)
          return { width: 0, height: 0, points: [], boxes: [] };
        return g.layerDetect(id, task === undefined ? 'face' : String(task), tOf(t));
      },
      pathPoints(count, offset, t, copy) {
        if (!exists || !g.layerPathSample) return [];
        return g.layerPathSample(
          id,
          count === undefined ? 32 : count | 0,
          offset === undefined ? 0 : Number(offset),
          tOf(t),
          copy === undefined ? -1 : copy | 0
        );
      },
      pointOnPath(u, t, copy) {
        if (!exists || !g.layerPathSample) return [0, 0, 0];
        const pts = g.layerPathSample(id, 1, Number(u || 0), tOf(t), copy === undefined ? -1 : copy | 0);
        return pts.length ? [pts[0].x, pts[0].y, pts[0].z] : [0, 0, 0];
      },
      tangentOnPath(u, t, copy) {
        if (!exists || !g.layerPathSample) return [1, 0];
        const pts = g.layerPathSample(id, 1, Number(u || 0), tOf(t), copy === undefined ? -1 : copy | 0);
        return pts.length ? [Math.cos(pts[0].angle), Math.sin(pts[0].angle)] : [1, 0];
      },
      distanceToPath(point, t, copy) {
        if (!exists || !g.layerPathDistance) return { distance: NaN, inside: false };
        return g.layerPathDistance(id, point || [0, 0], tOf(t), copy === undefined ? -1 : copy | 0);
      },
      gltfNodes() {
        return exists && g.layerGltfNodes ? g.layerGltfNodes(id) : [];
      },
      track(t, refTime) {
        if (!exists || !g.layerTrack)
          return { dx: 0, dy: 0, scale: 1, rotation: 0, confidence: 0, matches: 0 };
        return g.layerTrack(id, tOf(t), refTime === undefined ? 0 : Number(refTime));
      },
      traceContours(threshold, epsilon, t) {
        if (!exists || !g.layerTraceContours)
          return { contours: [], blobs: [], svgPath: '' };
        const res = g.layerTraceContours(
          id,
          threshold === undefined ? 0.5 : Number(threshold),
          epsilon === undefined ? 0.005 : Number(epsilon),
          tOf(t)
        );
        const contours = (res && res.contours) ? res.contours : [];
        const blobs = [];
        for (let i = 0; i < contours.length; i++) {
          const poly = contours[i];
          if (!poly || poly.length < 3) continue;
          let minX = 1e9, minY = 1e9, maxX = -1e9, maxY = -1e9;
          let area2 = 0, cxNum = 0, cyNum = 0;
          for (let k = 0; k < poly.length; k++) {
            const p0 = poly[k], p1 = poly[(k + 1) % poly.length];
            const x0 = p0[0], y0 = p0[1], x1 = p1[0], y1 = p1[1];
            if (x0 < minX) minX = x0; if (x0 > maxX) maxX = x0;
            if (y0 < minY) minY = y0; if (y0 > maxY) maxY = y0;
            const cross = x0 * y1 - x1 * y0;
            area2 += cross;
            cxNum += (x0 + x1) * cross;
            cyNum += (y0 + y1) * cross;
          }
          const area = Math.abs(area2) * 0.5;
          const cx = Math.abs(area2) > 1e-8 ? cxNum / (3 * area2) : (minX + maxX) * 0.5;
          const cy = Math.abs(area2) > 1e-8 ? cyNum / (3 * area2) : (minY + maxY) * 0.5;
          blobs.push({ id: i + 1, x: minX, y: minY, w: maxX - minX, h: maxY - minY, cx, cy, area });
        }
        return { contours, blobs, svgPath: (res && res.svgPath) || '' };
      },
      motionFlow(cols, rows, t) {
        if (!exists || !g.layerMotionFlow) return [];
        return g.layerMotionFlow(
          id,
          cols === undefined ? 8 : cols | 0,
          rows === undefined ? 6 : rows | 0,
          tOf(t)
        );
      },
      transcribe(locale) {
        if (!exists || !g.layerTranscribe) return [];
        return g.layerTranscribe(id, locale === undefined ? '' : String(locale));
      },
      lipSync(t) {
        if (!exists || !g.layerLipSync)
          return { open: 0, a: 0, i: 0, u: 0, e: 0, o: 0, energy: 0 };
        return g.layerLipSync(id, tOf(t));
      },
      data(file, row, t) {
        if (!exists || !g.layerData)
          return { rows: [], headers: [], row: null, index: 0, count: 0, file: '' };
        return g.layerData(
          id,
          file === undefined || file === null ? '' : String(file),
          row === undefined || row === null ? -1 : row | 0,
          tOf(t)
        );
      },
      get name() { return word('name'); },
      get kind() { return word('kind'); },
      get text() { return word('text'); },
      get textStyles() { return word('text_styles'); },
      get index() {
        if (!exists || !g.layers) return 0;
        return g.layers().indexOf(id) + 1;
      },
      get parent() {
        const pid = num('parent', 0, 0) | 0;
        return pid > 0 ? makeLayer(pid, fixedT, -1, false) : null;
      },
      get children() {
        if (!exists || !g.layerChildren) return [];
        return g.layerChildren(id).map((cid) => makeLayer(cid, fixedT, -1, false));
      },
      get start() { return num('start', 0, 0); },
      get duration() { return num('duration', -1, 0); },
      get x() { return num('x', 0); },
      get y() { return num('y', 0); },
      get z() { return num('z', 0); },
      get pos() { return [num('x', 0), num('y', 0), num('z', 0)]; },
      get size() { return num('size', 1); },
      get scaleX() { return num('scale_x', 1); },
      get scaleY() { return num('scale_y', 1); },
      get scaleZ() { return num('scale_z', 1); },
      get scale() { return [num('scale_x', 1), num('scale_y', 1), num('scale_z', 1)]; },
      get anchor() { return [num('anchor_x', 0), num('anchor_y', 0), num('anchor_z', 0)]; },
      get rotate() { return num('rotate', 0); },
      get rotateX() { return num('rotate_x', 0); },
      get rotateY() { return num('rotate_y', 0); },
      get vx() { return num('vx', 0); },
      get vy() { return num('vy', 0); },
      get vz() { return num('vz', 0); },
      get vel() { return [num('vx', 0), num('vy', 0), num('vz', 0)]; },
      get speed() { return num('speed', 0); },
      get omega() { return num('omega', 0); },
      get impact() { return num('impact', 0); },
      get contactX() { return num('contact_x', 0); },
      get contactY() { return num('contact_y', 0); },
      get opacity() { return num('opacity', 1); },
      get bounds() {
        return exists && g.layerBounds ? g.layerBounds(id, tOf()) : null;
      },
    };
    return handle;
  }

  function layer(ref, t) {
    const explicitZero = ref === 0;
    const id = resolveId(ref);
    return makeLayer(id, t, -1, explicitZero);
  }

  function makeAudio(id, fixedT) {
    const tOf = (t) => (t !== undefined ? t : fixedT !== undefined ? fixedT : now());
    const readBands = (t) =>
      g.audioBands ? g.audioBands(id, tOf(t)) : [0, 0, 0, 0, 0];
    return {
      at(t) { return makeAudio(id, t); },
      bands(t) {
        const b = readBands(t);
        return { bass: b[0], lowMid: b[1], highMid: b[2], treble: b[3], rms: b[4] };
      },
      get bass() { return readBands()[0]; },
      get lowMid() { return readBands()[1]; },
      get highMid() { return readBands()[2]; },
      get treble() { return readBands()[3]; },
      get rms() { return readBands()[4]; },
      spectrum(out, t) {
        const buf = out || new Uint8Array(128);
        const at = tOf(t);
        if (buf instanceof Float32Array) {
          if (g.getFloatFrequencyData) g.getFloatFrequencyData(id, buf, at);
        } else if (g.getByteFrequencyData) {
          g.getByteFrequencyData(id, buf, at);
        }
        return buf;
      },
      wave(out, t) {
        const buf = out || new Float32Array(1024);
        if (g.getFloatTimeDomainData) g.getFloatTimeDomainData(id, buf, tOf(t));
        return buf;
      },
      waveLeft(out, t) {
        const buf = out || new Float32Array(1024);
        if (g.audioChannel) g.audioChannel(id, 1, buf, tOf(t));
        return buf;
      },
      waveRight(out, t) {
        const buf = out || new Float32Array(1024);
        if (g.audioChannel) g.audioChannel(id, 2, buf, tOf(t));
        return buf;
      },
      lipSync(t) {
        if (!g.layerLipSync)
          return { open: 0, a: 0, i: 0, u: 0, e: 0, o: 0, energy: 0 };
        return g.layerLipSync(id, tOf(t));
      },
    };
  }

  function audio(ref, t) {
    const id = ref === undefined || ref === null ? 0 : resolveId(ref);
    return makeAudio(id, t);
  }
  const masterAudio = makeAudio(0, undefined);
  for (const prop of ['bass', 'lowMid', 'highMid', 'treble', 'rms']) {
    Object.defineProperty(audio, prop, {
      get() { return masterAudio[prop]; },
      enumerable: true,
    });
  }
  audio.bands = (t) => masterAudio.bands(t);
  audio.spectrum = (out, t) => masterAudio.spectrum(out, t);
  audio.wave = (out, t) => masterAudio.wave(out, t);
  audio.waveLeft = (out, t) => masterAudio.waveLeft(out, t);
  audio.waveRight = (out, t) => masterAudio.waveRight(out, t);
  audio.lipSync = (t) => masterAudio.lipSync(t);
  audio.at = (t) => makeAudio(0, t);

  function readMidi(source, channel, t) {
    const k = hostK();
    const cur = typeof k.id === 'number' ? k.id : 0;
    const src =
      source === undefined || source === null
        ? ''
        : typeof source === 'number'
        ? String(source | 0)
        : String(source);
    const ch = channel === undefined || channel === null ? -1 : channel | 0;
    const raw = g.midiInfo
      ? g.midiInfo(cur, src, ch, now(t))
      : { vel: 0, pitch: 0, gate: 0, bpm: 120, bend: 0, notes: [], ccMap: {} };
    raw.cc = (num) => (raw.ccMap && raw.ccMap[num | 0] !== undefined ? raw.ccMap[num | 0] : 0);
    return raw;
  }
  function midi(source, channel, t) {
    return readMidi(source, channel, t);
  }
  for (const prop of ['vel', 'pitch', 'gate', 'bpm', 'bend', 'notes']) {
    Object.defineProperty(midi, prop, {
      get() { return readMidi('', -1)[prop]; },
      enumerable: true,
    });
  }
  midi.cc = (num, t) => readMidi('', -1, t).cc(num);
  midi.live = (channel) => {
    const ch = channel === undefined || channel === null ? -1 : channel | 0;
    const raw = g.midiLive
      ? g.midiLive(ch)
      : { vel: 0, velocity: 0, pitch: 0, gate: 0, bend: 0, notes: [], ccMap: {} };
    raw.cc = (num) => (raw.ccMap && raw.ccMap[num | 0] !== undefined ? raw.ccMap[num | 0] : 0);
    return raw;
  };

  const osc = {
    get(address, fallback) {
      const fb = fallback === undefined ? 0 : Number(fallback);
      return g.oscGet ? g.oscGet(String(address || ''), fb) : fb;
    },
    vec(address) {
      return g.oscVec ? g.oscVec(String(address || '')) : [];
    },
    text(address) {
      return g.oscText ? g.oscText(String(address || '')) : '';
    },
    keys() {
      return g.oscKeys ? g.oscKeys() : [];
    },
    get port() {
      return g.oscPort ? g.oscPort() : 9000;
    },
  };

  const stage = {
    get time() { return now(); },
    get fps() {
      const k = hostK();
      if (typeof k.fps === 'number' && k.fps > 0) return k.fps;
      const v = g.layerValue ? g.layerValue(0, 'frame_rate', 0, 60, -1) : 60;
      return !Number.isNaN(v) && v > 0 ? v : 60;
    },
    get frame() { return now() * stage.fps; },
    get width() { return hostK().wide || 1920; },
    get height() { return hostK().high || 1080; },
    get duration() { return hostK().round || 0; },
    get px() { return hostK().px || 1; },
    get bpm() {
      const k = hostK();
      if (typeof k.bpm === 'number') return k.bpm;
      const v = g.layerValue ? g.layerValue(0, 'bpm', now(), 0, -1) : 0;
      return Number.isNaN(v) ? 0 : v;
    },
    get bpmFrom() {
      const k = hostK();
      if (typeof k.bpm_from === 'number') return k.bpm_from;
      const v = g.layerValue ? g.layerValue(0, 'bpm_from', 0, 0, -1) : 0;
      return Number.isNaN(v) ? 0 : v;
    },
    get beat() {
      const bpm = stage.bpm;
      return bpm > 0 ? (now() - stage.bpmFrom) * bpm / 60 : 0;
    },
    get layers() {
      return g.layers ? g.layers().map((id) => makeLayer(id, undefined, -1, false)) : [];
    },
    get self() { return layer(); },
    get params() { return g.params || {}; },
    camera(t) {
      return g.cameraInfo
        ? g.cameraInfo(now(t))
        : { eye: [0, 0, 6], look: [0, 0, 0], up: [0, 1, 0], fov: 30, distance: 1, id: 0 };
    },
    toScreen(point, t) {
      return g.toScreen ? g.toScreen(point, now(t)) : [NaN, NaN];
    },
    get(prop, fallback, t) {
      const fb = fallback === undefined ? 0 : fallback;
      if (!g.layerValue) return fb;
      const v = g.layerValue(0, prop, now(t), fb, -1);
      return Number.isNaN(v) ? fb : v;
    },
    word(prop) { return g.layerWord ? g.layerWord(0, prop) : ''; },
    data(file, row, t) {
      if (!g.layerData)
        return { rows: [], headers: [], row: null, index: 0, count: 0, file: '' };
      return g.layerData(
        0,
        file === undefined || file === null ? '' : String(file),
        row === undefined || row === null ? -1 : row | 0,
        now(t)
      );
    },
  };

  function escapeRegexSlashes(src) {
    let out = '';
    for (let i = 0; i < src.length; i++) {
      const ch = src[i];
      if (ch === '\\' && i + 1 < src.length) {
        out += '\\' + src[i + 1];
        i++;
      } else if (ch === '/') {
        out += '\\/';
      } else {
        out += ch;
      }
    }
    return out;
  }

  function formatCssNum(n) {
    if (!Number.isFinite(n)) return '';
    const r = Math.round(n * 1000) / 1000;
    return String(r);
  }

  function styleRule(target, props) {
    if (target === null || target === undefined || props === null || props === undefined) {
      return '';
    }
    let prefix = '';
    if (target instanceof RegExp) {
      const flags = String(target.flags || '').replace(/[^imsu]/g, '');
      prefix = '@/' + escapeRegexSlashes(target.source) + '/' + flags;
    } else if (Array.isArray(target) && target.length >= 2) {
      const start = Math.max(0, Math.floor(Number(target[0]) || 0));
      const count = Math.max(0, Math.floor(Number(target[1]) || 0));
      if (count <= 0) return '';
      prefix = start + ' ' + count;
    } else if (typeof target === 'string') {
      const t = target.trim();
      if (!t) return '';
      if (t.startsWith('@')) {
        prefix = t;
      } else if (t.startsWith('/')) {
        prefix = '@' + t;
      } else if (/^\d+\s+\d+$/.test(t)) {
        prefix = t;
      } else {
        prefix = '@' + t;
      }
    } else {
      return '';
    }

    if (typeof props === 'string') {
      const decl = props.trim();
      return decl ? prefix + ' ' + decl : '';
    }
    if (typeof props !== 'object') return '';

    const decls = [];
    for (const rawKey of Object.keys(props)) {
      const v = props[rawKey];
      if (v === null || v === undefined || (typeof v === 'number' && !Number.isFinite(v))) {
        continue;
      }
      let cssKey = rawKey;
      let cssVal = '';
      if (rawKey === 'size') {
        cssKey = 'font-size';
        cssVal = typeof v === 'number' ? formatCssNum(v) + '%' : String(v).trim();
      } else if (rawKey === 'color') {
        cssKey = 'color';
        const s = String(v).trim();
        cssVal = /^[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$/.test(s) ? '#' + s : s;
      } else if (rawKey === 'font') {
        cssKey = 'font-family';
        const s = String(v).trim();
        cssVal = !s ? '' : (s.startsWith("'") || s.startsWith('"') || s.includes(',') ? s : "'" + s + "'");
      } else if (rawKey === 'tracking') {
        cssKey = 'letter-spacing';
        cssVal = typeof v === 'number' ? formatCssNum(v) + 'em' : String(v).trim();
      } else if (rawKey === 'baseline') {
        cssKey = 'baseline-shift';
        cssVal = typeof v === 'number' ? formatCssNum(v) + 'em' : String(v).trim();
      } else {
        cssVal = typeof v === 'number' ? formatCssNum(v) : String(v).trim();
      }
      if (cssKey && cssVal) decls.push(cssKey + ': ' + cssVal);
    }
    return decls.length ? prefix + ' ' + decls.join('; ') : '';
  }

  function formatTextStyles(out) {
    if (out === null || out === undefined) return '';
    if (typeof out === 'string') return out;
    if (Array.isArray(out)) {
      const lines = [];
      for (let i = 0; i < out.length; i++) {
        const line = formatTextStyles(out[i]);
        if (line) lines.push(line);
      }
      return lines.join('\n');
    }
    if (typeof out === 'object') {
      if ('target' in out) {
        if ('props' in out || 'style' in out || 'styles' in out) {
          return styleRule(out.target, out.props ?? out.style ?? out.styles);
        }
        const rest = {};
        for (const k of Object.keys(out)) {
          if (k !== 'target') rest[k] = out[k];
        }
        return styleRule(out.target, rest);
      }
      const lines = [];
      for (const k of Object.keys(out)) {
        const line = styleRule(k, out[k]);
        if (line) lines.push(line);
      }
      return lines.join('\n');
    }
    return String(out);
  }

  g.layer = layer;
  g.stage = stage;
  g.audio = audio;
  g.midi = midi;
  g.osc = osc;
  g.styleRule = styleRule;
  g.__formatTextStyles = formatTextStyles;
})(globalThis);
