// Compiles SMIL <animate>, <animateTransform>, and <animateMotion>/<mpath> into PanelKeySpecs.
part of 'svg_compiler.dart';

// ── SMIL Parsing Helpers (calcMode, keySplines, keyTimes, repeatCount) ───────

({bool infinite, int count, bool accumulateSum}) _parseSmilRepeat(
  _XmlNode anim,
) {
  final rep = (anim.attrs['repeatcount'] ?? '').trim().toLowerCase();
  final infinite = rep == 'indefinite';
  var count = 1;
  if (!infinite && rep.isNotEmpty) {
    final parsed = double.tryParse(rep);
    if (parsed != null && parsed.isFinite && parsed > 0) {
      count = parsed.ceil().clamp(1, 12);
    }
  }
  final acc = (anim.attrs['accumulate'] ?? '').trim().toLowerCase() == 'sum';
  return (infinite: infinite, count: count, accumulateSum: acc);
}

List<String> _smilSegmentEasings(_XmlNode anim, int sampleCount) {
  final segCount = math.max(0, sampleCount - 1);
  if (segCount == 0) return const [];
  final mode = (anim.attrs['calcmode'] ?? 'linear').trim().toLowerCase();
  if (mode == 'discrete') return List.filled(segCount, 'Hold');
  if (mode == 'spline') {
    final raw = (anim.attrs['keysplines'] ?? '').trim();
    final parts = raw
        .split(';')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    return [
      for (var i = 0; i < segCount; i++)
        i < parts.length ? _smilSplineToBezier(parts[i]) : 'Linear',
    ];
  }
  return List.filled(segCount, 'Linear');
}

String _smilSplineToBezier(String raw) {
  final nums = _parseNumList(raw);
  if (nums.length >= 4) {
    final x1 = nums[0].clamp(0.0, 1.0);
    final x2 = nums[2].clamp(0.0, 1.0);
    return 'Bezier $x1 ${nums[1]} $x2 ${nums[3]}';
  }
  return 'Linear';
}

List<(double localT, String rawVal)> _smilValueSamples(
  _XmlNode anim, {
  required double dur,
  String? fallbackFrom,
}) {
  final valuesAttr = anim.attrs['values']?.trim() ?? '';
  List<String> vals;
  if (valuesAttr.isNotEmpty) {
    vals = valuesAttr
        .split(';')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  } else {
    final fromRaw = anim.attrs['from']?.trim() ?? '';
    final toRaw = anim.attrs['to']?.trim() ?? '';
    final byRaw = anim.attrs['by']?.trim() ?? '';
    if (fromRaw.isNotEmpty && toRaw.isNotEmpty) {
      vals = [fromRaw, toRaw];
    } else if (fromRaw.isNotEmpty && byRaw.isNotEmpty) {
      final fNums = _parseNumList(fromRaw);
      final bNums = _parseNumList(byRaw);
      if (fNums.isNotEmpty && bNums.isNotEmpty) {
        final summed = [
          for (var i = 0; i < math.max(fNums.length, bNums.length); i++)
            (i < fNums.length ? fNums[i] : 0.0) +
                (i < bNums.length ? bNums[i] : 0.0),
        ];
        vals = [fromRaw, summed.map(_r3).join(' ')];
      } else {
        vals = const [];
      }
    } else if (toRaw.isNotEmpty && fallbackFrom != null) {
      vals = [fallbackFrom, toRaw];
    } else {
      vals = const [];
    }
  }
  if (vals.length < 2) return const [];

  final keyTimesRaw = anim.attrs['keytimes']?.trim() ?? '';
  final times = keyTimesRaw.isNotEmpty
      ? keyTimesRaw
            .split(';')
            .map((s) => double.tryParse(s.trim()))
            .whereType<double>()
            .where((v) => v.isFinite)
            .toList()
      : <double>[];

  final mode = (anim.attrs['calcmode'] ?? 'linear').trim().toLowerCase();
  if (mode == 'paced' && times.length != vals.length) {
    final pts = [for (final v in vals) _parseNumList(v)];
    if (pts.every((p) => p.isNotEmpty)) {
      final dists = <double>[0.0];
      var total = 0.0;
      for (var i = 1; i < pts.length; i++) {
        var sq = 0.0;
        final dim = math.min(pts[i].length, pts[i - 1].length);
        for (var d = 0; d < dim; d++) {
          final diff = pts[i][d] - pts[i - 1][d];
          sq += diff * diff;
        }
        total += math.sqrt(sq);
        dists.add(total);
      }
      if (total > 1e-6) {
        return [
          for (var i = 0; i < vals.length; i++)
            (dur * (dists[i] / total), vals[i]),
        ];
      }
    }
  }

  return [
    for (var i = 0; i < vals.length; i++)
      (
        dur *
            (times.length == vals.length
                ? times[i].clamp(0.0, 1.0)
                : i / (vals.length - 1)),
        vals[i],
      ),
  ];
}

