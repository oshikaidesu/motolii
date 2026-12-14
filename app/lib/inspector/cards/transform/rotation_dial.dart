// 3D rotation trackball (inner sphere = X/Y tilt) and outer ring (Z roll) for the Transform preview.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/cards/transform/transform_layout.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';

const _rotateId = '${InspectorKey.valuePrefix}rotate';
const _rotateXId = '${InspectorKey.valuePrefix}rotate_x';
const _rotateYId = '${InspectorKey.valuePrefix}rotate_y';

/// Which part of the rotation dial the pointer is targeting.
enum RotationPart { sphere, ring }

/// Geometry and drag math for the 3D rotation dial: inner sphere tilts X/Y, outer ring rolls Z.
class RotationDialLayout {
  const RotationDialLayout(
    this.size,
    this.values, {
    this.hasX = true,
    this.hasY = true,
    this.hasZ = true,
  });

  final Size size;
  final Map<String, double> values;
  final bool hasX, hasY, hasZ;

  double get rx => values[_rotateXId] ?? 0;
  double get ry => values[_rotateYId] ?? 0;
  double get rz => values[_rotateId] ?? 0;
  bool get hasSphere => hasX || hasY;

  Offset get center => size.center(Offset.zero);
  double get outerR => math.min(size.height * 0.45, 48.0);
  double get sphereR => outerR * 0.67;
  double get ringR => (outerR + sphereR) * 0.5;
  double get zRad => rz * math.pi / 180;

  /// Position of the Z-rotation knob on the outer ring (12 o'clock = 0°).
  Offset get zKnob => center + Offset(math.sin(zRad), -math.cos(zRad)) * ringR;

  /// Projects a unit-sphere point `(x, y, z)` (+Y up, +Z toward viewer) through `R_y * R_x`
  /// and optionally screen-clockwise `R_z` to match `place.cpp`.
  ({Offset pos, double z}) project(
    double x,
    double y,
    double z, {
    bool applyZ = true,
    double radiusScale = 1.0,
    bool perspective = false,
  }) {
    final ax = rx * math.pi / 180;
    final ay = ry * math.pi / 180;
    final cx = math.cos(ax), sx = math.sin(ax);
    final cy = math.cos(ay), sy = math.sin(ay);
    final y1 = y * cx - z * sx;
    final z1 = y * sx + z * cx;
    final x2 = x * cy + z1 * sy;
    final z2 = -x * sy + z1 * cy;
    var px = x2;
    var py = -y1;
    if (applyZ) {
      final az = zRad;
      final cz = math.cos(az), sz = math.sin(az);
      final rxp = px * cz - py * sz;
      final ryp = px * sz + py * cz;
      px = rxp;
      py = ryp;
    }
    final scale = perspective ? 3.2 / math.max(1.2, 3.2 - z2) : 1.0;
    return (
      pos: center + Offset(px, py) * (sphereR * radiusScale * scale),
      z: z2,
    );
  }

  /// Front-facing pole `(0, 0, +1)` tilted by X and Y only, showing current sphere orientation.
  ({Offset pos, double z}) get frontPole => project(0, 0, 1, applyZ: false);

  /// Hit test: outer Z knob first, then inner sphere, then outer ring band.
  RotationPart? pick(Offset p) {
    if (hasZ && (p - zKnob).distance <= 9.5) return RotationPart.ring;
    final d = (p - center).distance;
    if (hasSphere && d <= sphereR + 1.5) return RotationPart.sphere;
    if (hasZ && d >= sphereR - 1.5 && d <= outerR + 6.0) {
      return RotationPart.ring;
    }
    return null;
  }

  /// Computes updated rotation values for a pointer step from [last] to [now].
  Map<String, double> drag(
    RotationPart part, {
    required Offset last,
    required Offset now,
    required Map<String, double> current,
    required double rate,
  }) {
    double cur(String id) => current[id] ?? 0;
    switch (part) {
      case RotationPart.sphere:
        final step = now - last;
        final sens = 180.0 / math.max(24.0, sphereR * 1.4) * rate;
        return {
          if (hasX) _rotateXId: cur(_rotateXId) + step.dy * sens,
          if (hasY) _rotateYId: cur(_rotateYId) + step.dx * sens,
        };
      case RotationPart.ring:
        final a = (now - center).direction - (last - center).direction;
        final delta =
            math.atan2(math.sin(a), math.cos(a)) * 180 / math.pi * rate;
        return {if (hasZ) _rotateId: cur(_rotateId) + delta};
    }
  }

