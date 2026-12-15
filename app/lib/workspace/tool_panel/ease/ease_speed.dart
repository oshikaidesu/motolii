// Analytic & finite-difference speed curves, Speed-mode Bezier handle inverse
// mapping, physical unit badges, and multi-property sibling velocity overlays.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/easing/ease_text.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/state/ease/ease_reads.dart' show easeKeysAt;
import 'package:motolii/workspace/state/layer.dart' show Lane;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show
        layerEasingAt,
        layerKeyTimes,
        layerKeyValues,
        layerReading,
        propertyLook;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_tool.dart' show EaseSpan;

const double speedMaxClamp = 12.0;

/// One sampled point along an easing's dimensionless velocity curve `|f'(u)|`.
typedef SpeedSample = ({double u, double speed, bool negative});

/// Evaluated speed curve of an [Ease] over `u in [0, 1]`.
class SpeedCurve {
  const SpeedCurve({
    required this.samples,
    required this.peakU,
    required this.peakSpeed,
    required this.maxY,
  });

  final List<SpeedSample> samples;
  final double peakU;
  final double peakSpeed;
  final double maxY;
}

/// Overlay curve for one sibling animated property on the same layer.
class SiblingVelocity {
  const SiblingVelocity({
    required this.name,
    required this.shortLabel,
    required this.color,
    required this.points,
    required this.peakU,
    required this.peakSpeed,
  });

  final String name;
  final String shortLabel;
  final Color color;
  final List<Offset> points;
  final double peakU;
  final double peakSpeed;

  @override
  bool operator ==(Object other) =>
      other is SiblingVelocity &&
      other.name == name &&
      other.shortLabel == shortLabel &&
      other.color == color &&
      other.peakU == peakU &&
      other.peakSpeed == peakSpeed &&
      other.points.length == points.length;

  @override
  int get hashCode =>
      Object.hash(name, shortLabel, color, peakU, peakSpeed, points.length);
}

/// Physical speed scaling for the edited span (`null` means show dimensionless `×`).
class SpeedScale {
  const SpeedScale({required this.factor, required this.unit});

  final double factor;
  final String unit;

  String format(double dimensionlessSpeed) {
    final v = dimensionlessSpeed * factor;
    if (v >= 100) return '${v.round()} $unit';
    if (v >= 10) return '${v.toStringAsFixed(1)} $unit';
    return '${v.toStringAsFixed(2)} $unit';
  }
}

bool _isPureBezier(Ease e) =>
    e.kind == EaseKind.bezier &&
    !easeOther(e) &&
    e.live == null &&
    e.drawn == null;

double _bezierSlopeAtS(double x1, double y1, double x2, double y2, double s) {
  double dx(double t) {
    final inv = 1.0 - t;
    return 3.0 * inv * inv * x1 +
        6.0 * inv * t * (x2 - x1) +
        3.0 * t * t * (1.0 - x2);
  }

  double dy(double t) {
    final inv = 1.0 - t;
    return 3.0 * inv * inv * y1 +
        6.0 * inv * t * (y2 - y1) +
        3.0 * t * t * (1.0 - y2);
  }

  var dxd = dx(s);
  var dyd = dy(s);
  if (dxd.abs() < 1e-4) {
    // Handle degenerate tangent at endpoints (e.g. Linear (0,0)-(1,1) where X'(0)=Y'(0)=0).
    if (dyd.abs() < 1e-4) {
      final probe = s < 0.5 ? math.min(1.0, s + 1e-3) : math.max(0.0, s - 1e-3);
      dxd = dx(probe);
      dyd = dy(probe);
    }
    if (dxd.abs() < 1e-4) {
      if (dyd.abs() < 1e-4) return 1.0;
      return dyd < 0 ? -speedMaxClamp : speedMaxClamp;
    }
  }
  return (dyd / dxd).clamp(-speedMaxClamp, speedMaxClamp);
}

