// Defs indexing (<use>, <linearGradient>, <radialGradient>), CSS @keyframes
// parsing, SMIL <animate>/<animateTransform> compilation, and shape pivot bounds
// for svg_to_motolii_ops.dart.
part of 'svg_to_motolii_ops.dart';

class _SvgGradient {
  const _SvgGradient({
    required this.isRadial,
    required this.rampString,
    required this.angleDeg,
    required this.spread,
  });

  final bool isRadial;
  final String rampString;
  final double angleDeg;
  final String spread;
}

class _CssKeyframeStop {
  const _CssKeyframeStop({required this.fraction, required this.decls});

  final double fraction;
  final Map<String, String> decls;
}

class _SvgDefs {
  const _SvgDefs({
    required this.nodesById,
    required this.gradients,
    required this.clipPaths,
    required this.masks,
    required this.cssRules,
    required this.keyframes,
  });

  final Map<String, _XmlNode> nodesById;
  final Map<String, _SvgGradient> gradients;
  final Map<String, _XmlNode> clipPaths;
  final Map<String, _XmlNode> masks;
  final Map<String, Map<String, String>> cssRules;
  final Map<String, List<_CssKeyframeStop>> keyframes;
}

_SvgDefs _buildSvgDefs(_XmlNode root) {
  final nodesById = <String, _XmlNode>{};
  final rawGrads = <String, _XmlNode>{};
  final clipPaths = <String, _XmlNode>{};
  final masks = <String, _XmlNode>{};
  final cssRules = <String, Map<String, String>>{};
  final keyframes = <String, List<_CssKeyframeStop>>{};

  void walk(_XmlNode n) {
    final id = n.attrs['id']?.trim() ?? '';
    if (id.isNotEmpty) {
      nodesById[id] = n;
      if (n.tag == 'lineargradient' || n.tag == 'radialgradient') {
        rawGrads[id] = n;
      } else if (n.tag == 'clippath') {
        clipPaths[id] = n;
      } else if (n.tag == 'mask') {
        masks[id] = n;
      }
    }
    if (n.tag == 'style') {
      _parseCssBlockInto(n.allText(), cssRules, keyframes);
    }
    for (final c in n.children) {
      walk(c);
    }
  }

  walk(root);

  final gradients = <String, _SvgGradient>{};
  for (final id in rawGrads.keys) {
    final built = _resolveGradient(id, rawGrads, <String>{});
    if (built != null) gradients[id] = built;
  }

  return _SvgDefs(
    nodesById: nodesById,
    gradients: gradients,
    clipPaths: clipPaths,
    masks: masks,
    cssRules: cssRules,
    keyframes: keyframes,
  );
}

_SvgGradient? _resolveGradient(
  String id,
  Map<String, _XmlNode> rawGrads,
  Set<String> seen,
) {
  if (!seen.add(id)) return null;
  final node = rawGrads[id];
  if (node == null) return null;

  // Follow SVG gradient href/xlink:href template inheritance.
  _XmlNode? baseNode;
  final ref = _refIdOf(node);
  if (ref.isNotEmpty && rawGrads.containsKey(ref) && !seen.contains(ref)) {
    baseNode = rawGrads[ref];
  }

  final stops = <_XmlNode>[
    for (final c in node.children)
      if (c.tag == 'stop') c,
  ];
  final effectiveStops = stops.isNotEmpty
      ? stops
      : [
          if (baseNode != null)
            for (final c in baseNode.children)
              if (c.tag == 'stop') c,
        ];
  if (effectiveStops.length < 2) return null;

  final tokens = <String>[];
  for (var i = 0; i < effectiveStops.length; i++) {
    final st = effectiveStops[i];
    final inline = _parseInlineStyle(st.attrs['style']);
    final rawCol = (inline['stop-color'] ?? st.attrs['stop-color'] ?? '#000000')
        .trim();
    final hex = _toSixHex(rawCol);
    if (hex == null) continue;
    final opRaw = inline['stop-opacity'] ?? st.attrs['stop-opacity'];
    final op = (double.tryParse(opRaw?.trim() ?? '') ?? 1.0).clamp(0.0, 1.0);
    final off = _parseFraction(
      st.attrs['offset'],
      fallback: i / (effectiveStops.length - 1),
    );
    final alphaHex = op < 0.996
        ? (op * 255.0).round().clamp(0, 255).toRadixString(16).padLeft(2, '0')
        : '';
    tokens.add('$hex$alphaHex@${_r3(off)}');
  }
  if (tokens.length < 2) return null;

  final isRadial = node.tag == 'radialgradient';
  String attr(String k) => (node.attrs[k] ?? baseNode?.attrs[k] ?? '').trim();

  var angleDeg =
      90.0; // SVG linearGradient default: x1=0 y1=0 -> x2=100% y2=0 (L->R)
  if (!isRadial) {
    final x1 = _parseGradCoord(attr('x1'), 0.0);
    final y1 = _parseGradCoord(attr('y1'), 0.0);
    final x2 = _parseGradCoord(attr('x2'), 1.0);
    final y2 = _parseGradCoord(attr('y2'), 0.0);
    var vx = x2 - x1;
    var vy = y2 - y1;
    final gt = attr('gradienttransform');
    if (gt.isNotEmpty) {
      final gm = _parseTransform(gt);
      final nvx = gm.a * vx + gm.c * vy;
      final nvy = gm.b * vx + gm.d * vy;
      vx = nvx;
      vy = nvy;
    }
    if (vx.abs() > 1e-5 || vy.abs() > 1e-5) {
      // Motolii ramp_of uses dx=sin(a), dy=cos(a): 0=top->bottom, 90=left->right.
      angleDeg = math.atan2(vx, vy) * 180.0 / math.pi;
    }
  }

  final rawSpread = attr('spreadmethod').toLowerCase();
  final spread = rawSpread == 'reflect' || rawSpread == 'repeat'
      ? rawSpread
      : 'pad';

  return _SvgGradient(
    isRadial: isRadial,
    rampString: tokens.join(' '),
    angleDeg: angleDeg,
    spread: spread,
  );
}

