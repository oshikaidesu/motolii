// Direct Stage Spatial Bezier Motion Path editing: `motion_path` codec, segment
// curve/handle geometry, hit-testing, C1/Alt/Auto-Smooth mutations, and painting.
import 'dart:ui' show PointMode;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';

/// Spatial Bezier deviation `(d0, d1)` for one keyframe segment in stage units (Y-up).
typedef TrailDeviation = ({Offset d0, Offset d1, double d0z, double d1z});

/// One position-keyframe segment on the Stage motion path.
class TrailSegment {
  const TrailSegment({
    required this.index,
    required this.t0,
    required this.t1,
    required this.p0,
    required this.p1,
    required this.d0,
    required this.d1,
    this.d0z = 0,
    this.d1z = 0,
  });

  final int index;
  final double t0;
  final double t1;
  final Offset p0;
  final Offset p1;
  final Offset d0;
  final Offset d1;
  final double d0z;
  final double d1z;

  bool get isCurved =>
      d0.distanceSquared > 1e-8 ||
      d1.distanceSquared > 1e-8 ||
      d0z.abs() > 1e-4 ||
      d1z.abs() > 1e-4;
}

/// Parses `motion_path` word (`i:ox,oy,oz,ix,iy,iz;...`) into a map by segment index.
Map<int, TrailDeviation> parseMotionPathSpec(String spec) {
  final out = <int, TrailDeviation>{};
  if (spec.trim().isEmpty) return out;
  for (final raw in spec.split(';')) {
    final s = raw.trim();
    if (s.isEmpty) continue;
    final colon = s.indexOf(':');
    if (colon <= 0) continue;
    final idx = int.tryParse(s.substring(0, colon).trim());
    if (idx == null || idx < 0) continue;
    final parts = s.substring(colon + 1).split(',');
    if (parts.length < 6) continue;
    final vals = [for (final p in parts.take(6)) double.tryParse(p.trim())];
    if (vals.any((v) => v == null || !v.isFinite)) continue;
    out[idx] = (
      d0: Offset(vals[0]!, vals[1]!),
      d1: Offset(vals[3]!, vals[4]!),
      d0z: vals[2]!,
      d1z: vals[5]!,
    );
  }
  return out;
}