  /// Resets the double-clicked part to 0°.
  Map<String, double> reset(RotationPart part) => switch (part) {
    RotationPart.sphere => {if (hasX) _rotateXId: 0, if (hasY) _rotateYId: 0},
    RotationPart.ring => {if (hasZ) _rotateId: 0},
  };
}

/// Paints the 3D rotation trackball (sphere + oriented plate) inside the outer Z-rotation ring.
class RotationDialPainter extends CustomPainter {
  const RotationDialPainter(
    this.g, {
    required this.activePart,
    required this.rowHot,
  });

  final RotationDialLayout g;
  final RotationPart? activePart;
  final bool rowHot;

  static const _plateOutline = [
    Offset(-0.46, 0.34),
    Offset(0.18, 0.34),
    Offset(0.46, 0.10),
    Offset(0.46, -0.34),
    Offset(-0.46, -0.34),
  ];

  static const _cornerCut = [
    Offset(0.18, 0.34),
    Offset(0.46, 0.34),
    Offset(0.46, 0.10),
  ];

  Paint _stroke(Color color, [double width = 1]) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round;

  Paint _fill(Color color) => Paint()..color = color;

  void _paintOuterRing(Canvas c, Color rotColor) {
    final ringOn = activePart == RotationPart.ring;
    final dimmed = activePart == RotationPart.sphere;
    final alpha = dimmed ? 0.35 : 1.0;

    c.drawCircle(g.center, g.outerR, _fill(ringOn ? Grey.g15 : Grey.g10));
    c.drawCircle(
      g.center,
      g.outerR,
      _stroke(
        (ringOn || rowHot ? rotColor : Grey.g38).withValues(
          alpha: alpha * (ringOn ? 0.85 : 0.7),
        ),
        ringOn ? 1.4 : 1.0,
      ),
    );

    // 24 precision dial ticks around the Z ring; cardinal angles stand slightly longer.
    const ticks = 24;
    for (var i = 0; i < ticks; i++) {
      final a = i * math.pi * 2 / ticks - math.pi / 2;
      final cardinal = i % 6 == 0;
      final r0 = g.outerR - (cardinal ? 5.5 : 3.2);
      final r1 = g.outerR - 1.0;
      final dir = Offset(math.cos(a), math.sin(a));
      c.drawLine(
        g.center + dir * r0,
        g.center + dir * r1,
        _stroke(
          (cardinal ? Grey.g56 : Grey.g26).withValues(alpha: alpha),
          cardinal ? 1.2 : 0.9,
        ),
      );
    }

    if (!g.hasZ) return;

    // Sweep arc from 12 o'clock to the current Z angle.
    final sweep = g.zRad.clamp(-math.pi * 2, math.pi * 2);
    if (sweep.abs() > 0.01) {
      c.drawArc(
        Rect.fromCircle(center: g.center, radius: g.ringR),
        -math.pi / 2,
        sweep,
        false,
        _stroke(
          rotColor.withValues(alpha: (ringOn ? 0.85 : 0.45) * alpha),
          2.0,
        ),
      );
    }

    // Z knob handle on the ring.
    final knobR = ringOn ? 5.2 : 4.2;
    c.drawCircle(
      g.zKnob,
      knobR + 1.2,
      _fill(Grey.g07.withValues(alpha: alpha)),
    );
    c.drawCircle(g.zKnob, knobR, _fill(rotColor.withValues(alpha: alpha)));
    if (ringOn) {
      c.drawCircle(g.zKnob, 1.6, _fill(Grey.g100));
    }
  }

  void _paintGreatCircle(Canvas c, Color color, double alpha, bool meridian) {
    const steps = 32;
    for (var i = 0; i < steps; i++) {
      final a0 = i * math.pi * 2 / steps;
      final a1 = (i + 1) * math.pi * 2 / steps;
      final p0 = meridian
          ? g.project(0, math.sin(a0), math.cos(a0), applyZ: false)
          : g.project(math.sin(a0), 0, math.cos(a0), applyZ: false);
      final p1 = meridian
          ? g.project(0, math.sin(a1), math.cos(a1), applyZ: false)
          : g.project(math.sin(a1), 0, math.cos(a1), applyZ: false);
      final front = (p0.z + p1.z) >= 0;
      c.drawLine(
        p0.pos,
        p1.pos,
        _stroke(
          color.withValues(alpha: alpha * (front ? 0.48 : 0.14)),
          front ? 1.0 : 0.75,
        ),
      );
    }
  }