double _parseGradCoord(String raw, double fallback) {
  if (raw.isEmpty) return fallback;
  if (raw.endsWith('%')) {
    final v = double.tryParse(raw.substring(0, raw.length - 1).trim());
    return v == null ? fallback : v / 100.0;
  }
  return double.tryParse(raw) ?? fallback;
}

double _parseFraction(String? raw, {required double fallback}) {
  if (raw == null || raw.trim().isEmpty) return fallback.clamp(0.0, 1.0);
  final t = raw.trim();
  if (t.endsWith('%')) {
    final v = double.tryParse(t.substring(0, t.length - 1).trim());
    return v == null ? fallback.clamp(0.0, 1.0) : (v / 100.0).clamp(0.0, 1.0);
  }
  return (double.tryParse(t) ?? fallback).clamp(0.0, 1.0);
}

String _refIdOf(_XmlNode node) {
  final raw = (node.attrs['href'] ?? node.attrs['xlink:href'] ?? '').trim();
  if (raw.startsWith('#')) return raw.substring(1).trim();
  return '';
}

String? _extractUrlRefId(String value) {
  final m = RegExp(
    r'''url\(\s*['"]?#([^'"\)\s]+)['"]?\s*\)''',
    caseSensitive: false,
  ).firstMatch(value);
  return m?.group(1)?.trim();
}

// ── CSS Block & @keyframes Parser ────────────────────────────────────────────

void _parseCssBlockInto(
  String rawCss,
  Map<String, Map<String, String>> cssRules,
  Map<String, List<_CssKeyframeStop>> keyframes,
) {
  final css = rawCss.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
  var i = 0;
  final n = css.length;
  while (i < n) {
    final open = css.indexOf('{', i);
    if (open < 0) break;
    final header = css.substring(i, open).trim();
    var depth = 1;
    var j = open + 1;
    while (j < n && depth > 0) {
      if (css[j] == '{') {
        depth++;
      } else if (css[j] == '}') {
        depth--;
      }
      j++;
    }
    final body = css.substring(open + 1, j - 1);
    i = j;

    final kfMatch = RegExp(
      r'^@(?:-\w+-)?keyframes\s+([a-zA-Z0-9_-]+)',
      caseSensitive: false,
    ).firstMatch(header);
    if (kfMatch != null) {
      final name = kfMatch.group(1)!.trim();
      final stops = <_CssKeyframeStop>[];
      for (final sm in RegExp(r'([^{}]+)\{([^{}]+)\}').allMatches(body)) {
        final decls = _parseInlineStyle(sm.group(2));
        if (decls.isEmpty) continue;
        for (final rawKey in sm.group(1)!.split(',')) {
          final k = rawKey.trim().toLowerCase();
          double? frac;
          if (k == 'from') {
            frac = 0.0;
          } else if (k == 'to') {
            frac = 1.0;
          } else if (k.endsWith('%')) {
            final pct = double.tryParse(k.substring(0, k.length - 1).trim());
            if (pct != null) frac = (pct / 100.0).clamp(0.0, 1.0);
          }
          if (frac != null) {
            stops.add(_CssKeyframeStop(fraction: frac, decls: decls));
          }
        }
      }
      if (stops.isNotEmpty) {
        stops.sort((a, b) => a.fraction.compareTo(b.fraction));
        keyframes[name] = stops;
      }
      continue;
    }

    if (header.startsWith('@')) continue;
    final decls = _parseInlineStyle(body);
    if (decls.isEmpty) continue;
    for (final sel in header.split(',')) {
      final key = sel.trim();
      if (key.isNotEmpty) cssRules[key] = {...?cssRules[key], ...decls};
    }
  }
}

// ── CSS + SMIL Animation Compilation -> Native Motolii Keyframes ─────────────

class _ParsedCssAnim {
  const _ParsedCssAnim({
    required this.name,
    required this.duration,
    required this.delay,
    required this.ease,
    required this.iterations,
    required this.alternate,
    required this.reverse,
  });

  final String name;
  final double duration;
  final double delay;
  final String ease;
  final int iterations;
  final bool alternate;
  final bool reverse;
}

double? _parseCssTime(String? raw) {
  if (raw == null) return null;
  final t = raw.trim().toLowerCase();
  if (t.isEmpty) return null;
  if (t.endsWith('ms')) {
    final v = double.tryParse(t.substring(0, t.length - 2).trim());
    return v == null ? null : v / 1000.0;
  }
  if (t.endsWith('s')) {
    return double.tryParse(t.substring(0, t.length - 1).trim());
  }
  return double.tryParse(t);
}