/// Evaluates the velocity curve `|f'(u)|` for any [Ease] (exact parametric
/// derivative for Cubic Bezier, central difference for non-Bezier/stacked).
SpeedCurve evaluateEaseSpeed(Ease e, {int steps = 256}) {
  if (e.kind == EaseKind.hold) {
    return SpeedCurve(
      samples: [
        for (var i = 0; i <= 16; i++)
          (u: i / 16.0, speed: 0.0, negative: false),
      ],
      peakU: 0.5,
      peakSpeed: 0.0,
      maxY: 2.0,
    );
  }

  final samples = <SpeedSample>[];
  var peakU = 0.5;
  var peakSpeed = 0.0;

  if (_isPureBezier(e)) {
    final x1 = e.p1.dx.clamp(0.0, 1.0), y1 = e.p1.dy;
    final x2 = e.p2.dx.clamp(0.0, 1.0), y2 = e.p2.dy;
    for (var i = 0; i <= steps; i++) {
      final s = i / steps;
      final inv = 1.0 - s;
      final u = (3.0 * inv * inv * s * x1 + 3.0 * inv * s * s * x2 + s * s * s)
          .clamp(0.0, 1.0);
      final signed = _bezierSlopeAtS(x1, y1, x2, y2, s);
      final spd = signed.abs();
      samples.add((u: u, speed: spd, negative: signed < -1e-4));
      if (spd > peakSpeed) {
        peakSpeed = spd;
        peakU = u;
      }
    }
  } else {
    const h = 1.0 / 512.0;
    for (var i = 0; i <= steps; i++) {
      final u = i / steps;
      final u0 = math.max(0.0, u - h);
      final u1 = math.min(1.0, u + h);
      final du = math.max(1e-6, u1 - u0);
      final signed = ((e.at(u1) - e.at(u0)) / du).clamp(
        -speedMaxClamp,
        speedMaxClamp,
      );
      final spd = signed.abs();
      samples.add((u: u, speed: spd, negative: signed < -1e-4));
      if (spd > peakSpeed) {
        peakSpeed = spd;
        peakU = u;
      }
    }
  }

  final maxY = math.max(2.0, peakSpeed * 1.18);
  return SpeedCurve(
    samples: samples,
    peakU: peakU,
    peakSpeed: peakSpeed,
    maxY: maxY,
  );
}

/// Returns the `(outgoing, incoming)` Speed-mode handle coordinates `(u, speed)`
/// for a pure Bezier [e], or `null` for non-Bezier/stacked easings.
({Offset outHandle, Offset inHandle})? speedHandlesFor(Ease e) {
  if (!_isPureBezier(e)) return null;
  final x1 = e.p1.dx.clamp(0.0, 1.0);
  final v0 = x1 > 1e-4
      ? (e.p1.dy / x1).clamp(-speedMaxClamp, speedMaxClamp)
      : (e.p1.dy.abs() < 1e-4 ? 1.0 : speedMaxClamp);
  final x2 = e.p2.dx.clamp(0.0, 1.0);
  final dx2 = 1.0 - x2;
  final v1 = dx2 > 1e-4
      ? ((1.0 - e.p2.dy) / dx2).clamp(-speedMaxClamp, speedMaxClamp)
      : ((1.0 - e.p2.dy).abs() < 1e-4 ? 1.0 : speedMaxClamp);
  return (
    outHandle: Offset(x1, v0.abs().clamp(0.0, speedMaxClamp)),
    inHandle: Offset(x2, v1.abs().clamp(0.0, speedMaxClamp)),
  );
}

/// Exact closed-form 1-to-1 inverse map from Speed-mode handle `(u, v)` to Bezier `(p1, p2)`.
Ease easeFromSpeedHandle(
  Ease base, {
  required bool outgoing,
  required double u,
  required double v,
  bool mirror = false,
  bool allowOvershoot = false,
}) {
  final mag = v.abs() < 0.04 ? 0.0 : v.clamp(0.0, speedMaxClamp);
  final minY = allowOvershoot ? -2.5 : 0.0;
  final maxY = allowOvershoot ? 3.5 : 1.0;
  if (outgoing) {
    final sgn = (allowOvershoot && base.p1.dy < -1e-4) ? -1.0 : 1.0;
    final x1 = u.clamp(0.01, 1.0);
    final y1 = (sgn * mag * x1).clamp(minY, maxY);
    final p1 = Offset(x1, y1);
    if (mirror) {
      final x2 = (1.0 - x1).clamp(0.0, 0.99);
      final y2 = (1.0 - sgn * mag * (1.0 - x2)).clamp(minY, maxY);
      return base.withHandles(p1, Offset(x2, y2));
    }
    return base.withHandles(p1, base.p2);
  } else {
    final sgn = (allowOvershoot && base.p2.dy > 1.0 + 1e-4) ? -1.0 : 1.0;
    final x2 = u.clamp(0.0, 0.99);
    final y2 = (1.0 - sgn * mag * (1.0 - x2)).clamp(minY, maxY);
    final p2 = Offset(x2, y2);
    if (mirror) {
      final x1 = (1.0 - x2).clamp(0.01, 1.0);
      final y1 = (sgn * mag * x1).clamp(minY, maxY);
      return base.withHandles(Offset(x1, y1), p2);
    }
    return base.withHandles(base.p1, p2);
  }
}