String _fmtNum(double v) {
  if (!v.isFinite || v.abs() < 1e-5) return '0';
  return v
      .toStringAsFixed(4)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

/// Serializes segment deviations back to `motion_path` word (omits linear segments).
String formatMotionPathSpec(Map<int, TrailDeviation> map) {
  final keys = map.keys.toList()..sort();
  final parts = <String>[];
  for (final k in keys) {
    final d = map[k]!;
    if (d.d0.distanceSquared < 1e-10 &&
        d.d1.distanceSquared < 1e-10 &&
        d.d0z.abs() < 1e-5 &&
        d.d1z.abs() < 1e-5) {
      continue;
    }
    parts.add(
      '$k:${_fmtNum(d.d0.dx)},${_fmtNum(d.d0.dy)},${_fmtNum(d.d0z)},'
      '${_fmtNum(d.d1.dx)},${_fmtNum(d.d1.dy)},${_fmtNum(d.d1z)}',
    );
  }
  return parts.join(';');
}

/// Converts a stage-unit (Y-up) vector to composition-px (Y-down) offset.
Offset stageToCompDelta(Offset d, double pt) => Offset(d.dx * pt, -d.dy * pt);

/// Converts a composition-px (Y-down) delta to stage-unit (Y-up) vector.
Offset compToStageDelta(Offset d, double pt) =>
    pt.abs() < 1e-6 ? Offset.zero : Offset(d.dx / pt, -d.dy / pt);

/// Outgoing spatial Bezier handle position in composition px.
Offset trailHandleOutComp(
  TrailSegment s,
  double pt, {
  TrailDeviation? override,
}) {
  final d0 = override?.d0 ?? s.d0;
  return s.p0 + (s.p1 - s.p0) / 3.0 + stageToCompDelta(d0, pt);
}

/// Incoming spatial Bezier handle position in composition px.
Offset trailHandleInComp(
  TrailSegment s,
  double pt, {
  TrailDeviation? override,
}) {
  final d1 = override?.d1 ?? s.d1;
  return s.p1 - (s.p1 - s.p0) / 3.0 + stageToCompDelta(d1, pt);
}

/// Evaluates one spatial Bezier segment at parameter [u] in `[0, 1]`.
Offset evalTrailSegmentComp(
  TrailSegment s,
  double u,
  double pt, {
  TrailDeviation? override,
}) {
  final d0 = stageToCompDelta(override?.d0 ?? s.d0, pt);
  final d1 = stageToCompDelta(override?.d1 ?? s.d1, pt);
  final om = 1.0 - u;
  return Offset.lerp(s.p0, s.p1, u)! +
      d0 * (3.0 * om * om * u) +
      d1 * (3.0 * om * u * u);
}

/// Hit-tests spatial trail handles, keyframe diamonds, and segment bodies in screen space.
/// Priority: tangent handles (10px) -> keyframe diamonds (8px) -> segment body (7px).
(String by, String grip)? hitStageTrail(
  StageViewport v,
  List<TrailSegment> segments,
  double pt,
  Offset local, {
  Map<int, TrailDeviation>? liveOverride,
  int? hoveredSeg,
}) {
  if (segments.isEmpty) return null;
  // 1. Tangent knobs on curved or hovered segments.
  for (final s in segments) {
    final ov = liveOverride?[s.index];
    final curved = ov != null
        ? (ov.d0.distanceSquared > 1e-8 || ov.d1.distanceSquared > 1e-8)
        : s.isCurved;
    if (!curved && hoveredSeg != s.index) continue;
    final hOut = v.toScreen(trailHandleOutComp(s, pt, override: ov));
    if ((local - hOut).distance <= 10.0) {
      return ('trail_handle', '${s.index}:out');
    }
    final hIn = v.toScreen(trailHandleInComp(s, pt, override: ov));
    if ((local - hIn).distance <= 10.0) {
      return ('trail_handle', '${s.index}:in');
    }
  }
  // 2. Keyframe diamonds.
  for (var i = 0; i <= segments.length; i++) {
    final kp = i == 0 ? segments.first.p0 : segments[i - 1].p1;
    if ((local - v.toScreen(kp)).distance <= 8.0) {
      return ('trail_key', '$i');
    }
  }
  // 3. Segment curve body (excluding 14px around endpoints).
  double bestDist = 7.0;
  (String, String)? best;
  for (final s in segments) {
    final ov = liveOverride?[s.index];
    final p0s = v.toScreen(s.p0), p1s = v.toScreen(s.p1);
    if ((local - p0s).distance < 14.0 || (local - p1s).distance < 14.0) {
      continue;
    }
    for (var k = 1; k < 24; k++) {
      final u = k / 24.0;
      final q = v.toScreen(evalTrailSegmentComp(s, u, pt, override: ov));
      final dist = (local - q).distance;
      if (dist < bestDist) {
        bestDist = dist;
        best = ('trail_bend', '${s.index}:${u.toStringAsFixed(3)}');
      }
    }
  }
  return best;
}

/// Computes new `(d0, d1)` when pulling segment [s] at parameter [u] by comp-px [deltaComp].
TrailDeviation applyTrailBend(
  TrailSegment s,
  TrailDeviation base,
  double u,
  Offset deltaComp,
  double pt,
) {
  final dStage = compToStageDelta(deltaComp, pt);
  final clampedU = u.clamp(0.15, 0.85);
  final om = 1.0 - clampedU;
  final b1 = 3.0 * om * om * clampedU;
  final b2 = 3.0 * om * clampedU * clampedU;
  final denom = b1 * b1 + b2 * b2;
  final w0 = denom > 1e-6 ? b1 / denom : 4.0 / 3.0;
  final w1 = denom > 1e-6 ? b2 / denom : 4.0 / 3.0;
  return (
    d0: base.d0 + dStage * w0,
    d1: base.d1 + dStage * w1,
    d0z: base.d0z,
    d1z: base.d1z,
  );
}

/// Updates handle [isOut] on segment [segIdx] toward [targetComp], optionally syncing the
/// paired handle across a middle keyframe for C1 continuity unless [breakC1] (`Alt`) is held.
Map<int, TrailDeviation> applyTrailHandleMove({
  required List<TrailSegment> segments,
  required Map<int, TrailDeviation> baseMap,
  required int segIdx,
  required bool isOut,
  required Offset targetComp,
  required double pt,
  required bool breakC1,
  required bool wasSmooth,
}) {
  final next = Map<int, TrailDeviation>.of(baseMap);
  final listIdx = segments.indexWhere((s) => s.index == segIdx);
  if (listIdx < 0) return next;
  final s = segments[listIdx];
  final cur =
      next[segIdx] ?? (d0: Offset.zero, d1: Offset.zero, d0z: 0, d1z: 0);
  final chord = s.p1 - s.p0;
  if (isOut) {
    final d0 = compToStageDelta(targetComp - (s.p0 + chord / 3.0), pt);
    next[segIdx] = (d0: d0, d1: cur.d1, d0z: cur.d0z, d1z: cur.d1z);
    if (!breakC1 && wasSmooth && listIdx > 0) {
      final prev = segments[listIdx - 1];
      final pCur =
          next[prev.index] ??
          (d0: Offset.zero, d1: Offset.zero, d0z: 0, d1z: 0);
      final vOut = targetComp - s.p0;
      if (vOut.distance > 1e-3) {
        final prevLen =
            (trailHandleInComp(prev, pt, override: pCur) - prev.p1).distance;
        final dir = vOut / vOut.distance;
        final syncedIn = prev.p1 - dir * prevLen;
        final pd1 = compToStageDelta(
          syncedIn - (prev.p1 - (prev.p1 - prev.p0) / 3.0),
          pt,
        );
        next[prev.index] = (d0: pCur.d0, d1: pd1, d0z: pCur.d0z, d1z: pCur.d1z);
      }
    }
  } else {
    final d1 = compToStageDelta(targetComp - (s.p1 - chord / 3.0), pt);
    next[segIdx] = (d0: cur.d0, d1: d1, d0z: cur.d0z, d1z: cur.d1z);
    if (!breakC1 && wasSmooth && listIdx + 1 < segments.length) {
      final aft = segments[listIdx + 1];
      final aCur =
          next[aft.index] ?? (d0: Offset.zero, d1: Offset.zero, d0z: 0, d1z: 0);
      final vIn = targetComp - s.p1;
      if (vIn.distance > 1e-3) {
        final nextLen =
            (trailHandleOutComp(aft, pt, override: aCur) - aft.p0).distance;
        final dir = vIn / vIn.distance;
        final syncedOut = aft.p0 - dir * nextLen;
        final ad0 = compToStageDelta(
          syncedOut - (aft.p0 + (aft.p1 - aft.p0) / 3.0),
          pt,
        );
        next[aft.index] = (d0: ad0, d1: aCur.d1, d0z: aCur.d0z, d1z: aCur.d1z);
      }
    }
  }
  return next;
}

/// Checks whether the two handles meeting at a middle key are currently C1 opposite-collinear.
bool isTrailKeySmooth(
  List<TrailSegment> segments,
  Map<int, TrailDeviation> map,
  int segIdx,
  bool isOut,
  double pt,
) {
  final listIdx = segments.indexWhere((s) => s.index == segIdx);
  if (listIdx < 0) return false;
  final leftIdx = isOut ? listIdx - 1 : listIdx;
  final rightIdx = isOut ? listIdx : listIdx + 1;
  if (leftIdx < 0 || rightIdx >= segments.length) return false;
  final left = segments[leftIdx], right = segments[rightIdx];
  final vIn = trailHandleInComp(left, pt, override: map[left.index]) - left.p1;
  final vOut =
      trailHandleOutComp(right, pt, override: map[right.index]) - right.p0;
  if (vIn.distance < 1e-3 || vOut.distance < 1e-3) return true;
  final dot =
      (vIn.dx * vOut.dx + vIn.dy * vOut.dy) / (vIn.distance * vOut.distance);
  return dot < -0.96;
}

/// Toggles Auto-Smooth (Catmull-Rom) vs linear on middle keyframe [keyIdx].
Map<int, TrailDeviation> toggleTrailKeyAutoSmooth(
  List<TrailSegment> segments,
  Map<int, TrailDeviation> baseMap,
  int keyIdx,
  double pt,
) {
  final next = Map<int, TrailDeviation>.of(baseMap);
  if (keyIdx <= 0 || keyIdx >= segments.length) return next;
  final prev = segments[keyIdx - 1], aft = segments[keyIdx];
  final pCur =
      next[prev.index] ?? (d0: Offset.zero, d1: Offset.zero, d0z: 0, d1z: 0);
  final aCur =
      next[aft.index] ?? (d0: Offset.zero, d1: Offset.zero, d0z: 0, d1z: 0);
  final alreadyCurved =
      pCur.d1.distanceSquared > 1e-6 || aCur.d0.distanceSquared > 1e-6;
  if (alreadyCurved) {
    next[prev.index] = (d0: pCur.d0, d1: Offset.zero, d0z: pCur.d0z, d1z: 0);
    next[aft.index] = (d0: Offset.zero, d1: aCur.d1, d0z: 0, d1z: aCur.d1z);
    return next;
  }
  final vOut = (aft.p1 - prev.p0) / 6.0;
  final pd1 = compToStageDelta(
    (prev.p1 - vOut) - (prev.p1 - (prev.p1 - prev.p0) / 3.0),
    pt,
  );
  final ad0 = compToStageDelta(
    (aft.p0 + vOut) - (aft.p0 + (aft.p1 - aft.p0) / 3.0),
    pt,
  );
  next[prev.index] = (d0: pCur.d0, d1: pd1, d0z: pCur.d0z, d1z: pCur.d1z);
  next[aft.index] = (d0: ad0, d1: aCur.d1, d0z: aCur.d0z, d1z: aCur.d1z);
  return next;
}

Paint _trailStroke(Color c, [double w = 1]) => Paint()
  ..style = PaintingStyle.stroke
  ..strokeWidth = w
  ..strokeJoin = StrokeJoin.round
  ..color = c;

/// Paints the motion trail, velocity dots, keyframe diamonds, and spatial Bezier handles.
void paintStageTrail(
  Canvas c,
  StageViewport v, {
  required List<Offset> points,
  required List<Offset> keyPoints,
  required List<TrailSegment> segments,
  required double pt,
  double start = 0,
  double end = 0,
  Map<int, TrailDeviation>? liveOverride,
  int? hoverSeg,
  String? activeGrip,
}) {
  final accent = WindowTokens.accent;
  final hasOverride = liveOverride != null && liveOverride.isNotEmpty;
  // Always draw engine-evaluated trail points (including live drag updates via
  // doc_carry_word) so live drag matches the committed easing, overshoot, and 3D projection.
  final pts = [for (final q in points) v.toScreen(q)];
  c.drawPoints(
    PointMode.polygon,
    pts,
    _trailStroke(
      accent.withValues(alpha: hasOverride ? .55 : .32),
      hasOverride ? 1.3 : 1.0,
    ),
  );
  final dot = Paint()..color = accent.withValues(alpha: .72);
  Offset? prev;
  for (var i = 1; i + 1 < pts.length; i += 2) {
    final p = pts[i];
    if (prev != null && (p - prev).distance < 5.0) continue;
    c.drawCircle(p, 1.5, dot);
    prev = p;
  }
  if (!hasOverride && hoverSeg != null && pts.length > 1 && end > start) {
    final hIdx = segments.indexWhere((s) => s.index == hoverSeg);
    if (hIdx >= 0) {
      final s = segments[hIdx];
      final span = end - start;
      final maxIdx = pts.length - 1;
      Offset sampleAt(double t) {
        final f = ((t - start) / span).clamp(0.0, 1.0) * maxIdx;
        final i0 = f.floor().clamp(0, maxIdx);
        final i1 = (i0 + 1).clamp(0, maxIdx);
        return Offset.lerp(pts[i0], pts[i1], f - i0)!;
      }

      final f0 = ((s.t0 - start) / span).clamp(0.0, 1.0) * maxIdx;
      final f1 = ((s.t1 - start) / span).clamp(0.0, 1.0) * maxIdx;
      final iFirst = f0.ceil().clamp(0, maxIdx);
      final iLast = f1.floor().clamp(0, maxIdx);
      final pStart = sampleAt(s.t0);
      final pEnd = sampleAt(s.t1);
      final hp = Path()..moveTo(pStart.dx, pStart.dy);
      for (var i = iFirst; i <= iLast; i++) {
        hp.lineTo(pts[i].dx, pts[i].dy);
      }
      hp.lineTo(pEnd.dx, pEnd.dy);
      c.drawPath(hp, _trailStroke(accent.withValues(alpha: 0.75), 1.8));
    }
  }

  // Tangent stems & knobs on curved or hovered segments.
  final stemPaint = _trailStroke(accent.withValues(alpha: 0.52), 1.0);
  for (final s in segments) {
    final ov = liveOverride?[s.index];
    final curved = ov != null
        ? (ov.d0.distanceSquared > 1e-8 || ov.d1.distanceSquared > 1e-8)
        : s.isCurved;
    if (!curved && hoverSeg != s.index) continue;
    final p0s = v.toScreen(s.p0), p1s = v.toScreen(s.p1);
    final hOut = v.toScreen(trailHandleOutComp(s, pt, override: ov));
    final hIn = v.toScreen(trailHandleInComp(s, pt, override: ov));
    c.drawLine(p0s, hOut, stemPaint);
    c.drawLine(p1s, hIn, stemPaint);
    final outHot = activeGrip == '${s.index}:out';
    final inHot = activeGrip == '${s.index}:in';
    c.drawCircle(
      hOut,
      outHot ? 4.2 : 3.5,
      Paint()..color = outHot ? accent : DarkGrey.g100,
    );
    c.drawCircle(hOut, outHot ? 4.2 : 3.5, _trailStroke(accent, 1.25));
    c.drawCircle(
      hIn,
      inHot ? 4.2 : 3.5,
      Paint()..color = inHot ? accent : DarkGrey.g100,
    );
    c.drawCircle(hIn, inHot ? 4.2 : 3.5, _trailStroke(accent, 1.25));
  }

  if (keyPoints.isNotEmpty) {
    void drawDiamond(Offset o, double r, {required bool filled}) {
      final d = Path()
        ..moveTo(o.dx, o.dy - r)
        ..lineTo(o.dx + r, o.dy)
        ..lineTo(o.dx, o.dy + r)
        ..lineTo(o.dx - r, o.dy)
        ..close();
      c.drawPath(d, Paint()..color = filled ? accent : DarkGrey.g100);
      c.drawPath(d, _trailStroke(accent, 1.25));
    }

    for (var i = 0; i < keyPoints.length; i++) {
      drawDiamond(
        v.toScreen(keyPoints[i]),
        4.0,
        filled: i == keyPoints.length - 1,
      );
    }
  } else if (points.length >= 2) {
    c.drawCircle(
      v.toScreen(points.first),
      2.2,
      _trailStroke(accent.withValues(alpha: .65), 1.1),
    );
    c.drawCircle(
      v.toScreen(points.last),
      2.4,
      Paint()..color = accent.withValues(alpha: .8),
    );
  }
}