String _cssEaseToMotolii(String? raw) {
  final t = (raw ?? '').trim().toLowerCase();
  if (t.isEmpty || t == 'ease') return 'Bezier 0.25 0.1 0.25 1';
  if (t == 'linear') return 'Linear';
  if (t == 'ease-in') return 'Bezier 0.42 0 1 1';
  if (t == 'ease-out') return 'Bezier 0 0 0.58 1';
  if (t == 'ease-in-out') return 'Bezier 0.42 0 0.58 1';
  final cb = RegExp(r'cubic-bezier\(([^)]+)\)').firstMatch(t);
  if (cb != null) {
    final nums = _parseNumList(cb.group(1)!);
    if (nums.length >= 4) {
      return 'Bezier ${nums[0]} ${nums[1]} ${nums[2]} ${nums[3]}';
    }
  }
  return 'Bezier 0.25 0.1 0.25 1';
}

List<_ParsedCssAnim> _extractCssAnimations(
  _XmlNode node,
  Map<String, Map<String, String>> cssRules,
) {
  final merged = _mergedCssDecls(node, cssRules);
  final out = <_ParsedCssAnim>[];

  final shorthand = merged['animation']?.trim() ?? '';
  if (shorthand.isNotEmpty && shorthand.toLowerCase() != 'none') {
    for (final part in _splitTopLevelCommas(shorthand)) {
      final parsed = _parseCssAnimationShorthand(part);
      if (parsed != null) out.add(parsed);
    }
  }
  if (out.isEmpty) {
    final name = merged['animation-name']?.trim() ?? '';
    if (name.isNotEmpty && name.toLowerCase() != 'none') {
      final dur = _parseCssTime(merged['animation-duration']) ?? 1.0;
      final delay = _parseCssTime(merged['animation-delay']) ?? 0.0;
      final ease = _cssEaseToMotolii(merged['animation-timing-function']);
      final dir = (merged['animation-direction'] ?? '').toLowerCase();
      final iterRaw = (merged['animation-iteration-count'] ?? '1')
          .trim()
          .toLowerCase();
      final alternate = dir.contains('alternate');
      final reverse = dir == 'reverse' || dir == 'alternate-reverse';
      final iters = iterRaw == 'infinite'
          ? (alternate ? 2 : 1)
          : (int.tryParse(iterRaw) ?? 1).clamp(1, 6);
      if (dur > 0) {
        out.add(
          _ParsedCssAnim(
            name: name,
            duration: dur,
            delay: math.max(0.0, delay),
            ease: ease,
            iterations: iters,
            alternate: alternate,
            reverse: reverse,
          ),
        );
      }
    }
  }
  return out;
}

_ParsedCssAnim? _parseCssAnimationShorthand(String spec) {
  final tokens = _tokenizeCssValue(spec);
  if (tokens.isEmpty) return null;

  double? duration;
  double delay = 0.0;
  var ease = 'Bezier 0.25 0.1 0.25 1';
  var iterations = 1;
  var alternate = false;
  var reverse = false;
  String? name;

  const keywords = {
    'none',
    'forwards',
    'backwards',
    'both',
    'running',
    'paused',
    'normal',
  };

  for (final rawTok in tokens) {
    final tok = rawTok.trim();
    final low = tok.toLowerCase();
    if (low.isEmpty || keywords.contains(low)) continue;
    if (low == 'linear' ||
        low == 'ease' ||
        low == 'ease-in' ||
        low == 'ease-out' ||
        low == 'ease-in-out' ||
        low.startsWith('cubic-bezier(')) {
      ease = _cssEaseToMotolii(tok);
      continue;
    }
    if (low == 'infinite') {
      iterations = -1;
      continue;
    }
    if (low == 'alternate' || low == 'alternate-reverse') {
      alternate = true;
      if (low == 'alternate-reverse') reverse = true;
      continue;
    }
    if (low == 'reverse') {
      reverse = true;
      continue;
    }
    if (RegExp(r'^[-+]?(?:\d+\.?\d*|\.\d+)m?s$').hasMatch(low)) {
      final sec = _parseCssTime(low);
      if (sec != null) {
        if (duration == null) {
          duration = sec;
        } else {
          delay = math.max(0.0, sec);
        }
        continue;
      }
    }
    final asInt = int.tryParse(low);
    if (asInt != null && asInt > 0) {
      iterations = asInt.clamp(1, 6);
      continue;
    }
    name ??= tok;
  }

  if (name == null || duration == null || duration <= 0) return null;
  final resolvedIters = iterations < 0 ? (alternate ? 2 : 1) : iterations;
  return _ParsedCssAnim(
    name: name,
    duration: duration,
    delay: delay,
    ease: ease,
    iterations: resolvedIters,
    alternate: alternate,
    reverse: reverse,
  );
}

List<String> _splitTopLevelCommas(String raw) {
  final out = <String>[];
  var depth = 0;
  var start = 0;
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (ch == '(') {
      depth++;
    } else if (ch == ')') {
      depth = math.max(0, depth - 1);
    } else if (ch == ',' && depth == 0) {
      out.add(raw.substring(start, i).trim());
      start = i + 1;
    }
  }
  final tail = raw.substring(start).trim();
  if (tail.isNotEmpty) out.add(tail);
  return out;
}

List<String> _tokenizeCssValue(String raw) {
  final out = <String>[];
  var depth = 0;
  var start = -1;
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (ch == '(') {
      if (start < 0) start = i;
      depth++;
    } else if (ch == ')') {
      depth = math.max(0, depth - 1);
    } else if (_isSpace(raw.codeUnitAt(i)) && depth == 0) {
      if (start >= 0) {
        out.add(raw.substring(start, i));
        start = -1;
      }
    } else if (start < 0) {
      start = i;
    }
  }
  if (start >= 0) out.add(raw.substring(start));
  return out;
}

