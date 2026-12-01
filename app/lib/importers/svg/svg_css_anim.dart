// Compiles CSS @keyframes animations (steps, loops, negative-delay phase shift) into PanelKeySpecs.
part of 'svg_compiler.dart';

// ── CSS + SMIL Animation Compilation -> Native Motolii Keyframes + _loop ─────

class _ParsedCssAnim {
  const _ParsedCssAnim({
    required this.name,
    required this.duration,
    required this.delay,
    required this.ease,
    required this.infinite,
    required this.iterations,
    required this.alternate,
    required this.reverse,
  });

  final String name;
  final double duration;
  final double delay;
  final String ease;
  final bool infinite;
  final int iterations;
  final bool alternate;
  final bool reverse;
}

class _ScalarStop {
  const _ScalarStop({required this.t, required this.value, required this.ease});

  final double t;
  final double value;
  final String ease;
}

double? _parseCssTime(String? raw) {
  if (raw == null) return null;
  final t = raw.trim().toLowerCase();
  if (t.isEmpty) return null;
  double? parsed;
  if (t.endsWith('ms')) {
    final v = double.tryParse(t.substring(0, t.length - 2).trim());
    parsed = v == null ? null : v / 1000.0;
  } else if (t.endsWith('s')) {
    parsed = double.tryParse(t.substring(0, t.length - 1).trim());
  } else {
    parsed = double.tryParse(t);
  }
  return (parsed != null && parsed.isFinite) ? parsed : null;
}

String _cssEaseToMotolii(String? raw) {
  final t = (raw ?? '').trim().toLowerCase();
  if (t.isEmpty || t == 'ease') return 'Bezier 0.25 0.1 0.25 1';
  if (t == 'linear') return 'Linear';
  if (t == 'ease-in') return 'Bezier 0.42 0 1 1';
  if (t == 'ease-out') return 'Bezier 0 0 0.58 1';
  if (t == 'ease-in-out') return 'Bezier 0.42 0 0.58 1';
  if (t == 'step-start') return 'Steps 1 start';
  if (t == 'step-end') return 'Steps 1 end';
  final st = RegExp(r'steps\(\s*(\d+)(?:\s*,\s*([a-z-]+))?\s*\)').firstMatch(t);
  if (st != null) {
    final n = (int.tryParse(st.group(1)!) ?? 1).clamp(1, 60);
    final pos = st.group(2) ?? 'end';
    return 'Steps $n $pos';
  }
  final cb = RegExp(r'cubic-bezier\(([^)]+)\)').firstMatch(t);
  if (cb != null) {
    final nums = _parseNumList(cb.group(1)!);
    if (nums.length >= 4) {
      final x1 = nums[0].clamp(0.0, 1.0);
      final x2 = nums[2].clamp(0.0, 1.0);
      return 'Bezier $x1 ${nums[1]} $x2 ${nums[3]}';
    }
  }
  return 'Bezier 0.25 0.1 0.25 1';
}

/// Expands any `Steps N start|end` segments into discrete `Hold` stops so
/// ticking clock hands and stepped CSS animations play faithfully in Motolii.
List<_ScalarStop> _expandStepStops(List<_ScalarStop> stops) {
  if (!stops.any((s) => s.ease.startsWith('Steps '))) return stops;
  final out = <_ScalarStop>[];
  for (var i = 0; i < stops.length; i++) {
    final a = stops[i];
    if (i + 1 >= stops.length || !a.ease.startsWith('Steps ')) {
      out.add(a);
      continue;
    }
    final b = stops[i + 1];
    final parts = a.ease.split(' ');
    final n = (parts.length > 1 ? int.tryParse(parts[1]) : null) ?? 1;
    final jumpStart = parts.length > 2 && parts[2].contains('start');
    final span = b.t - a.t;
    final dv = b.value - a.value;
    if (n <= 1 || span <= 1e-6) {
      out.add(
        _ScalarStop(t: a.t, value: jumpStart ? b.value : a.value, ease: 'Hold'),
      );
      continue;
    }
    for (var s = 0; s < n; s++) {
      final fracT = s / n;
      final fracV = jumpStart ? (s + 1) / n : s / n;
      out.add(
        _ScalarStop(
          t: a.t + span * fracT,
          value: a.value + dv * fracV,
          ease: 'Hold',
        ),
      );
    }
  }
  return out;
}