void _appendSmilAnimateKeys(
  _XmlNode anim, {
  required _XmlNode owner,
  required _SvgStyle style,
  required double baseOpacity,
  required double baseX,
  required double baseY,
  required double baseScaleX,
  required double baseScaleY,
  required double fitScale,
  required double matScale,
  required double strokeScale,
  required List<PanelKeySpec> outKeys,
  required Map<String, String> outLoops,
}) {
  final attr = (anim.attrs['attributename'] ?? '').trim().toLowerCase();
  final dur = _parseCssTime(anim.attrs['dur']);
  if (dur == null || dur <= 0) return;
  final begin = _parseCssTime(anim.attrs['begin']) ?? 0.0;
  final rep = _parseSmilRepeat(anim);
  final fallbackFrom = owner.attrs[attr];
  final samples = _smilValueSamples(anim, dur: dur, fallbackFrom: fallbackFrom);
  if (samples.length < 2) return;
  final easings = _smilSegmentEasings(anim, samples.length);

  void emitTrack(String prop, List<double> values) {
    if (values.length != samples.length) return;
    final cycle = [
      for (var i = 0; i < samples.length; i++)
        _ScalarStop(
          t: samples[i].$1,
          value: values[i],
          ease: i < easings.length ? easings[i] : '',
        ),
    ];
    _emitScalarTrack(
      prop: prop,
      oneCycle: cycle,
      duration: dur,
      delay: begin,
      infinite: rep.infinite,
      finiteIterations: rep.count,
      alternate: false,
      reverse: false,
      accumulateSum: rep.accumulateSum,
      outKeys: outKeys,
      outLoops: outLoops,
    );
  }

  if (attr == 'opacity' || attr == 'fill-opacity' || attr == 'stroke-opacity') {
    final vals = [
      for (final s in samples)
        ((double.tryParse(s.$2.trim()) ?? 1.0) * baseOpacity).clamp(0.0, 1.0),
    ];
    emitTrack('opacity', vals);
  } else if (attr == 'stroke-dashoffset') {
    final nums = [
      for (final s in samples)
        _parseSvgLength(
              s.$2,
              style.strokeDash > 0 ? style.strokeDash : 100.0,
            ) ??
            0.0,
    ];
    final maxAbs = nums.map((v) => v.abs()).fold(style.strokeDash, math.max);
    final denom = maxAbs > 1e-4 ? maxAbs : 100.0;
    emitTrack('trim', [
      for (final v in nums) (v.abs() / denom).clamp(0.0, 1.0),
    ]);
  } else if (attr == 'stroke-width') {
    final vals = [
      for (final s in samples)
        ((_parseSvgLength(s.$2, style.fontSize) ?? style.strokeWidth) *
                matScale *
                strokeScale)
            .clamp(0.25, 120.0),
    ];
    emitTrack('stroke_width', vals);
  } else if (attr == 'x' || attr == 'cx') {
    final origin = _numAttr(owner, attr) ?? 0.0;
    final vals = [
      for (final s in samples)
        baseX +
            ((_parseSvgLength(s.$2, 16.0) ?? origin) - origin) *
                matScale *
                fitScale,
    ];
    emitTrack('x', vals);
  } else if (attr == 'y' || attr == 'cy') {
    final origin = _numAttr(owner, attr) ?? 0.0;
    final vals = [
      for (final s in samples)
        baseY -
            ((_parseSvgLength(s.$2, 16.0) ?? origin) - origin) *
                matScale *
                fitScale,
    ];
    emitTrack('y', vals);
  } else if (attr == 'r') {
    final baseR = _numAttr(owner, 'r') ?? 1.0;
    if (baseR > 1e-4) {
      final ratios = [
        for (final s in samples)
          math.max(0.0, (_parseSvgLength(s.$2, 16.0) ?? baseR) / baseR),
      ];
      emitTrack('scale_x', [for (final r in ratios) baseScaleX * r]);
      emitTrack('scale_y', [for (final r in ratios) baseScaleY * r]);
    }
  } else if (attr == 'rx' || attr == 'width') {
    final baseDim = _numAttr(owner, attr) ?? 1.0;
    if (baseDim > 1e-4) {
      emitTrack('scale_x', [
        for (final s in samples)
          baseScaleX *
              math.max(0.0, (_parseSvgLength(s.$2, 16.0) ?? baseDim) / baseDim),
      ]);
    }
  } else if (attr == 'ry' || attr == 'height') {
    final baseDim = _numAttr(owner, attr) ?? 1.0;
    if (baseDim > 1e-4) {
      emitTrack('scale_y', [
        for (final s in samples)
          baseScaleY *
              math.max(0.0, (_parseSvgLength(s.$2, 16.0) ?? baseDim) / baseDim),
      ]);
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
  required List<PanelKeySpec> outKeys,
  required Map<String, String> outLoops,
}) {
  final type = (anim.attrs['type'] ?? '').trim().toLowerCase();
  final dur = _parseCssTime(anim.attrs['dur']);
  if (dur == null || dur <= 0 || type.isEmpty) return;
  final begin = _parseCssTime(anim.attrs['begin']) ?? 0.0;
  final rep = _parseSmilRepeat(anim);
  final samples = _smilValueSamples(anim, dur: dur);
  if (samples.length < 2) return;
  final easings = _smilSegmentEasings(anim, samples.length);

  void emitTrack(String prop, List<double> vals) {
    final cycle = [
      for (var i = 0; i < samples.length; i++)
        _ScalarStop(
          t: samples[i].$1,
          value: vals[i],
          ease: i < easings.length ? easings[i] : '',
        ),
    ];
    _emitScalarTrack(
      prop: prop,
      oneCycle: cycle,
      duration: dur,
      delay: begin,
      infinite: rep.infinite,
      finiteIterations: rep.count,
      alternate: false,
      reverse: false,
      accumulateSum: rep.accumulateSum,
      outKeys: outKeys,
      outLoops: outLoops,
    );
  }

  final parsed = [for (final s in samples) _parseNumList(s.$2)];
  if (parsed.any((n) => n.isEmpty)) return;

  switch (type) {
    case 'translate':
      emitTrack('x', [
        for (final n in parsed) baseX + n[0] * matScale * fitScale,
      ]);
      emitTrack('y', [
        for (final n in parsed)
          baseY - (n.length > 1 ? n[1] : 0.0) * matScale * fitScale,
      ]);
    case 'scale':
      emitTrack('scale_x', [for (final n in parsed) baseScaleX * n[0]]);
      emitTrack('scale_y', [
        for (final n in parsed) baseScaleY * (n.length > 1 ? n[1] : n[0]),
      ]);
    case 'rotate':
      emitTrack('rotate', [for (final n in parsed) baseRotDeg - n[0]]);
  }
}

// ── SMIL <animateMotion> (path / <mpath> + rotate="auto"|"auto-reverse") ────

class _PolylinePt {
  const _PolylinePt(this.x, this.y, this.dist);

  final double x;
  final double y;
  final double dist;
}

class _FlattenPathProxy extends PathProxy {
  final List<_PolylinePt> points = [];
  double _cx = 0;
  double _cy = 0;
  double _sx = 0;
  double _sy = 0;
  double _total = 0;

  void _push(double x, double y, {bool move = false}) {
    if (points.isEmpty || move) {
      points.add(_PolylinePt(x, y, _total));
    } else {
      final dx = x - _cx;
      final dy = y - _cy;
      final seg = math.sqrt(dx * dx + dy * dy);
      if (seg > 1e-6) {
        _total += seg;
        points.add(_PolylinePt(x, y, _total));
      }
    }
    _cx = x;
    _cy = y;
  }

  @override
  void moveTo(double x, double y) {
    _sx = x;
    _sy = y;
    _push(x, y, move: true);
  }

  @override
  void lineTo(double x, double y) => _push(x, y);

  @override
  void cubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    final x0 = _cx;
    final y0 = _cy;
    const steps = 16;
    for (var s = 1; s <= steps; s++) {
      final t = s / steps;
      final mt = 1.0 - t;
      final px =
          mt * mt * mt * x0 +
          3 * mt * mt * t * x1 +
          3 * mt * t * t * x2 +
          t * t * t * x3;
      final py =
          mt * mt * mt * y0 +
          3 * mt * mt * t * y1 +
          3 * mt * t * t * y2 +
          t * t * t * y3;
      _push(px, py);
    }
  }

  @override
  void close() => _push(_sx, _sy);
}

