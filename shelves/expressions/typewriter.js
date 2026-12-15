// Typewriter: Ariiol-style grapheme & ruby-safe typing expression with blinking cursor and optional typo retype.
// --track@cps:Chars / Sec,1,60,14,0.5
// --track@delay:Start Delay (s),0,10,0,0.05
// --track@cursor:Cursor (0:Off 1:| 2:Block 3:_),0,3,1,1
// --track@blink:Blink Hz,0,8,2,0.25
// --track@typo:Typo Retype,0,1,0,1

function _isKanji(cp) {
  return (cp >= 0x4e00 && cp <= 0x9fff) ||
         (cp >= 0x3400 && cp <= 0x4dbf) ||
         (cp >= 0xf900 && cp <= 0xfaff) ||
         cp === 0x3005 || cp === 0x3006;
}

function _isRegionalIndicator(cp) {
  return cp >= 0x1f1e6 && cp <= 0x1f1ff;
}

function _isExtending(cp) {
  return (cp >= 0xfe00 && cp <= 0xfe0f) ||
         (cp >= 0x0300 && cp <= 0x036f) ||
         (cp >= 0x1f3fb && cp <= 0x1f3ff) ||
         cp === 0x20e3 ||
         cp === 0x3099 || cp === 0x309a;
}

function _tokenizeTyping(str) {
  const s = String(str || '');
  const tokens = [];
  let i = 0;
  while (i < s.length) {
    // 1. Explicit inline ruby `｜base《ruby》` or `|base《ruby》` without crossing newlines or nested markers.
    if (s[i] === '｜' || s[i] === '|') {
      const open = s.indexOf('《', i + 1);
      const close = open >= 0 ? s.indexOf('》', open + 1) : -1;
      if (open > i + 1 && close > open) {
        const base = s.slice(i + 1, open);
        const ruby = s.slice(open + 1, close);
        if (!/[\r\n|｜《》]/.test(base) && !/[\r\n《》]/.test(ruby)) {
          tokens.push(s.slice(i, close + 1));
          i = close + 1;
          continue;
        }
      }
    }
    // 2. Implicit kanji ruby `漢字《かんじ》` (matches engine/community/css/text_flow.rs).
    if (_isKanji(s.codePointAt(i))) {
      let k = i;
      while (k < s.length && _isKanji(s.codePointAt(k))) {
        k += s.codePointAt(k) > 0xffff ? 2 : 1;
      }
      if (k < s.length && s[k] === '《') {
        const close = s.indexOf('》', k + 1);
        if (close > k + 1 && !/[\r\n《》]/.test(s.slice(k + 1, close))) {
          tokens.push(s.slice(i, close + 1));
          i = close + 1;
          continue;
        }
      }
    }
    // 3. Grapheme cluster (surrogate pairs, regional indicator flag pairs, ZWJ, skin tones, keycap, NFD kana marks).
    const cp = s.codePointAt(i);
    let step = cp > 0xffff ? 2 : 1;
    if (_isRegionalIndicator(cp) && i + step < s.length && _isRegionalIndicator(s.codePointAt(i + step))) {
      step += s.codePointAt(i + step) > 0xffff ? 2 : 1;
    }
    while (i + step < s.length) {
      const next = s.codePointAt(i + step);
      if (next === 0x200d) {
        step += 1;
        if (i + step < s.length) {
          step += s.codePointAt(i + step) > 0xffff ? 2 : 1;
        }
      } else if (_isExtending(next)) {
        step += next > 0xffff ? 2 : 1;
      } else {
        break;
      }
    }
    tokens.push(s.slice(i, i + step));
    i += step;
  }
  return tokens;
}

function sourceText(t, k, value) {
  const tokens = _tokenizeTyping(value);
  const cps = Math.max(0.5, Number(k.cps || 14));
  const delay = Math.max(0, Number(k.delay || 0));
  const elapsed = t - delay;

  const cursorMode = Math.round(Number(k.cursor ?? 1));
  const cursors = ['', '|', '▌', '_'];
  const blinkHz = Math.max(0, Number(k.blink ?? 2));
  const blinkOn = blinkHz <= 0 || Math.floor(Math.max(0, t) * blinkHz * 2) % 2 === 0;
  const cursorChar = cursorMode > 0 && cursorMode < cursors.length && blinkOn ? cursors[cursorMode] : '';

  if (elapsed < 0) return '';
  if (tokens.length === 0) return cursorChar;

  const rawStep = Math.floor(elapsed * cps);
  const useTypo = Number(k.typo || 0) >= 0.5 && tokens.length >= 4;
  if (useTypo) {
    const pivot = Math.floor(tokens.length * 0.55);
    // At pivot+1 type one wrong glyph, at pivot+2 backspace it, at pivot+3 resume token[pivot].
    if (rawStep === pivot + 1) {
      const wrong = /[A-Za-z]/.test(tokens[pivot]) ? 'x' : '・';
      return tokens.slice(0, pivot).join('') + wrong + cursorChar;
    }
    if (rawStep === pivot + 2) {
      return tokens.slice(0, pivot).join('') + cursorChar;
    }
    const adj = rawStep > pivot + 2 ? rawStep - 2 : rawStep;
    const shown = Math.min(tokens.length, Math.max(0, adj));
    return tokens.slice(0, shown).join('') + cursorChar;
  }

  const shown = Math.min(tokens.length, Math.max(0, rawStep));
  return tokens.slice(0, shown).join('') + cursorChar;
}