/// Direct speed bell-curve body drag: horizontal shifts peak timing, vertical
/// tightens/widens influence (sharpening or flattening the velocity peak).
Ease easeFromSpeedBodyDrag(
  Ease start,
  double du,
  double dv, {
  bool allowOvershoot = false,
}) {
  final minY = allowOvershoot ? -2.5 : 0.0;
  final maxY = allowOvershoot ? 3.5 : 1.0;
  final tighten = dv * 0.40;
  final x1 = (start.p1.dx + du + tighten).clamp(0.01, 0.98);
  final x2 = (start.p2.dx + du - tighten).clamp(0.02, 0.99);
  final s0 = start.p1.dx > 1e-4
      ? (start.p1.dy / start.p1.dx).clamp(-speedMaxClamp, speedMaxClamp)
      : (start.p1.dy.abs() < 1e-4 ? 1.0 : start.p1.dy.sign * speedMaxClamp);
  final dx2 = 1.0 - start.p2.dx;
  final s1 = dx2 > 1e-4
      ? ((1.0 - start.p2.dy) / dx2).clamp(-speedMaxClamp, speedMaxClamp)
      : ((1.0 - start.p2.dy).abs() < 1e-4
            ? 1.0
            : (1.0 - start.p2.dy).sign * speedMaxClamp);
  final y1 = (s0 * x1).clamp(minY, maxY);
  final y2 = (1.0 - s1 * (1.0 - x2)).clamp(minY, maxY);
  return start.withHandles(Offset(x1, y1), Offset(x2, y2));
}

/// Formats the peak speed badge (`640 px/s @ 42%` or `2.4× @ 42%`).
String formatSpeedPeakBadge(
  double peakU,
  double peakSpeed, {
  SpeedScale? scale,
}) {
  final pct = (peakU * 100.0).round().clamp(0, 100);
  if (scale != null) return '${scale.format(peakSpeed)} @ $pct%';
  return '${peakSpeed.toStringAsFixed(1)}× @ $pct%';
}

/// Resolves real physical speed scale when editing a single property span.
SpeedScale? speedScaleForSpan(WorkspaceController ws, EaseSpan? span) {
  if (span == null || !projectOpen(ws)) return null;
  final fps = ws.composition.frameRate;
  final dt = (span.to - span.from) / math.max(1.0, fps);
  if (dt <= 1e-4) return null;
  final edited = _editedProperties(ws, span);
  if (edited.length != 1) return null;
  final prop = edited.first;
  final times = layerKeyTimes(ws, span.layer.id, prop);
  final vals = layerKeyValues(ws, span.layer.id, prop);
  final i0 = times.indexWhere((s) => (s * fps).round() == span.from);
  final i1 = times.indexWhere((s) => (s * fps).round() == span.to);
  if (i0 < 0 || i1 < 0 || i0 >= vals.length || i1 >= vals.length) return null;
  final dv = (vals[i1] - vals[i0]).abs();
  if (dv < 1e-5) return null;
  final (readScale, _) = layerReading(ws, span.layer.id, prop);
  final look = propertyLook(ws, prop);
  final rawUnit = look?.unit ?? '';
  final unit = switch (rawUnit) {
    'px' || '°' || '%' => '$rawUnit/s',
    _ when prop == 'x' || prop == 'y' || prop == 'z' => 'px/s',
    _ when prop.startsWith('rotate') => '°/s',
    _ when prop.startsWith('scale') || prop == 'opacity' => '%/s',
    _ => '/s',
  };
  final displayScale = readScale.abs() > 1e-6 ? readScale.abs() : 1.0;
  return SpeedScale(factor: (dv * displayScale) / dt, unit: unit);
}

Set<String> _editedProperties(WorkspaceController ws, EaseSpan span) {
  if (ws.stretches.isNotEmpty) {
    return {for (final s in ws.stretches) s.name};
  }
  final picked = {
    for (final k in ws.keys)
      if (k.layer == span.layer.id && k.property != null) k.property!,
  };
  if (picked.isNotEmpty) return picked;
  return easeKeysAt(ws, span.layer.id, span.from).keys.toSet();
}

const _priorityProps = [
  'x',
  'y',
  'z',
  'rotate',
  'rotate_z',
  'scale_x',
  'scale_y',
  'opacity',
];

String _shortPropLabel(Lane lane) => switch (lane.name) {
  'x' => 'Pos X',
  'y' => 'Pos Y',
  'z' => 'Pos Z',
  'rotate' || 'rotate_z' => 'Rot',
  'rotate_x' => 'Rot X',
  'rotate_y' => 'Rot Y',
  'scale_x' => 'Scale X',
  'scale_y' => 'Scale Y',
  'scale_z' => 'Scale Z',
  'opacity' => 'Opac',
  _ => lane.label.length > 7 ? lane.label.substring(0, 7) : lane.label,
};