Map<String, String> _mergedCssDecls(
  _XmlNode node,
  Map<String, Map<String, String>> cssRules,
) {
  final merged = <String, String>{};
  if (cssRules.containsKey(node.tag)) merged.addAll(cssRules[node.tag]!);
  final clsAttr = node.attrs['class']?.trim() ?? '';
  if (clsAttr.isNotEmpty) {
    for (final c in clsAttr.split(RegExp(r'\s+'))) {
      final hit = cssRules['.$c'];
      if (hit != null) merged.addAll(hit);
    }
  }
  final id = node.attrs['id']?.trim() ?? '';
  if (id.isNotEmpty && cssRules.containsKey('#$id')) {
    merged.addAll(cssRules['#$id']!);
  }
  for (final e in node.attrs.entries) {
    if (e.key != 'style' && e.key != 'class') merged[e.key] = e.value;
  }
  merged.addAll(_parseInlineStyle(node.attrs['style']));
  return merged;
}

bool _nodeHasTransformAnimation(_XmlNode node, _SvgDefs defs) {
  for (final attr in const ['data-slide-x', 'data-slide-y']) {
    if ((node.attrs[attr]?.trim() ?? '').isNotEmpty) return true;
  }
  for (final c in node.children) {
    if (c.tag == 'animatetransform') return true;
  }
  for (final anim in _extractCssAnimations(node, defs.cssRules)) {
    final stops = defs.keyframes[anim.name];
    if (stops == null) continue;
    if (stops.any((s) => s.decls.containsKey('transform'))) return true;
  }
  return false;
}

List<PanelKeySpec> _compileNodeAnimations(
  _XmlNode node, {
  required _SvgDefs defs,
  required _SvgStyle style,
  required double baseOpacity,
  required double baseX,
  required double baseY,
  required double baseRotDeg,
  required double baseScaleX,
  required double baseScaleY,
  required double fitScale,
  required double matScale,
}) {
  final keys = _parseDataKeys(
    node,
    baseOpacity: baseOpacity,
    baseX: baseX,
    baseY: baseY,
    fitScale: fitScale,
  );

  // 1. CSS @keyframes animations
  for (final anim in _extractCssAnimations(node, defs.cssRules)) {
    final stops = defs.keyframes[anim.name];
    if (stops == null || stops.isEmpty) continue;
    final dashLen = style.strokeDash > 0 ? style.strokeDash : 100.0;
    for (var cycle = 0; cycle < anim.iterations; cycle++) {
      final isRev =
          (anim.reverse && cycle.isEven) || (anim.alternate && cycle.isOdd);
      final ordered = isRev ? stops.reversed.toList() : stops;
      for (var si = 0; si < ordered.length; si++) {
        final stop = ordered[si];
        final localFrac = isRev ? (1.0 - stop.fraction) : stop.fraction;
        final at = _r3(anim.delay + (cycle + localFrac) * anim.duration);
        final ease = (si + 1 < ordered.length || cycle + 1 < anim.iterations)
            ? anim.ease
            : '';

        final opStr = stop.decls['opacity'];
        if (opStr != null) {
          final v = double.tryParse(opStr.trim());
          if (v != null) {
            keys.add(
              PanelKeySpec(
                name: 'opacity',
                at: at,
                value: _r3((v * baseOpacity).clamp(0.0, 1.0)),
                ease: ease,
              ),
            );
          }
        }

        final dashOff = stop.decls['stroke-dashoffset'];
        if (dashOff != null) {
          final v = _parseSvgLength(dashOff, dashLen);
          if (v != null) {
            final trimVal = (v.abs() / math.max(dashLen, 1.0)).clamp(0.0, 1.0);
            keys.add(
              PanelKeySpec(
                name: 'trim',
                at: at,
                value: _r3(trimVal),
                ease: ease,
              ),
            );
          }
        }

        final tf = stop.decls['transform'];
        if (tf != null && tf.trim().isNotEmpty) {
          _appendCssTransformKeys(
            tf,
            at: at,
            ease: ease,
            baseX: baseX,
            baseY: baseY,
            baseRotDeg: baseRotDeg,
            baseScaleX: baseScaleX,
            baseScaleY: baseScaleY,
            fitScale: fitScale,
            matScale: matScale,
            out: keys,
          );
        }
      }
    }
  }

  // 2. SMIL <animate> and <animateTransform> child elements
  for (final c in node.children) {
    if (c.tag == 'animate') {
      _appendSmilAnimateKeys(
        c,
        style: style,
        baseOpacity: baseOpacity,
        out: keys,
      );
    } else if (c.tag == 'animatetransform') {
      _appendSmilTransformKeys(
        c,
        baseX: baseX,
        baseY: baseY,
        baseRotDeg: baseRotDeg,
        baseScaleX: baseScaleX,
        baseScaleY: baseScaleY,
        fitScale: fitScale,
        matScale: matScale,
        out: keys,
      );
    }
  }

  return keys;
}