double _evalMotoliiEase(String ease, double u) {
  final c = u.clamp(0.0, 1.0);
  if (ease.isEmpty || ease == 'Linear') return c;
  if (ease == 'Hold') return c >= 1.0 ? 1.0 : 0.0;
  if (ease.startsWith('Bezier ')) {
    final nums = _parseNumList(ease.substring(7));
    if (nums.length >= 4) {
      return _evalCubicBezier(nums[0], nums[1], nums[2], nums[3], c);
    }
  }
  return c;
}

double _evalCubicBezier(double x1, double y1, double x2, double y2, double x) {
  if (!x.isFinite || x <= 0.0) return 0.0;
  if (x >= 1.0) return 1.0;
  if (!x1.isFinite || !y1.isFinite || !x2.isFinite || !y2.isFinite) return x;
  return Cubic(x1.clamp(0.0, 1.0), y1, x2.clamp(0.0, 1.0), y2).transform(x);
}

List<_ParsedCssAnim> _extractCssAnimations(_XmlNode node, _SvgDefs defs) {
  final merged = _mergedCssDecls(node, defs);
  final out = <_ParsedCssAnim>[];

  final shorthand = merged['animation']?.trim() ?? '';
  if (shorthand.isNotEmpty && shorthand.toLowerCase() != 'none') {
    for (final part in _splitTopLevelCommas(shorthand)) {
      final parsed = _parseCssAnimationShorthand(part);
      if (parsed != null) out.add(parsed);
    }
  }
  if (out.isEmpty) {
    final nameList = merged['animation-name']?.trim() ?? '';
    if (nameList.isNotEmpty && nameList.toLowerCase() != 'none') {
      final names = _splitTopLevelCommas(nameList);
      List<String> nonEmpty(String? raw, String fallback) {
        final list = _splitTopLevelCommas(raw ?? fallback);
        return list.isEmpty ? [fallback] : list;
      }

      final durs = nonEmpty(merged['animation-duration'], '1s');
      final delays = nonEmpty(merged['animation-delay'], '0s');
      final eases = nonEmpty(merged['animation-timing-function'], 'ease');
      final dirs = nonEmpty(merged['animation-direction'], 'normal');
      final iters = nonEmpty(merged['animation-iteration-count'], '1');
      for (var i = 0; i < names.length; i++) {
        final name = names[i].trim();
        if (name.isEmpty || name.toLowerCase() == 'none') continue;
        final dur = _parseCssTime(durs[i % durs.length]) ?? 1.0;
        final delay = _parseCssTime(delays[i % delays.length]) ?? 0.0;
        final ease = _cssEaseToMotolii(eases[i % eases.length]);
        final dir = dirs[i % dirs.length].trim().toLowerCase();
        final iterRaw = iters[i % iters.length].trim().toLowerCase();
        final alternate = dir.contains('alternate');
        final reverse = dir == 'reverse' || dir == 'alternate-reverse';
        final infinite = iterRaw == 'infinite';
        final count = infinite ? 1 : (int.tryParse(iterRaw) ?? 1).clamp(1, 12);
        if (dur > 0) {
          out.add(
            _ParsedCssAnim(
              name: name,
              duration: dur,
              delay: delay,
              ease: ease,
              infinite: infinite,
              iterations: count,
              alternate: alternate,
              reverse: reverse,
            ),
          );
        }
      }
    }
  }
  // Apply separate longhand overrides (e.g. `animation: ...; animation-delay: -0.4s;`)
  final extraDelay = _parseCssTime(merged['animation-delay']);
  final extraDur = _parseCssTime(merged['animation-duration']);
  final extraIter = merged['animation-iteration-count']?.trim().toLowerCase();
  final extraDir = merged['animation-direction']?.trim().toLowerCase();
  final extraEase = merged['animation-timing-function']?.trim();
  if (shorthand.isNotEmpty &&
      out.isNotEmpty &&
      (extraDelay != null ||
          extraDur != null ||
          extraIter != null ||
          extraDir != null ||
          extraEase != null)) {
    return [
      for (final a in out)
        _ParsedCssAnim(
          name: a.name,
          duration: (extraDur != null && extraDur > 0) ? extraDur : a.duration,
          delay: extraDelay ?? a.delay,
          ease: extraEase != null ? _cssEaseToMotolii(extraEase) : a.ease,
          infinite: extraIter != null ? extraIter == 'infinite' : a.infinite,
          iterations: extraIter != null
              ? (extraIter == 'infinite'
                    ? 1
                    : (int.tryParse(extraIter) ?? a.iterations).clamp(1, 12))
              : a.iterations,
          alternate: extraDir != null
              ? extraDir.contains('alternate')
              : a.alternate,
          reverse: extraDir != null
              ? (extraDir == 'reverse' || extraDir == 'alternate-reverse')
              : a.reverse,
        ),
    ];
  }
  return out;
}