  void _paintPlate(Canvas c, double alpha) {
    final frontNormal = g.project(0, 0, 1, applyZ: false).z;
    final backFacing = frontNormal < 0;
    final pts = [
      for (final p in _plateOutline)
        g.project(p.dx, p.dy, 0, applyZ: true, perspective: true).pos,
    ];
    final body = Path()..addPolygon(pts, true);
    final baseColor = backFacing
        ? Color.lerp(TransformZone.move.color, Grey.g15, 0.65)!
        : TransformZone.move.color;
    final glowColor = backFacing
        ? Color.lerp(InspectorSkin.transformGlow, Grey.g26, 0.7)!
        : Color.lerp(baseColor, InspectorSkin.transformGlow, 0.5)!;
    c.drawPath(
      body,
      Paint()
        ..shader = LinearGradient(
          colors: [
            baseColor.withValues(alpha: alpha),
            glowColor.withValues(alpha: alpha),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ).createShader(body.getBounds()),
    );
    c.drawPath(
      body,
      _stroke(
        (backFacing ? Grey.g44 : Grey.g100).withValues(alpha: alpha * 0.45),
        0.9,
      ),
    );
    final cut = Path()
      ..addPolygon([
        for (final p in _cornerCut)
          g.project(p.dx, p.dy, 0, applyZ: true, perspective: true).pos,
      ], true);
    c.drawPath(
      cut,
      _fill((backFacing ? Grey.g44 : Accent.fill).withValues(alpha: alpha)),
    );
  }

  void _paintSphere(Canvas c, Color rotColor) {
    final sphereOn = activePart == RotationPart.sphere;
    final dimmed = activePart == RotationPart.ring;
    final alpha = dimmed ? 0.38 : 1.0;

    final sphereRect = Rect.fromCircle(center: g.center, radius: g.sphereR);
    c.drawCircle(
      g.center,
      g.sphereR,
      Paint()
        ..shader = RadialGradient(
          center: const Alignment(-0.35, -0.35),
          radius: 1.05,
          colors: [
            (sphereOn ? Grey.g26 : Grey.g15).withValues(alpha: 0.95),
            Grey.g07,
          ],
        ).createShader(sphereRect),
    );

    if (g.hasSphere) {
      c.save();
      c.clipPath(Path()..addOval(sphereRect));
      _paintGreatCircle(c, axisX, alpha, true);
      _paintGreatCircle(c, axisY, alpha, false);
      c.restore();
    }

    _paintPlate(c, alpha);

    // Front orientation dot on the sphere surface.
    if (g.hasSphere) {
      final pole = g.frontPole;
      final dotColor = rotColor.withValues(alpha: alpha);
      if ((pole.pos - g.center).distance > 2.0) {
        c.drawLine(
          g.center,
          pole.pos,
          _stroke(dotColor.withValues(alpha: alpha * 0.4), 1.0),
        );
      }
      if (pole.z >= 0) {
        c.drawCircle(pole.pos, sphereOn ? 4.0 : 3.2, _fill(dotColor));
      } else {
        c.drawCircle(pole.pos, 3.2, _stroke(dotColor, 1.4));
      }
    }

    c.drawCircle(
      g.center,
      g.sphereR,
      _stroke(
        (sphereOn
                ? rotColor
                : (rowHot ? rotColor.withValues(alpha: 0.6) : Grey.g38))
            .withValues(alpha: alpha),
        sphereOn ? 1.4 : 1.0,
      ),
    );
  }

  void _paintActiveTag(Canvas c, Size size) {
    if (activePart == null) return;
    final text = activePart == RotationPart.sphere ? 'X · Y' : 'Z';
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyles.micro(Grey.g63)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, Offset(size.width - tp.width - 8, size.height - tp.height - 6));
  }

  @override
  void paint(Canvas c, Size size) {
    c.save();
    c.clipRect(Offset.zero & size);
    c.drawRect(Offset.zero & size, _fill(Grey.g07));
    final rotColor = TransformZone.rotate.color;
    _paintOuterRing(c, rotColor);
    _paintSphere(c, rotColor);
    _paintActiveTag(c, size);
    c.restore();
  }

  @override
  bool shouldRepaint(RotationDialPainter old) =>
      !mapEquals(old.g.values, g.values) ||
      old.g.size != g.size ||
      old.activePart != activePart ||
      old.rowHot != rowHot;
}