void _appendCssTransformKeys(
  String rawTransform, {
  required double at,
  required String ease,
  required double baseX,
  required double baseY,
  required double baseRotDeg,
  required double baseScaleX,
  required double baseScaleY,
  required double fitScale,
  required double matScale,
  required List<PanelKeySpec> out,
}) {
  final re = RegExp(r'([a-zA-Z]+)\s*\(([^)]*)\)');
  for (final m in re.allMatches(rawTransform)) {
    final fn = m.group(1)!.toLowerCase();
    final nums = _parseNumList(m.group(2)!);
    if (nums.isEmpty) continue;
    switch (fn) {
      case 'translate':
        final dx = nums[0] * matScale * fitScale;
        final dy = (nums.length > 1 ? nums[1] : 0.0) * matScale * fitScale;
        out.add(
          PanelKeySpec(name: 'x', at: at, value: _r3(baseX + dx), ease: ease),
        );
        out.add(
          PanelKeySpec(name: 'y', at: at, value: _r3(baseY - dy), ease: ease),
        );
      case 'translatex':
        out.add(
          PanelKeySpec(
            name: 'x',
            at: at,
            value: _r3(baseX + nums[0] * matScale * fitScale),
            ease: ease,
          ),
        );
      case 'translatey':
        out.add(
          PanelKeySpec(
            name: 'y',
            at: at,
            value: _r3(baseY - nums[0] * matScale * fitScale),
            ease: ease,
          ),
        );
      case 'scale':
        final sx = nums[0];
        final sy = nums.length > 1 ? nums[1] : sx;
        out.add(
          PanelKeySpec(
            name: 'scale_x',
            at: at,
            value: _r3(baseScaleX * sx),
            ease: ease,
          ),
        );
        out.add(
          PanelKeySpec(
            name: 'scale_y',
            at: at,
            value: _r3(baseScaleY * sy),
            ease: ease,
          ),
        );
      case 'scalex':
        out.add(
          PanelKeySpec(
            name: 'scale_x',
            at: at,
            value: _r3(baseScaleX * nums[0]),
            ease: ease,
          ),
        );
      case 'scaley':
        out.add(
          PanelKeySpec(
            name: 'scale_y',
            at: at,
            value: _r3(baseScaleY * nums[0]),
            ease: ease,
          ),
        );
      case 'rotate':
        // SVG positive rotate is clockwise; Motolii rotate is counter-clockwise.
        out.add(
          PanelKeySpec(
            name: 'rotate',
            at: at,
            value: _r3(baseRotDeg - nums[0]),
            ease: ease,
          ),
        );
    }
  }
}

void _appendSmilAnimateKeys(
  _XmlNode anim, {
  required _SvgStyle style,
  required double baseOpacity,
  required List<PanelKeySpec> out,
}) {
  final attr = (anim.attrs['attributename'] ?? '').trim().toLowerCase();
  final dur = _parseCssTime(anim.attrs['dur']);
  if (dur == null || dur <= 0) return;
  final begin = math.max(0.0, _parseCssTime(anim.attrs['begin']) ?? 0.0);
  final samples = _smilValueSamples(anim, begin: begin, dur: dur);
  if (samples.length < 2) return;
  const ease = 'Bezier 0.25 0.1 0.25 1';

  if (attr == 'opacity' || attr == 'fill-opacity' || attr == 'stroke-opacity') {
    for (var i = 0; i < samples.length; i++) {
      final v = double.tryParse(samples[i].$2.trim());
      if (v == null) continue;
      out.add(
        PanelKeySpec(
          name: 'opacity',
          at: _r3(samples[i].$1),
          value: _r3((v * baseOpacity).clamp(0.0, 1.0)),
          ease: i + 1 < samples.length ? ease : '',
        ),
      );
    }
  } else if (attr == 'stroke-dashoffset') {
    final nums = [
      for (final s in samples)
        _parseSvgLength(s.$2, style.strokeDash > 0 ? style.strokeDash : 100.0),
    ];
    final maxAbs = nums
        .whereType<double>()
        .map((v) => v.abs())
        .fold(style.strokeDash, math.max);
    final denom = maxAbs > 1e-4 ? maxAbs : 100.0;
    for (var i = 0; i < samples.length; i++) {
      final v = nums[i];
      if (v == null) continue;
      out.add(
        PanelKeySpec(
          name: 'trim',
          at: _r3(samples[i].$1),
          value: _r3((v.abs() / denom).clamp(0.0, 1.0)),
          ease: i + 1 < samples.length ? ease : '',
        ),
      );
    }
  }
}

void _appendSmilTransformKeys(
  _XmlNode anim, {
  required double baseX,
  required double baseY,
  required double baseRotDeg,
  required double baseScaleX,
  required double baseScaleY,
  required double fitScale,
  required double matScale,
  required List<PanelKeySpec> out,
}) {
  final type = (anim.attrs['type'] ?? '').trim().toLowerCase();
  final dur = _parseCssTime(anim.attrs['dur']);
  if (dur == null || dur <= 0 || type.isEmpty) return;
  final begin = math.max(0.0, _parseCssTime(anim.attrs['begin']) ?? 0.0);
  final samples = _smilValueSamples(anim, begin: begin, dur: dur);
  if (samples.length < 2) return;
  const ease = 'Bezier 0.25 0.1 0.25 1';

  for (var i = 0; i < samples.length; i++) {
    final at = _r3(samples[i].$1);
    final kEase = i + 1 < samples.length ? ease : '';
    final nums = _parseNumList(samples[i].$2);
    if (nums.isEmpty) continue;
    switch (type) {
      case 'translate':
        final dx = nums[0] * matScale * fitScale;
        final dy = (nums.length > 1 ? nums[1] : 0.0) * matScale * fitScale;
        out.add(
          PanelKeySpec(name: 'x', at: at, value: _r3(baseX + dx), ease: kEase),
        );
        out.add(
          PanelKeySpec(name: 'y', at: at, value: _r3(baseY - dy), ease: kEase),
        );
      case 'scale':
        final sx = nums[0];
        final sy = nums.length > 1 ? nums[1] : sx;
        out.add(
          PanelKeySpec(
            name: 'scale_x',
            at: at,
            value: _r3(baseScaleX * sx),
            ease: kEase,
          ),
        );
        out.add(
          PanelKeySpec(
            name: 'scale_y',
            at: at,
            value: _r3(baseScaleY * sy),
            ease: kEase,
          ),
        );
      case 'rotate':
        out.add(
          PanelKeySpec(
            name: 'rotate',
            at: at,
            value: _r3(baseRotDeg - nums[0]),
            ease: kEase,
          ),
        );
    }
  }
}