_ParsedCssAnim? _parseCssAnimationShorthand(String spec) {
  final tokens = _tokenizeCssValue(spec);
  if (tokens.isEmpty) return null;

  double? duration;
  var delay = 0.0;
  var ease = 'Bezier 0.25 0.1 0.25 1';
  var infinite = false;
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
        low == 'step-start' ||
        low == 'step-end' ||
        low.startsWith('cubic-bezier(') ||
        low.startsWith('steps(')) {
      ease = _cssEaseToMotolii(tok);
      continue;
    }
    if (low == 'infinite') {
      infinite = true;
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
          delay = sec;
        }
        continue;
      }
    }
    final asInt = int.tryParse(low);
    if (asInt != null && asInt > 0) {
      iterations = asInt.clamp(1, 12);
      continue;
    }
    name ??= tok;
  }

  if (name == null || duration == null || duration <= 0) return null;
  return _ParsedCssAnim(
    name: name,
    duration: duration,
    delay: delay,
    ease: ease,
    infinite: infinite,
    iterations: iterations,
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

bool _nodeHasAnimateMotion(_XmlNode node) =>
    node.children.any((c) => c.tag == 'animatemotion');

bool _nodeHasTransformAnimation(_XmlNode node, _SvgDefs defs) {
  for (final attr in const ['data-slide-x', 'data-slide-y']) {
    if ((node.attrs[attr]?.trim() ?? '').isNotEmpty) return true;
  }
  for (final c in node.children) {
    if (c.tag == 'animatetransform' || c.tag == 'animatemotion') return true;
  }
  for (final anim in _extractCssAnimations(node, defs)) {
    final stops = defs.keyframes[anim.name];
    if (stops == null) continue;
    if (stops.any((s) => s.decls.containsKey('transform'))) return true;
  }
  return false;
}

bool _hasExplicitTransformOrigin(_XmlNode node, _SvgDefs defs) {
  final merged = _mergedCssDecls(node, defs);
  return (merged['transform-origin']?.trim().isNotEmpty ?? false);
}

/// Evaluates a piecewise-eased periodic waveform at time `t` within `[stops.first.t, stops.last.t]`.
double _sampleScalarTrack(List<_ScalarStop> stops, double t) {
  if (stops.isEmpty) return 0.0;
  if (t <= stops.first.t) return stops.first.value;
  if (t >= stops.last.t) return stops.last.value;
  for (var i = 0; i + 1 < stops.length; i++) {
    final a = stops[i];
    final b = stops[i + 1];
    if (t >= a.t && t <= b.t) {
      final span = b.t - a.t;
      if (span <= 1e-9) return b.value;
      final u = (t - a.t) / span;
      return a.value + (b.value - a.value) * _evalMotoliiEase(a.ease, u);
    }
  }
  return stops.last.value;
}

/// Emits a normalized 1-cycle scalar track with optional infinite loop,
/// alternate pingpong, and negative-delay phase-shifting into `[0, period]`.
void _emitScalarTrack({
  required String prop,
  required List<_ScalarStop> oneCycle,
  required double duration,
  required double delay,
  required bool infinite,
  required int finiteIterations,
  required bool alternate,
  required bool reverse,
  required bool accumulateSum,
  required List<PanelKeySpec> outKeys,
  required Map<String, String> outLoops,
}) {
  if (oneCycle.length < 2 ||
      !duration.isFinite ||
      duration <= 0 ||
      !delay.isFinite) {
    return;
  }
  final expanded = _expandStepStops(oneCycle);

  List<_ScalarStop> orient(List<_ScalarStop> src, bool rev) {
    if (!rev) return src;
    final out = <_ScalarStop>[];
    for (var i = src.length - 1; i >= 0; i--) {
      final t = duration - src[i].t;
      final ease = i > 0 ? src[i - 1].ease : '';
      out.add(_ScalarStop(t: t, value: src[i].value, ease: ease));
    }
    return out;
  }

  if (infinite) {
    if (delay >= 0) {
      final ordered = orient(expanded, reverse);
      for (var i = 0; i < ordered.length; i++) {
        outKeys.add(
          PanelKeySpec(
            name: prop,
            at: _r3(delay + ordered[i].t),
            value: _r3(ordered[i].value),
            ease: i + 1 < ordered.length ? ordered[i].ease : '',
          ),
        );
      }
      outLoops['${prop}_loop'] = alternate
          ? 'pingpong'
          : (accumulateSum ? 'offset' : 'cycle');
      return;
    }

    // Negative delay on an infinite loop: phase-shift the full cycle into
    // [0, period] so t=0 starts mid-phase seamlessly with native `cycle` loop.
    final baseCycle = orient(expanded, reverse);
    final period = alternate ? duration * 2.0 : duration;
    final fullPeriod = <_ScalarStop>[...baseCycle];
    if (alternate) {
      final back = orient(expanded, !reverse);
      if (back.isNotEmpty && fullPeriod.isNotEmpty) {
        fullPeriod[fullPeriod.length - 1] = _ScalarStop(
          t: duration,
          value: fullPeriod.last.value,
          ease: back.first.ease,
        );
      }
      for (var i = 1; i < back.length; i++) {
        fullPeriod.add(
          _ScalarStop(
            t: duration + back[i].t,
            value: back[i].value,
            ease: back[i].ease,
          ),
        );
      }
    }
    final shift = ((-delay) % period + period) % period;
    // Phase near 0 (exact integer multiples of period or float remainder ~period): emit unrotated.
    if (shift <= 1e-5 || shift >= period - 1e-5) {
      final cyclesBefore = accumulateSum && !alternate
          ? ((-delay) / period).round()
          : 0;
      final cycleDelta = accumulateSum && !alternate
          ? (fullPeriod.last.value - fullPeriod.first.value)
          : 0.0;
      final baseShift = cyclesBefore * cycleDelta;
      for (var i = 0; i < fullPeriod.length; i++) {
        outKeys.add(
          PanelKeySpec(
            name: prop,
            at: _r3(fullPeriod[i].t),
            value: _r3(fullPeriod[i].value + baseShift),
            ease: i + 1 < fullPeriod.length ? fullPeriod[i].ease : '',
          ),
        );
      }
      outLoops['${prop}_loop'] = accumulateSum && !alternate
          ? 'offset'
          : 'cycle';
      return;
    }
    final startVal = _sampleScalarTrack(fullPeriod, shift);
    // Find easing of segment containing `shift`.
    var startEase = 'Linear';
    for (var i = 0; i + 1 < fullPeriod.length; i++) {
      if (shift >= fullPeriod[i].t && shift < fullPeriod[i + 1].t) {
        startEase = fullPeriod[i].ease;
        break;
      }
    }
    final deltaPerCycle = (accumulateSum && !alternate)
        ? (fullPeriod.last.value - fullPeriod.first.value)
        : 0.0;
    final cyclesBefore = (accumulateSum && !alternate)
        ? ((-delay) / period).floor()
        : 0;
    final baseOffset = cyclesBefore * deltaPerCycle;
    final hasWrapJump =
        !accumulateSum &&
        (fullPeriod.last.value - fullPeriod.first.value).abs() > 1e-6 &&
        period - shift > 0.002;
    final rotated = <_ScalarStop>[
      _ScalarStop(t: 0.0, value: startVal + baseOffset, ease: startEase),
    ];
    final firstHalfCeiling = hasWrapJump ? period - 0.001 : period - 1e-5;
    for (var i = 0; i < fullPeriod.length; i++) {
      final s = fullPeriod[i];
      if (s.t > shift + 1e-5 && s.t < firstHalfCeiling) {
        rotated.add(
          _ScalarStop(
            t: s.t - shift,
            value: s.value + baseOffset,
            ease: s.ease,
          ),
        );
      }
    }
    // Wrap seam at period - shift (the original 0% point).
    if (shift > 1e-5 && shift < period - 1e-5) {
      if (hasWrapJump) {
        rotated.add(
          _ScalarStop(
            t: period - shift - 0.001,
            value: fullPeriod.last.value,
            ease: 'Hold',
          ),
        );
      }
      rotated.add(
        _ScalarStop(
          t: period - shift,
          value: accumulateSum && !alternate
              ? fullPeriod.last.value + baseOffset
              : fullPeriod.first.value,
          ease: fullPeriod.first.ease,
        ),
      );
    }
    for (var i = 0; i < fullPeriod.length; i++) {
      final s = fullPeriod[i];
      if (s.t > 1e-5 && s.t < shift - 1e-5) {
        rotated.add(
          _ScalarStop(
            t: period - shift + s.t,
            value: s.value + baseOffset + deltaPerCycle,
            ease: s.ease,
          ),
        );
      }
    }
    rotated.add(
      _ScalarStop(
        t: period,
        value: startVal + baseOffset + deltaPerCycle,
        ease: '',
      ),
    );
    // Deduplicate near-coincident timestamps.
    final clean = <_ScalarStop>[];
    for (final s in rotated) {
      if (clean.isNotEmpty && (s.t - clean.last.t).abs() < 1e-4) {
        clean[clean.length - 1] = s;
      } else {
        clean.add(s);
      }
    }
    for (var i = 0; i < clean.length; i++) {
      outKeys.add(
        PanelKeySpec(
          name: prop,
          at: _r3(clean[i].t),
          value: _r3(clean[i].value),
          ease: i + 1 < clean.length ? clean[i].ease : '',
        ),
      );
    }
    outLoops['${prop}_loop'] = accumulateSum && !alternate ? 'offset' : 'cycle';
    return;
  }

  // Finite iterations (with optional negative delay clipping at t = 0).
  final all = <_ScalarStop>[];
  final deltaPerCycle = accumulateSum
      ? (expanded.last.value - expanded.first.value)
      : 0.0;
  for (var cyc = 0; cyc < finiteIterations; cyc++) {
    final isRev = reverse != (alternate && cyc.isOdd);
    final ordered = orient(expanded, isRev);
    final offsetVal = cyc * deltaPerCycle;
    for (var i = 0; i < ordered.length; i++) {
      final t = delay + cyc * duration + ordered[i].t;
      final v = ordered[i].value + offsetVal;
      final ease = (i + 1 < ordered.length) ? ordered[i].ease : '';
      if (all.isNotEmpty && (t - all.last.t).abs() < 1e-4) {
        if ((v - all.last.value).abs() > 1e-6 &&
            (all.length < 2 || t - 0.001 > all[all.length - 2].t + 1e-4)) {
          all[all.length - 1] = _ScalarStop(
            t: t - 0.001,
            value: all.last.value,
            ease: 'Hold',
          );
          all.add(_ScalarStop(t: t, value: v, ease: ease));
        } else {
          all[all.length - 1] = _ScalarStop(t: t, value: v, ease: ease);
        }
      } else {
        all.add(_ScalarStop(t: t, value: v, ease: ease));
      }
    }
  }
  if (all.isEmpty || all.last.t < 0) return;

  // Clip negative timestamps cleanly at t = 0.0 via exact interpolation.
  final clipped = <_ScalarStop>[];
  if (all.first.t < 0) {
    final v0 = _sampleScalarTrack(all, 0.0);
    var e0 = 'Linear';
    for (var i = 0; i + 1 < all.length; i++) {
      if (all[i].t <= 0.0 && all[i + 1].t > 0.0) {
        e0 = all[i].ease;
        break;
      }
    }
    clipped.add(_ScalarStop(t: 0.0, value: v0, ease: e0));
    for (final s in all) {
      if (s.t > 1e-4) clipped.add(s);
    }
  } else {
    clipped.addAll(all);
  }
  for (var i = 0; i < clipped.length; i++) {
    outKeys.add(
      PanelKeySpec(
        name: prop,
        at: _r3(clipped[i].t),
        value: _r3(clipped[i].value),
        ease: i + 1 < clipped.length ? clipped[i].ease : '',
      ),
    );
  }
}

/// Parses a single CSS `transform` value into Motolii channel targets.
({double? x, double? y, double? rotate, double? scaleX, double? scaleY})
_parseCssTransformChannels(
  String rawTransform, {
  required double baseX,
  required double baseY,
  required double baseRotDeg,
  required double baseScaleX,
  required double baseScaleY,
  required double fitScale,
  required double matScale,
  _SvgBounds? bounds,
}) {
  double? x;
  double? y;
  double? rotate;
  double? scaleX;
  double? scaleY;
  final bw = bounds != null ? math.max(bounds.maxX - bounds.minX, 1.0) : 100.0;
  final bh = bounds != null ? math.max(bounds.maxY - bounds.minY, 1.0) : 100.0;

  double parseTx(String tok, double basis) {
    final t = tok.trim().toLowerCase();
    if (t.endsWith('%')) {
      final p = double.tryParse(t.substring(0, t.length - 1).trim()) ?? 0.0;
      return (p / 100.0) * basis * fitScale;
    }
    final v = _parseSvgLength(t, 16.0) ?? 0.0;
    return v * matScale * fitScale;
  }

  double parseAngleDeg(String tok) {
    final t = tok.trim().toLowerCase();
    if (t.endsWith('turn')) {
      return (double.tryParse(t.substring(0, t.length - 4).trim()) ?? 0.0) *
          360.0;
    }
    if (t.endsWith('rad')) {
      return (double.tryParse(t.substring(0, t.length - 3).trim()) ?? 0.0) *
          180.0 /
          math.pi;
    }
    if (t.endsWith('grad')) {
      return (double.tryParse(t.substring(0, t.length - 4).trim()) ?? 0.0) *
          0.9;
    }
    if (t.endsWith('deg')) {
      return double.tryParse(t.substring(0, t.length - 3).trim()) ?? 0.0;
    }
    return double.tryParse(t) ?? 0.0;
  }

  final re = RegExp(r'([a-zA-Z0-9]+)\s*\(([^)]*)\)');
  for (final m in re.allMatches(rawTransform)) {
    final fn = m.group(1)!.toLowerCase();
    final argStr = m.group(2)!.trim();
    if (argStr.isEmpty) continue;
    final parts = argStr
        .split(RegExp(r'[\s,]+'))
        .where((s) => s.isNotEmpty)
        .toList();
    if (parts.isEmpty) continue;
    switch (fn) {
      case 'translate':
      case 'translate3d':
        final dx = parseTx(parts[0], bw);
        final dy = parts.length > 1 ? parseTx(parts[1], bh) : 0.0;
        x = (x ?? baseX) + dx;
        y = (y ?? baseY) - dy;
      case 'translatex':
        x = (x ?? baseX) + parseTx(parts[0], bw);
      case 'translatey':
        y = (y ?? baseY) - parseTx(parts[0], bh);
      case 'scale':
      case 'scale3d':
        final sx = double.tryParse(parts[0]) ?? 1.0;
        final sy = parts.length > 1 ? (double.tryParse(parts[1]) ?? sx) : sx;
        scaleX = (scaleX ?? baseScaleX) * sx;
        scaleY = (scaleY ?? baseScaleY) * sy;
      case 'scalex':
        final sx = double.tryParse(parts[0]) ?? 1.0;
        scaleX = (scaleX ?? baseScaleX) * sx;
      case 'scaley':
        final sy = double.tryParse(parts[0]) ?? 1.0;
        scaleY = (scaleY ?? baseScaleY) * sy;
      case 'rotate':
      case 'rotatez':
        final deg = parseAngleDeg(parts[0]);
        rotate = (rotate ?? baseRotDeg) - deg;
    }
  }
  return (x: x, y: y, rotate: rotate, scaleX: scaleX, scaleY: scaleY);
}

_CompiledAnim _compileNodeAnimations(
  _XmlNode node, {
  required _SvgDefs defs,
  required _SvgStyle style,
  required _Mat2D mat,
  required double baseOpacity,
  required double baseX,
  required double baseY,
  required double baseRotDeg,
  required double baseScaleX,
  required double baseScaleY,
  required double fitScale,
  required double matScale,
  required double strokeScale,
  _SvgBounds? bounds,
}) {
  final keys = _parseDataKeys(
    node,
    baseOpacity: baseOpacity,
    baseX: baseX,
    baseY: baseY,
    fitScale: fitScale,
  );
  final loops = <String, String>{};

  // 1. CSS @keyframes animations (with implicit 0%/100% stops, per-stop timing,
  //    negative-delay phase shifting, and native `*_loop` infinite repetition).
  for (final anim in _extractCssAnimations(node, defs)) {
    final stops = defs.keyframes[anim.name];
    if (stops == null || stops.isEmpty) continue;
    final dashLen = style.strokeDash > 0 ? style.strokeDash : 100.0;
    final baseStrokeW = (style.strokeWidth * matScale * strokeScale).clamp(
      0.25,
      120.0,
    );

    // Collect explicit channel values per stop index.
    final opPts = <(double frac, double val, String ease)>[];
    final trimPts = <(double frac, double val, String ease)>[];
    final swPts = <(double frac, double val, String ease)>[];
    final tfDecoded =
        <
          (
            double frac,
            String ease,
            ({
              double? x,
              double? y,
              double? rotate,
              double? scaleX,
              double? scaleY,
            })
            tf,
          )
        >[];

    var anyX = false;
    var anyY = false;
    var anyRot = false;
    var anySx = false;
    var anySy = false;

    for (final stop in stops) {
      final stopEase = stop.decls.containsKey('animation-timing-function')
          ? _cssEaseToMotolii(stop.decls['animation-timing-function'])
          : anim.ease;

      final opStr = stop.decls['opacity'];
      if (opStr != null) {
        final v = double.tryParse(opStr.trim());
        if (v != null) {
          opPts.add((stop.fraction, v.clamp(0.0, 1.0), stopEase));
        }
      }

      final dashOff = stop.decls['stroke-dashoffset'];
      if (dashOff != null) {
        final v = _parseSvgLength(dashOff, dashLen);
        if (v != null) {
          trimPts.add((
            stop.fraction,
            (v.abs() / math.max(dashLen, 1.0)).clamp(0.0, 1.0),
            stopEase,
          ));
        }
      }

      final swStr = stop.decls['stroke-width'];
      if (swStr != null) {
        final v = _parseSvgLength(swStr, style.fontSize);
        if (v != null) {
          swPts.add((
            stop.fraction,
            (v * matScale * strokeScale).clamp(0.25, 120.0),
            stopEase,
          ));
        }
      }

      final tf = stop.decls['transform'];
      if (tf != null && tf.trim().isNotEmpty) {
        final parsed = _parseCssTransformChannels(
          tf,
          baseX: baseX,
          baseY: baseY,
          baseRotDeg: baseRotDeg,
          baseScaleX: baseScaleX,
          baseScaleY: baseScaleY,
          fitScale: fitScale,
          matScale: matScale,
          bounds: bounds,
        );
        if (parsed.x != null) anyX = true;
        if (parsed.y != null) anyY = true;
        if (parsed.rotate != null) anyRot = true;
        if (parsed.scaleX != null) anySx = true;
        if (parsed.scaleY != null) anySy = true;
        tfDecoded.add((stop.fraction, stopEase, parsed));
      }
    }

    void emitWithBaseline(
      String prop,
      List<(double frac, double val, String ease)> pts,
      double baseline,
    ) {
      if (pts.isEmpty) return;
      final full = <_ScalarStop>[];
      if (pts.first.$1 > 1e-4) {
        full.add(_ScalarStop(t: 0.0, value: baseline, ease: anim.ease));
      }
      for (final p in pts) {
        full.add(_ScalarStop(t: p.$1 * anim.duration, value: p.$2, ease: p.$3));
      }
      if (pts.last.$1 < 1.0 - 1e-4) {
        full.add(_ScalarStop(t: anim.duration, value: baseline, ease: ''));
      }
      _emitScalarTrack(
        prop: prop,
        oneCycle: full,
        duration: anim.duration,
        delay: anim.delay,
        infinite: anim.infinite,
        finiteIterations: anim.iterations,
        alternate: anim.alternate,
        reverse: anim.reverse,
        accumulateSum: false,
        outKeys: keys,
        outLoops: loops,
      );
    }

    emitWithBaseline('opacity', opPts, baseOpacity);
    emitWithBaseline('trim', trimPts, 0.0);
    emitWithBaseline('stroke_width', swPts, baseStrokeW);
    if (anyX) {
      emitWithBaseline('x', [
        for (final s in tfDecoded) (s.$1, s.$3.x ?? baseX, s.$2),
      ], baseX);
    }
    if (anyY) {
      emitWithBaseline('y', [
        for (final s in tfDecoded) (s.$1, s.$3.y ?? baseY, s.$2),
      ], baseY);
    }
    if (anyRot) {
      emitWithBaseline('rotate', [
        for (final s in tfDecoded) (s.$1, s.$3.rotate ?? baseRotDeg, s.$2),
      ], baseRotDeg);
    }
    if (anySx) {
      emitWithBaseline('scale_x', [
        for (final s in tfDecoded) (s.$1, s.$3.scaleX ?? baseScaleX, s.$2),
      ], baseScaleX);
    }
    if (anySy) {
      emitWithBaseline('scale_y', [
        for (final s in tfDecoded) (s.$1, s.$3.scaleY ?? baseScaleY, s.$2),
      ], baseScaleY);
    }
  }

  // 2. SMIL <animate>, <animateTransform>, and <animateMotion> child elements.
  for (final c in node.children) {
    if (c.tag == 'animate') {
      _appendSmilAnimateKeys(
        c,
        owner: node,
        style: style,
        baseOpacity: baseOpacity,
        baseX: baseX,
        baseY: baseY,
        baseScaleX: baseScaleX,
        baseScaleY: baseScaleY,
        fitScale: fitScale,
        matScale: matScale,
        strokeScale: strokeScale,
        outKeys: keys,
        outLoops: loops,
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
        outKeys: keys,
        outLoops: loops,
      );
    } else if (c.tag == 'animatemotion') {
      _appendSmilMotionKeys(
        c,
        defs: defs,
        mat: mat,
        baseX: baseX,
        baseY: baseY,
        baseRotDeg: baseRotDeg,
        fitScale: fitScale,
        outKeys: keys,
        outLoops: loops,
      );
    }
  }

  return (keys: keys, loopProps: loops);
}