/// Computes up to 4 normalized sibling velocity curves from other animated
/// properties on the same layer overlapping `[span.from, span.to]`.
List<SiblingVelocity> siblingVelocityOverlays(
  WorkspaceController ws,
  EaseSpan? span, {
  int maxCount = 4,
}) {
  if (span == null) return const [];
  final fps = ws.composition.frameRate;
  final t0 = span.from / math.max(1.0, fps);
  final t1 = span.to / math.max(1.0, fps);
  if (t1 <= t0 + 1e-5) return const [];

  final edited = projectOpen(ws)
      ? _editedProperties(ws, span)
      : {
          for (final s in ws.stretches) s.name,
          for (final k in ws.keys)
            if (k.layer == span.layer.id && k.property != null) k.property!,
        };

  final candidates = <Lane>[
    for (final lane in span.layer.lanes)
      if (lane.at.length >= 2 &&
          !edited.contains(lane.name) &&
          lane.at.first < t1 - 1e-4 &&
          lane.at.last > t0 + 1e-4)
        lane,
  ];
  candidates.sort((a, b) {
    final ia = _priorityProps.indexOf(a.name);
    final ib = _priorityProps.indexOf(b.name);
    final pa = ia < 0 ? 99 : ia;
    final pb = ib < 0 ? 99 : ib;
    return pa.compareTo(pb);
  });

  final out = <SiblingVelocity>[];
  const samplesN = 96;
  const paletteSlots = [1, 4, 7, 10];
  for (final lane in candidates) {
    if (out.length >= maxCount) break;
    final segEases = <int, Ease>{};
    if (projectOpen(ws)) {
      for (var s = 0; s + 1 < lane.at.length; s++) {
        if (lane.at[s + 1] < t0 - 1e-4 || lane.at[s] > t1 + 1e-4) continue;
        segEases[s] = heard(
          layerEasingAt(ws, span.layer.id, lane.name, lane.at[s]),
        );
      }
    }
    final pts = <Offset>[];
    var peakU = 0.5, peakSpd = 0.0;
    for (var i = 0; i <= samplesN; i++) {
      final u = i / samplesN;
      final t = t0 + u * (t1 - t0);
      final spd = _laneSpeedAt(lane, t, segEases);
      pts.add(Offset(u, spd));
      if (spd > peakSpd) {
        peakSpd = spd;
        peakU = u;
      }
    }
    if (peakSpd < 1e-3) continue;
    final color = layerLabelColor(
      span.layer.id + out.length + 1,
      colorIndex: paletteSlots[out.length % paletteSlots.length],
      chosen: const {},
    );
    out.add(
      SiblingVelocity(
        name: lane.name,
        shortLabel: _shortPropLabel(lane),
        color: color,
        points: pts,
        peakU: peakU,
        peakSpeed: peakSpd,
      ),
    );
  }
  return out;
}

double _laneSpeedAt(Lane lane, double t, Map<int, Ease> segEases) {
  final at = lane.at;
  if (t < at.first - 1e-5 || t > at.last + 1e-5) return 0.0;
  var seg = -1;
  for (var i = 0; i + 1 < at.length; i++) {
    if (t >= at[i] - 1e-5 && t <= at[i + 1] + 1e-5) {
      seg = i;
      break;
    }
  }
  if (seg < 0) return 0.0;
  final dt = at[seg + 1] - at[seg];
  if (dt <= 1e-6) return 0.0;
  final u = ((t - at[seg]) / dt).clamp(0.0, 1.0);
  if (segEases[seg] case final e?) {
    if (e.kind == EaseKind.hold) return 0.0;
    const h = 1.0 / 256.0;
    final u0 = math.max(0.0, u - h);
    final u1 = math.min(1.0, u + h);
    return ((e.at(u1) - e.at(u0)) / math.max(1e-6, u1 - u0)).abs().clamp(
      0.0,
      speedMaxClamp,
    );
  }
  if (seg < lane.curves.length && lane.curves[seg].length >= 2) {
    final c = lane.curves[seg];
    const h = 1.0 / 64.0;
    final u0 = math.max(0.0, u - h);
    final u1 = math.min(1.0, u + h);
    return ((easeAlong(c, u1) - easeAlong(c, u0)) / math.max(1e-6, u1 - u0))
        .abs()
        .clamp(0.0, speedMaxClamp);
  }
  return 1.0;
}