List<(double, String)> _smilValueSamples(
  _XmlNode anim, {
  required double begin,
  required double dur,
}) {
  final valuesAttr = anim.attrs['values']?.trim() ?? '';
  final vals = valuesAttr.isNotEmpty
      ? valuesAttr
            .split(';')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList()
      : [
          if ((anim.attrs['from']?.trim() ?? '').isNotEmpty)
            anim.attrs['from']!.trim(),
          if ((anim.attrs['to']?.trim() ?? '').isNotEmpty)
            anim.attrs['to']!.trim(),
        ];
  if (vals.length < 2) return const [];

  final keyTimesRaw = anim.attrs['keytimes']?.trim() ?? '';
  final times = keyTimesRaw.isNotEmpty
      ? keyTimesRaw
            .split(';')
            .map((s) => double.tryParse(s.trim()))
            .whereType<double>()
            .toList()
      : <double>[];

  return [
    for (var i = 0; i < vals.length; i++)
      (
        begin +
            dur *
                (times.length == vals.length
                    ? times[i].clamp(0.0, 1.0)
                    : i / (vals.length - 1)),
        vals[i],
      ),
  ];
}

// ── Shape Bounds & Pivot Helper ──────────────────────────────────────────────

class _BoundsPathProxy extends PathProxy {
  _BoundsPathProxy(this.mat);

  final _Mat2D mat;
  double minX = double.infinity;
  double minY = double.infinity;
  double maxX = double.negativeInfinity;
  double maxY = double.negativeInfinity;

  bool get hasBounds => minX.isFinite && maxX.isFinite;

  void _add(double x, double y) {
    final (tx, ty) = mat.apply(x, y);
    if (tx < minX) minX = tx;
    if (ty < minY) minY = ty;
    if (tx > maxX) maxX = tx;
    if (ty > maxY) maxY = ty;
  }

  @override
  void moveTo(double x, double y) => _add(x, y);

  @override
  void lineTo(double x, double y) => _add(x, y);

  @override
  void cubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    _add(x1, y1);
    _add(x2, y2);
    _add(x3, y3);
  }

  @override
  void close() {}
}

(double, double)? _shapePivotSvg(
  String rawD,
  _XmlNode node,
  _Mat2D mat,
  Map<String, Map<String, String>> cssRules,
) {
  final bounds = _BoundsPathProxy(mat);
  try {
    writeSvgPathDataToPath(rawD, bounds);
  } catch (_) {
    return null;
  }
  if (!bounds.hasBounds) return null;

  final merged = _mergedCssDecls(node, cssRules);
  final origin = merged['transform-origin']?.trim().toLowerCase() ?? '';
  if (origin.isNotEmpty && origin != 'center' && origin != '50% 50%') {
    final toks = origin.split(RegExp(r'\s+'));
    final ox = _parseOriginCoord(toks[0], bounds.minX, bounds.maxX, mat);
    final oy = toks.length > 1
        ? _parseOriginCoord(toks[1], bounds.minY, bounds.maxY, mat)
        : (bounds.minY + bounds.maxY) * 0.5;
    if (ox != null && oy != null) return (ox, oy);
  }
  return ((bounds.minX + bounds.maxX) * 0.5, (bounds.minY + bounds.maxY) * 0.5);
}

double? _parseOriginCoord(String tok, double lo, double hi, _Mat2D mat) {
  if (tok == 'left' || tok == 'top') return lo;
  if (tok == 'right' || tok == 'bottom') return hi;
  if (tok == 'center') return (lo + hi) * 0.5;
  if (tok.endsWith('%')) {
    final pct = double.tryParse(tok.substring(0, tok.length - 1));
    return pct == null ? null : lo + (hi - lo) * (pct / 100.0);
  }
  final px = _parseSvgLength(tok, 16.0);
  return px;
}

// ── Named CSS Color & rgb() -> 6-hex Normalizer ──────────────────────────────

const _namedCssHex = <String, String>{
  'black': '000000',
  'white': 'ffffff',
  'red': 'ff0000',
  'green': '008000',
  'blue': '0000ff',
  'yellow': 'ffff00',
  'cyan': '00ffff',
  'aqua': '00ffff',
  'magenta': 'ff00ff',
  'fuchsia': 'ff00ff',
  'orange': 'ffa500',
  'purple': '800080',
  'pink': 'ffc0cb',
  'gray': '808080',
  'grey': '808080',
  'silver': 'c0c0c0',
  'navy': '000080',
  'teal': '008080',
  'lime': '00ff00',
  'maroon': '800000',
  'olive': '808000',
  'gold': 'ffd700',
  'coral': 'ff7f50',
  'indigo': '4b0082',
  'violet': 'ee82ee',
};