({double x, double y, double tx, double ty}) _samplePolylineAt(
  List<_PolylinePt> pts,
  double frac,
) {
  final total = pts.last.dist;
  final target = frac.clamp(0.0, 1.0) * total;
  for (var i = 0; i + 1 < pts.length; i++) {
    final a = pts[i];
    final b = pts[i + 1];
    if (target <= b.dist || i + 2 == pts.length) {
      final seg = b.dist - a.dist;
      final u = seg > 1e-7 ? ((target - a.dist) / seg).clamp(0.0, 1.0) : 0.0;
      final dx = b.x - a.x;
      final dy = b.y - a.y;
      final len = math.sqrt(dx * dx + dy * dy);
      return (
        x: a.x + dx * u,
        y: a.y + dy * u,
        tx: len > 1e-7 ? dx / len : 1.0,
        ty: len > 1e-7 ? dy / len : 0.0,
      );
    }
  }
  final last = pts.last;
  return (x: last.x, y: last.y, tx: 1.0, ty: 0.0);
}

void _appendSmilMotionKeys(
  _XmlNode anim, {
  required _SvgDefs defs,
  required _Mat2D mat,
  required double baseX,
  required double baseY,
  required double baseRotDeg,
  required double fitScale,
  required List<PanelKeySpec> outKeys,
  required Map<String, String> outLoops,
}) {
  final dur = _parseCssTime(anim.attrs['dur']);
  if (dur == null || dur <= 0) return;
  var pathD = anim.attrs['path']?.trim() ?? '';
  if (pathD.isEmpty) {
    for (final c in anim.children) {
      if (c.tag == 'mpath') {
        final ref = defs.nodesById[_refIdOf(c)];
        if (ref != null) {
          pathD = _rawGeometryPath(ref) ?? '';
          break;
        }
      }
    }
  }
  if (pathD.isEmpty) return;

  final flat = _FlattenPathProxy();
  try {
    writeSvgPathDataToPath(pathD, flat);
  } catch (_) {
    return;
  }
  if (flat.points.length < 2 || flat.points.last.dist <= 1e-5) return;

  final begin = _parseCssTime(anim.attrs['begin']) ?? 0.0;
  final rep = _parseSmilRepeat(anim);
  final rotAttr = (anim.attrs['rotate'] ?? '').trim().toLowerCase();
  final autoRot = rotAttr == 'auto' || rotAttr == 'auto-reverse';
  final autoReverse = rotAttr == 'auto-reverse';

  // Build keyPoints / keyTimes / keySplines timing curve (progress u -> pathFrac).
  final kpRaw = anim.attrs['keypoints']?.trim() ?? '';
  final keyPoints = kpRaw.isNotEmpty
      ? kpRaw
            .split(';')
            .map((s) => double.tryParse(s.trim()))
            .whereType<double>()
            .where((v) => v.isFinite)
            .toList()
      : <double>[0.0, 1.0];
  if (keyPoints.length < 2) return;
  final ktRaw = anim.attrs['keytimes']?.trim() ?? '';
  final keyTimes = ktRaw.isNotEmpty
      ? ktRaw
            .split(';')
            .map((s) => double.tryParse(s.trim()))
            .whereType<double>()
            .where((v) => v.isFinite)
            .toList()
      : [for (var i = 0; i < keyPoints.length; i++) i / (keyPoints.length - 1)];
  final easings = _smilSegmentEasings(anim, keyPoints.length);

  double pathFracAt(double u) {
    final c = u.clamp(0.0, 1.0);
    for (var i = 0; i + 1 < keyTimes.length && i + 1 < keyPoints.length; i++) {
      final t0 = keyTimes[i];
      final t1 = keyTimes[i + 1];
      if (c <= t1 || i + 2 == keyTimes.length) {
        final span = t1 - t0;
        final local = span > 1e-7 ? ((c - t0) / span).clamp(0.0, 1.0) : 1.0;
        final eased = i < easings.length
            ? _evalMotoliiEase(easings[i], local)
            : local;
        return keyPoints[i] + (keyPoints[i + 1] - keyPoints[i]) * eased;
      }
    }
    return keyPoints.last;
  }

  const samples = 32;
  final xStops = <_ScalarStop>[];
  final yStops = <_ScalarStop>[];
  final rStops = <_ScalarStop>[];
  double? prevDeg;

  for (var i = 0; i <= samples; i++) {
    final u = i / samples;
    final t = u * dur;
    final sample = _samplePolylineAt(flat.points, pathFracAt(u));
    // Transform local motion vector (px, py) by the parent matrix's linear part.
    final dx = (mat.a * sample.x + mat.c * sample.y) * fitScale;
    final dy = -(mat.b * sample.x + mat.d * sample.y) * fitScale;
    final ease = i < samples ? 'Linear' : '';
    xStops.add(_ScalarStop(t: t, value: baseX + dx, ease: ease));
    yStops.add(_ScalarStop(t: t, value: baseY + dy, ease: ease));
    if (autoRot) {
      final wtx = mat.a * sample.tx + mat.c * sample.ty;
      final wty = mat.b * sample.tx + mat.d * sample.ty;
      var deg =
          -math.atan2(wty, wtx) * 180.0 / math.pi + (autoReverse ? 180.0 : 0.0);
      if (prevDeg != null) {
        while (deg - prevDeg > 180.0) {
          deg -= 360.0;
        }
        while (deg - prevDeg < -180.0) {
          deg += 360.0;
        }
      }
      prevDeg = deg;
      rStops.add(_ScalarStop(t: t, value: baseRotDeg + deg, ease: ease));
    }
  }

  _emitScalarTrack(
    prop: 'x',
    oneCycle: xStops,
    duration: dur,
    delay: begin,
    infinite: rep.infinite,
    finiteIterations: rep.count,
    alternate: false,
    reverse: false,
    accumulateSum: rep.accumulateSum,
    outKeys: outKeys,
    outLoops: outLoops,
  );
  _emitScalarTrack(
    prop: 'y',
    oneCycle: yStops,
    duration: dur,
    delay: begin,
    infinite: rep.infinite,
    finiteIterations: rep.count,
    alternate: false,
    reverse: false,
    accumulateSum: rep.accumulateSum,
    outKeys: outKeys,
    outLoops: outLoops,
  );
  if (autoRot && rStops.length >= 2) {
    _emitScalarTrack(
      prop: 'rotate',
      oneCycle: rStops,
      duration: dur,
      delay: begin,
      infinite: rep.infinite,
      finiteIterations: rep.count,
      alternate: false,
      reverse: false,
      accumulateSum: false,
      outKeys: outKeys,
      outLoops: outLoops,
    );
  }
}