String? _toSixHex(String raw) {
  final t = raw.trim().toLowerCase();
  if (t.isEmpty || t == 'none' || t == 'transparent') return null;
  if (_namedCssHex.containsKey(t)) return _namedCssHex[t];
  if (t.startsWith('#')) {
    final h = t.substring(1);
    if (h.length == 3 && RegExp(r'^[0-9a-f]{3}$').hasMatch(h)) {
      return '${h[0]}${h[0]}${h[1]}${h[1]}${h[2]}${h[2]}';
    }
    if ((h.length == 6 || h.length == 8) &&
        RegExp(r'^[0-9a-f]+$').hasMatch(h)) {
      return h.substring(0, 6);
    }
  }
  final rgb = RegExp(r'^rgba?\(([^)]+)\)$').firstMatch(t);
  if (rgb != null) {
    final nums = _parseNumList(rgb.group(1)!);
    if (nums.length >= 3) {
      String ch(double v) =>
          v.round().clamp(0, 255).toRadixString(16).padLeft(2, '0');
      return '${ch(nums[0])}${ch(nums[1])}${ch(nums[2])}';
    }
  }
  if (t.length == 6 && RegExp(r'^[0-9a-f]{6}$').hasMatch(t)) return t;
  return null;
}

// ── <clipPath> & <mask> -> Motolii Native `group_mask` / `clip_matte` ────────

/// Extracts raw SVG path `d` for any geometric shape tag (or null).
String? _rawGeometryPath(_XmlNode node) {
  switch (node.tag) {
    case 'path':
      return node.attrs['d']?.trim();
    case 'rect':
      return _rectToSvgPath(node);
    case 'circle':
      return _circleToSvgPath(node);
    case 'ellipse':
      return _ellipseToSvgPath(node);
    case 'line':
      return _lineToSvgPath(node);
    case 'polyline':
      return _polyToSvgPath(node, close: false);
    case 'polygon':
      return _polyToSvgPath(node, close: true);
    default:
      return null;
  }
}

/// Compiles a `<clipPath>` (alpha matte) or `<mask>` (luma matte) definition
/// into a single top mask layer suitable for a Motolii `group_mask: "mask"` group.
PanelOp? _compileClipOrMaskLayer(
  _XmlNode defNode, {
  required bool isMask,
  required _SvgDefs defs,
  required _Mat2D ownerMat,
  required double cx,
  required double cy,
  required double fitScale,
  required double strokeScale,
  required List<String> warnings,
}) {
  final defMat = ownerMat.multiply(_parseTransform(defNode.attrs['transform']));
  final defId = defNode.attrs['id']?.trim() ?? (isMask ? 'Mask' : 'ClipPath');

  if (isMask) {
    // Preserve gradient/luma fills and animations on <mask> children.
    final baseStyle = _SvgStyle.initial().mergeNode(defNode, defs.cssRules);
    final maskChildren = <PanelOp>[];
    for (final c in defNode.children) {
      if (_skipTags.contains(c.tag)) continue;
      final compiled = _compileNode(
        c,
        defs: defs,
        parentStyle: baseStyle,
        parentMat: defMat,
        cx: cx,
        cy: cy,
        fitScale: fitScale,
        strokeScale: strokeScale,
        warnings: warnings,
        useDepth: 1,
      );
      if (compiled != null) maskChildren.add(compiled);
    }
    if (maskChildren.isEmpty) return null;
    // Prefer the first concrete shape layer (Motolii matte renders a single
    // top shape's mesh or gradient texture directly).
    PanelOp? pick;
    for (final m in maskChildren) {
      if (m.kind == 'shape') {
        pick = m;
        break;
      }
      if (m.op == 'group' && m.children.isNotEmpty) {
        final inner = m.children.where((c) => c.kind == 'shape').firstOrNull;
        if (inner != null) {
          pick = inner;
          break;
        }
      }
    }
    if (pick == null) return null;
    final defKeys = _compileNodeAnimations(
      defNode,
      defs: defs,
      style: baseStyle,
      baseOpacity: 1.0,
      baseX: pick.setMap['x'] ?? 0.0,
      baseY: pick.setMap['y'] ?? 0.0,
      baseRotDeg: pick.setMap['rotate'] ?? 0.0,
      baseScaleX: pick.setMap['scale_x'] ?? 1.0,
      baseScaleY: pick.setMap['scale_y'] ?? 1.0,
      fitScale: fitScale,
      matScale: defMat.scaleAvg,
    );
    return PanelOp(
      op: pick.op,
      kind: pick.kind,
      file: pick.file,
      name: '$defId Mask',
      setMap: pick.setMap,
      sayMap: {...pick.sayMap, 'name': '$defId Mask'},
      keys: [...pick.keys, ...defKeys],
    );
  }

  // <clipPath>: combine all child geometric shapes (including <use>) into one
  // crisp solid-white compound path layer so multi-shape clips work seamlessly.
  final combinedParts = <String>[];
  _XmlNode? primaryChild;
  _Mat2D primaryMat = defMat;

  void collect(_XmlNode n, _Mat2D m, int depth) {
    if (depth > 6) return;
    final nm = m.multiply(_parseTransform(n.attrs['transform']));
    if (n.tag == 'use') {
      final ref = defs.nodesById[_refIdOf(n)];
      if (ref != null) {
        final ux = _numAttr(n, 'x') ?? 0.0;
        final uy = _numAttr(n, 'y') ?? 0.0;
        final um = (ux != 0.0 || uy != 0.0)
            ? nm.multiply(_Mat2D(1, 0, 0, 1, ux, uy))
            : nm;
        collect(ref, um, depth + 1);
      }
      return;
    }
    if (n.tag == 'g') {
      for (final c in n.children) {
        if (!_skipTags.contains(c.tag)) collect(c, nm, depth + 1);
      }
      return;
    }
    final raw = _rawGeometryPath(n);
    if (raw == null || raw.isEmpty) return;
    primaryChild ??= n;
    if (identical(primaryChild, n)) primaryMat = nm;
    final dStr = _transformSvgPath(
      raw,
      mat: nm,
      cx: cx,
      cy: cy,
      fitScale: fitScale,
    );
    if (dStr.isNotEmpty) combinedParts.add(dStr);
  }

  for (final c in defNode.children) {
    if (!_skipTags.contains(c.tag)) collect(c, defMat, 0);
  }
  if (combinedParts.isEmpty) return null;

  // If the <clipPath> (or its single child) animates transform, pivot-center it.
  final animNode = _nodeHasTransformAnimation(defNode, defs)
      ? defNode
      : (combinedParts.length == 1 &&
                primaryChild != null &&
                _nodeHasTransformAnimation(primaryChild!, defs)
            ? primaryChild!
            : null);
  var pathData = combinedParts.join(' ');
  var baseX = 0.0;
  var baseY = 0.0;
  if (animNode != null && combinedParts.length == 1 && primaryChild != null) {
    final raw = _rawGeometryPath(primaryChild!);
    if (raw != null) {
      final piv = _shapePivotSvg(raw, animNode, primaryMat, defs.cssRules);
      if (piv != null) {
        baseX = (piv.$1 - cx) * fitScale;
        baseY = (cy - piv.$2) * fitScale;
        final centered = _transformSvgPath(
          raw,
          mat: primaryMat,
          cx: piv.$1,
          cy: piv.$2,
          fitScale: fitScale,
        );
        if (centered.isNotEmpty) pathData = centered;
      }
    }
  }

  final style = _SvgStyle.initial().mergeNode(defNode, defs.cssRules);
  final keys = <PanelKeySpec>[
    ..._compileNodeAnimations(
      defNode,
      defs: defs,
      style: style,
      baseOpacity: 1.0,
      baseX: baseX,
      baseY: baseY,
      baseRotDeg: 0.0,
      baseScaleX: 1.0,
      baseScaleY: 1.0,
      fitScale: fitScale,
      matScale: defMat.scaleAvg,
    ),
    if (primaryChild != null && combinedParts.length == 1)
      ..._compileNodeAnimations(
        primaryChild!,
        defs: defs,
        style: style,
        baseOpacity: 1.0,
        baseX: baseX,
        baseY: baseY,
        baseRotDeg: 0.0,
        baseScaleX: 1.0,
        baseScaleY: 1.0,
        fitScale: fitScale,
        matScale: primaryMat.scaleAvg,
      ),
  ];

  return PanelOp(
    op: 'add',
    kind: 'shape',
    file: 'path',
    name: '$defId Clip',
    setMap: {
      if (baseX.abs() > 1e-4) 'x': _r3(baseX),
      if (baseY.abs() > 1e-4) 'y': _r3(baseY),
    },
    sayMap: {
      'name': '$defId Clip',
      'space': '2d',
      'path': pathData,
      'fill': 'ffffff',
    },
    keys: keys,
  );
}

/// Applies `clip-path="url(#id)"` or `mask="url(#id)"` on [node] to [built]
/// using Motolii's native `group_mask: "mask"` (and `clip_matte: "luma"` for
/// `<mask>`).
PanelOp _wrapWithClipOrMask(
  _XmlNode node,
  PanelOp built, {
  required _SvgDefs defs,
  required _Mat2D ownerMat,
  required double cx,
  required double cy,
  required double fitScale,
  required double strokeScale,
  required List<String> warnings,
}) {
  final merged = _mergedCssDecls(node, defs.cssRules);
  final maskId = _extractUrlRefId(merged['mask'] ?? '');
  final clipId = _extractUrlRefId(merged['clip-path'] ?? '');
  final isMask = maskId != null && defs.masks.containsKey(maskId);
  final defNode = isMask
      ? defs.masks[maskId]
      : (clipId != null ? defs.clipPaths[clipId] : null);
  if (defNode == null) return built;

  final maskLayer = _compileClipOrMaskLayer(
    defNode,
    isMask: isMask,
    defs: defs,
    ownerMat: ownerMat,
    cx: cx,
    cy: cy,
    fitScale: fitScale,
    strokeScale: strokeScale,
    warnings: warnings,
  );
  if (maskLayer == null) return built;

  final extraSay = <String, String>{
    'group_mask': 'mask',
    if (isMask) 'clip_matte': 'luma',
  };

  // If `built` is already a group without its own mask, attach the mask layer
  // at the top of that group so child animations slide cleanly through it.
  if (built.op == 'group' && !built.sayMap.containsKey('group_mask')) {
    return PanelOp(
      op: 'group',
      name: built.name,
      setMap: built.setMap,
      sayMap: {...built.sayMap, ...extraSay},
      keys: built.keys,
      place: built.place,
      behindLayer: built.behindLayer,
      aboveLayer: built.aboveLayer,
      raiseBy: built.raiseBy,
      children: [...built.children, maskLayer],
    );
  }

  final wrapName = '${built.name} ${isMask ? 'Mask' : 'Clip'}';
  return PanelOp(
    op: 'group',
    name: wrapName,
    setMap: const {},
    sayMap: {'name': wrapName, 'space': '2d', ...extraSay},
    place: built.place,
    behindLayer: built.behindLayer,
    aboveLayer: built.aboveLayer,
    raiseBy: built.raiseBy,
    children: [built, maskLayer],
  );
}
