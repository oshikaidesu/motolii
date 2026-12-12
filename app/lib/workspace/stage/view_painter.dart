// The stage's painters: the view (guides, grid, boxes, handles and captions), the rulers, and a path's points.
import 'dart:math' as math;
import 'dart:ui' show PathOperation, PointMode;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/stage/camera_gestures.dart'
    show cameraFrameRollKnob;
import 'package:motolii/workspace/stage/selection_handles.dart';
import 'package:motolii/workspace/stage/stage_drag.dart' show SnapGap;
import 'package:motolii/workspace/stage/stage_tokens.dart';
import 'package:motolii/workspace/stage/stage_trail.dart' show StageTrailData;
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/layer.dart';

/// A stroke of [w] pixels in the colour [c].
Paint linePaint(Color c, [double w = 1]) => Paint()
  ..style = PaintingStyle.stroke
  ..strokeWidth = w
  ..strokeJoin = StrokeJoin.round
  ..color = c;

/// What one painter draws: everything (including the stand-in art), or one side of the engine's preview.
/// With the preview in the composition, [under] is what lies beneath it (surround, captions), [over] what lies above (grid, guides, selection).
enum ViewPart { all, under, over }

/// Paints what the stage shows around and over the preview: the surround and captions under it; the grid, safe
/// areas, guides, motion path, snap lines, camera gizmos and the selection with its handles over it.
class ViewPainter extends CustomPainter {
  ViewPainter(
    this.scene,
    this.v,
    this.sel,
    this.hover, {
    required this.grid,
    required this.safe,
    this.alpha = false,
    this.part = ViewPart.all,
    this.hasDesk = false,
    this.pivots = false,
    this.met = (null, null),
    this.gaps = const [],
    this.hideGizmos = false,
    this.keepCameraGizmos = false,
    this.trail,
    this.parent,
    this.grip,
    this.crop = const [],
    this.cameraTarget,
    this.cameraMode = false,
    this.editView = false,
    this.cameraOrbiting = false,
    this.cameraHover,
    this.falloffRing,
  });

  /// The layer ID the active camera is currently Z-targeting, drawn with lock-on brackets.
  final int? cameraTarget;

  /// True while Camera Mode is active: paints subtle viewfinder chrome and Z-target hover reticles.
  final bool cameraMode;

  /// True while Edit View (3D overview camera) is active: keeps the surround uniform without a static 2D comp cutout.
  final bool editView;

  /// True while actively orbiting in Camera Mode: paints a subtle virtual trackball circle.
  final bool cameraOrbiting;

  /// Hovered layer ID in Camera Mode (invited for 1-click Z-target lock-on).
  final int? cameraHover;

  /// Active proportional editing falloff circle during a path-point drag.
  final ({Offset center, double radius})? falloffRing;

  /// The handle being dragged. Only it is drawn, highlighted, until the drag ends.
  final String? grip;

  /// The selected image's crop, drawn as a bar on each side.
  final List<double> crop;

  /// Which part to paint: below the preview, above it, or all.
  final ViewPart part;

  /// True while the engine desk texture draws the pasteboard dim and 1px border.
  final bool hasDesk;

  /// Whether to show every layer's anchor point (Pivots).
  final bool pivots;

  /// The snap lines (x, y) the dragged layer sits on, or null on an axis with none.
  final (double?, double?) met;

  /// Equal-spacing smart guides active during a magnetic drag.
  final List<SnapGap> gaps;

  /// True while scrubbing an inspector parameter or playing so overlays/gizmos stay out of the way.
  final bool hideGizmos;

  /// Keeps camera gizmos visible during playback so camera motion stays readable in Edit View.
  final bool keepCameraGizmos;

  /// The selected layer's path over time in canvas coordinates, or null if it does not move or is not read yet.
  final StageTrailData? trail;

  /// The id of the selected layer's parent. Its frame is drawn grey
  final int? parent;
  final ArtScene scene;
  final StageViewport v;
  final int? sel, hover;
  final bool grid, safe, alpha;

  Path _boxPath(ArtBox b) =>
      Path()..addPolygon([for (final p in b.corners) v.toScreen(p)], true);

  @override
  void paint(Canvas c, Size size) {
    final comp = v.compositionRect;
    if (part != ViewPart.over) {
      c.drawRect(Offset.zero & size, Paint()..color = StageTokens.surround);
    }
    c.save();
    c.clipRect(v.area);
    if (part != ViewPart.over) {
      if (alpha) {
        _checkerboard(c, comp);
      } else if (hasDesk && !editView) {
        c.drawRect(comp, Paint()..color = DarkGrey.black);
      }
      // Crisp 1px composition boundary when the engine desk texture is not drawing it.
      if (!hasDesk) {
        c.drawRect(
          Rect.fromLTRB(
            comp.left.floorToDouble() - 0.5,
            comp.top.floorToDouble() - 0.5,
            comp.right.ceilToDouble() + 0.5,
            comp.bottom.ceilToDouble() + 0.5,
          ),
          linePaint(Grey.g26, 1.0),
        );
      }
    }
    if (part == ViewPart.under) {
      c.restore();
      return;
    }
    if (!hasDesk) {
      c.save();
      c.clipRect(comp);
      if (grid) _grid(c, comp);
      if (safe && scene.gizmos.isEmpty) _safe(c, comp);
      c.restore();
      _guides(c);
    }
    if (!hideGizmos && trail != null && trail!.points.length > 1) {
      final t = trail!;
      // Hairline path + time-sampled velocity dots (dense = slow, spaced = fast).
      // Keyframe diamonds are painted ONLY at real position-keyframe coordinates so
      // procedural paths (signals / each-group) never show fake diamonds at 0 keys.
      final pts = [for (final q in t.points) v.toScreen(q)];
      final accent = WindowTokens.accent;
      c.drawPoints(
        PointMode.polygon,
        pts,
        linePaint(accent.withValues(alpha: .28), 1.0),
      );
      final dot = Paint()..color = accent.withValues(alpha: .72);
      Offset? prev;
      for (var i = 1; i + 1 < pts.length; i += 2) {
        final p = pts[i];
        if (prev != null && (p - prev).distance < 5.0) continue;
        c.drawCircle(p, 1.5, dot);
        prev = p;
      }
      if (t.keyPoints.isNotEmpty) {
        void drawDiamond(Offset o, double r, {required bool filled}) {
          final d = Path()
            ..moveTo(o.dx, o.dy - r)
            ..lineTo(o.dx + r, o.dy)
            ..lineTo(o.dx, o.dy + r)
            ..lineTo(o.dx - r, o.dy)
            ..close();
          c.drawPath(d, Paint()..color = filled ? accent : DarkGrey.g100);
          c.drawPath(d, linePaint(accent, 1.25));
        }

        for (var i = 0; i < t.keyPoints.length; i++) {
          drawDiamond(
            v.toScreen(t.keyPoints[i]),
            4.0,
            filled: i == t.keyPoints.length - 1,
          );
        }
      } else {
        // Procedural path endpoint hint (subtle circle, never a keyframe diamond).
        c.drawCircle(
          pts.first,
          2.2,
          linePaint(accent.withValues(alpha: .65), 1.1),
        );
        c.drawCircle(
          pts.last,
          2.4,
          Paint()..color = accent.withValues(alpha: .8),
        );
      }
    }
    if (!hasDesk) {
      if (met.$1 case final x?) {
        c.drawLine(
          Offset(v.toScreen(Offset(x, 0)).dx, v.area.top),
          Offset(v.toScreen(Offset(x, 0)).dx, v.area.bottom),
          linePaint(WindowTokens.accent),
        );
      }
      if (met.$2 case final y?) {
        c.drawLine(
          Offset(v.area.left, v.toScreen(Offset(0, y)).dy),
          Offset(v.area.right, v.toScreen(Offset(0, y)).dy),
          linePaint(WindowTokens.accent),
        );
      }
    }
    if (gaps.isNotEmpty) _drawGaps(c);
    if (hideGizmos) {
      if (keepCameraGizmos && !hasDesk) {
        for (final id in scene.gizmos.keys) {
          if (scene.layer(id)?.kind == LayerKind.camera) _gizmo(c, id);
        }
      }
      return c.restore();
    }
    // When the GPU desk texture is active, Skia Graphite draws every Stage gizmo
    // (grid, safe, guides, snap lines, pivots, parent, Boxcam, Z-target lock,
    // multi-select, lasso, path points, crop, hover, selection) in one GPU pass.
    // Flutter only paints falloff ring (and full fallback when `hasDesk == false`).
    if (hasDesk) {
      if (falloffRing case final ring? when ring.radius > 2) {
        c.drawCircle(
          ring.center,
          ring.radius,
          linePaint(WindowTokens.accent.withValues(alpha: .72), 1.1),
        );
      }
      return c.restore();
    }
    if (pivots) {
      for (final MapEntry(:key, :value) in scene.boxes.entries) {
        if (key == sel) continue;
        final a = v.toScreen(value.anchor);
        c.drawCircle(
          a,
          3.0,
          Paint()..color = DarkGrey.g100.withValues(alpha: .8),
        );
        c.drawCircle(a, 3.0, linePaint(Grey.g76, 1.1));
      }
    }
    // The selected layer's parent frame, in grey.
    if (ArtGeometry.boxOf(scene, parent) case final b?) {
      c.drawPath(_boxPath(b), linePaint(Grey.g63, 1));
    }
    for (final id in scene.gizmos.keys) {
      _gizmo(c, id);
    }
    if (cameraMode && scene.gizmos.isEmpty) {
      final frame = [
        comp.topLeft,
        comp.topRight,
        comp.bottomRight,
        comp.bottomLeft,
      ];
      _drawBoxcamFrame(c, frame, comp.center, picked: true);
    }
    if (ArtGeometry.boxOf(scene, cameraTarget) case final b?) {
      _lockBrackets(c, b);
    }
    if (cameraMode &&
        cameraHover != null &&
        cameraHover != cameraTarget &&
        ArtGeometry.boxOf(scene, cameraHover) != null) {
      _hoverReticle(c, ArtGeometry.boxOf(scene, cameraHover)!);
    }
    if (falloffRing case final ring? when ring.radius > 2) {
      c.drawCircle(
        ring.center,
        ring.radius,
        linePaint(WindowTokens.accent.withValues(alpha: .72), 1.1),
      );
    }
    if (cameraMode && scene.gizmos.isEmpty) {
      return c.restore();
    }
    if (ArtGeometry.boxOf(scene, hover) case final b?) {
      c.drawPath(
        _boxPath(b),
        linePaint(layerLabelColor(hover!).withValues(alpha: .85), 1.0),
      );
    }
    if (ArtGeometry.boxOf(scene, sel) case final b?) {
      final l = scene.layer(sel)!;
      _selection(c, b, l);
    }
    c.restore();
  }

  void _grid(Canvas c, Rect comp) {
    final p = linePaint(StageTokens.overlay);
    for (var i = 1; i < 12; i++) {
      final x = comp.left + comp.width * i / 12;
      c.drawLine(Offset(x, comp.top), Offset(x, comp.bottom), p);
    }
    for (var j = 1; j < 7; j++) {
      final y = comp.top + comp.height * j / 7;
      c.drawLine(Offset(comp.left, y), Offset(comp.right, y), p);
    }
  }

  void _safe(Canvas c, Rect comp) {
    final p = linePaint(StageTokens.safe);
    c.drawRect(
      Rect.fromCenter(
        center: comp.center,
        width: comp.width * .9,
        height: comp.height * .9,
      ),
      linePaint(StageTokens.overlay),
    );
    final t = Rect.fromCenter(
          center: comp.center,
          width: comp.width * .8,
          height: comp.height * .8,
        ),
        k = comp.width * .03;
    for (final (o, dx, dy) in [
      (t.topLeft, 1.0, 1.0),
      (t.topRight, -1.0, 1.0),
      (t.bottomRight, -1.0, -1.0),
      (t.bottomLeft, 1.0, -1.0),
    ]) {
      c.drawPath(
        Path()
          ..moveTo(o.dx + dx * k, o.dy)
          ..lineTo(o.dx, o.dy)
          ..lineTo(o.dx, o.dy + dy * k),
        p,
      );
    }
    final m = comp.center;
    c.drawLine(m - const Offset(8, 0), m + const Offset(8, 0), p);
    c.drawLine(m - const Offset(0, 8), m + const Offset(0, 8), p);
  }

  void _guides(Canvas c) {
    final p = linePaint(StageTokens.guide);
    for (final gx in scene.guidesX) {
      final x = v.toScreen(Offset(gx, 0)).dx.roundToDouble() + .5;
      c.drawLine(Offset(x, v.area.top), Offset(x, v.area.bottom), p);
    }
    for (final gy in scene.guidesY) {
      final y = v.toScreen(Offset(0, gy)).dy.roundToDouble() + .5;
      c.drawLine(Offset(v.area.left, y), Offset(v.area.right, y), p);
    }
  }

  /// Draws equal-spacing smart guides (end ticks, connector line, and px badge)
  /// like Google Slides / Illustrator / Figma.
  void _drawGaps(Canvas c) {
    final accent = WindowTokens.accent;
    final stroke = linePaint(accent, 1.15);
    const cap = 4.5;
    for (final g in gaps) {
      final p0 = g.horizontal
          ? v.toScreen(Offset(g.from, g.at))
          : v.toScreen(Offset(g.at, g.from));
      final p1 = g.horizontal
          ? v.toScreen(Offset(g.to, g.at))
          : v.toScreen(Offset(g.at, g.to));
      final path = Path()
        ..moveTo(p0.dx, p0.dy)
        ..lineTo(p1.dx, p1.dy);
      if (g.horizontal) {
        path
          ..moveTo(p0.dx, p0.dy - cap)
          ..lineTo(p0.dx, p0.dy + cap)
          ..moveTo(p1.dx, p1.dy - cap)
          ..lineTo(p1.dx, p1.dy + cap);
      } else {
        path
          ..moveTo(p0.dx - cap, p0.dy)
          ..lineTo(p0.dx + cap, p0.dy)
          ..moveTo(p1.dx - cap, p1.dy)
          ..lineTo(p1.dx + cap, p1.dy);
      }
      c.drawPath(path, stroke);
      final mid = (p0 + p1) / 2;
      final label = '${g.size.round()}';
      final tp = lineText(label, TextStyles.micro(WindowTokens.onAccent).bold);
      final bw = tp.width + 8, bh = tp.height + 3;
      final rect = RRect.fromRectAndRadius(
        Rect.fromCenter(center: mid, width: bw, height: bh),
        Shape.r(3),
      );
      c.drawRRect(rect, Paint()..color = accent);
      tp.paint(c, Offset(mid.dx - tp.width / 2, mid.dy - tp.height / 2));
      tp.dispose();
    }
  }

  /// Draws a camera as a pure Boxcam frame: rectangular outline, subtle
  /// rule-of-thirds guides, centre dot, and (when selected) corner resize
  /// handles plus top roll knob.
  void _gizmo(Canvas c, int id) {
    final g = [
          for (final p in scene.gizmo(id)) p == null ? null : v.toScreen(p),
        ],
        picked = id == sel;
    if (g.length < 5) return;
    final frame = [g[0], g[1], g[2], g[3]].nonNulls.toList();
    _drawBoxcamFrame(c, frame, g[4], picked: picked);
  }

  void _drawBoxcamFrame(
    Canvas c,
    List<Offset> frame,
    Offset? look, {
    required bool picked,
  }) {
    final ink = picked ? WindowTokens.accent : Grey.g76;
    if (frame.length == 4) {
      c.drawPath(
        Path()..addPolygon(frame, true),
        linePaint(ink, picked ? 1.5 : 1.0),
      );
      final guide = linePaint(ink.withValues(alpha: .22), 1);
      for (final t in const [1 / 3, 2 / 3]) {
        c.drawLine(
          Offset.lerp(frame[0], frame[1], t)!,
          Offset.lerp(frame[3], frame[2], t)!,
          guide,
        );
        c.drawLine(
          Offset.lerp(frame[0], frame[3], t)!,
          Offset.lerp(frame[1], frame[2], t)!,
          guide,
        );
      }
      if (picked) {
        for (final p in frame) {
          final r = RRect.fromRectAndRadius(
            Rect.fromCenter(center: p, width: 6.5, height: 6.5),
            const Radius.circular(1.5),
          );
          c.drawRRect(r, Paint()..color = DarkGrey.g100);
          c.drawRRect(r, linePaint(ink, 1.25));
        }
        if (cameraFrameRollKnob(frame) case final knob?) {
          final topMid = (frame[0] + frame[1]) * .5;
          c.drawLine(topMid, knob, linePaint(ink, 1.0));
          c.drawCircle(knob, 3.5, Paint()..color = DarkGrey.g100);
          c.drawCircle(knob, 3.5, linePaint(ink, 1.25));
        }
      }
    }
    if (look != null) {
      c.drawCircle(look, 3.2, linePaint(ink, 1.25));
    }
  }

  /// Subtle Z-target lock-on corner brackets around the layer the camera currently tracks.
  void _lockBrackets(Canvas c, ArtBox b) {
    final pts = [for (final p in b.corners) v.toScreen(p)];
    if (pts.length != 4) return;
    final path = Path();
    for (var i = 0; i < 4; i++) {
      final p = pts[i];
      final prev = pts[(i + 3) % 4] - p;
      final next = pts[(i + 1) % 4] - p;
      final lp = math.min(12.0, prev.distance * .25);
      final ln = math.min(12.0, next.distance * .25);
      if (prev.distance < 1 || next.distance < 1) continue;
      final a = p + prev / prev.distance * lp;
      final d = p + next / next.distance * ln;
      path
        ..moveTo(a.dx, a.dy)
        ..lineTo(p.dx, p.dy)
        ..lineTo(d.dx, d.dy);
    }
    c.drawPath(path, linePaint(WindowTokens.toneCamera, 1.6));
  }

  /// Visual invitation reticle on a hovered layer in Camera Mode (click to Z-target).
  void _hoverReticle(Canvas c, ArtBox b) {
    final pts = [for (final p in b.corners) v.toScreen(p)];
    if (pts.length != 4) return;
    final cam = WindowTokens.toneCamera.withValues(alpha: .72);
    final path = Path();
    for (var i = 0; i < 4; i++) {
      final p = pts[i];
      final prev = pts[(i + 3) % 4] - p;
      final next = pts[(i + 1) % 4] - p;
      final lp = math.min(8.0, prev.distance * .18);
      final ln = math.min(8.0, next.distance * .18);
      if (prev.distance < 1 || next.distance < 1) continue;
      final a = p + prev / prev.distance * lp;
      final d = p + next / next.distance * ln;
      path
        ..moveTo(a.dx, a.dy)
        ..lineTo(p.dx, p.dy)
        ..lineTo(d.dx, d.dy);
    }
    c.drawPath(path, linePaint(cam, 1.15));
    final ctr = v.toScreen(b.c);
    c.drawCircle(ctr, 3.0, linePaint(cam, 1.15));
  }

  void _selection(Canvas c, ArtBox b, ArtLayer l) {
    final h = selectionHandles(
          v.toScreen,
          b,
          knob: l.kind != LayerKind.camera,
          crop: crop,
        ),
        pts = [for (var i = 0; i < 4; i++) h['corner $i']!];
    final lit = WindowTokens.accent.withValues(alpha: 1);
    c.drawPath(Path()..addPolygon(pts, true), linePaint(lit, 1.25));
    final top = v.toScreen(b.top);
    bool seen(String k) => grip == null || grip == k;
    if (h['turn'] case final knob? when seen('turn')) {
      c.drawLine(top, knob, linePaint(lit, 1.0));
      final big = grip == 'turn' ? 1.35 : 1.0;
      c.drawCircle(knob, 3.6 * big, Paint()..color = DarkGrey.g100);
      c.drawCircle(knob, 3.6 * big, linePaint(lit, 1.25));
    }
    // Google Slides-style clean white-filled corner handles with crisp 1.25px accent rim (no black border).
    for (final (i, p) in pts.indexed) {
      final key = 'corner $i';
      if (!seen(key)) continue;
      final size = grip == key ? StageTokens.handle + 2.0 : StageTokens.handle;
      final r = RRect.fromRectAndRadius(
        Rect.fromCenter(center: p, width: size, height: size),
        const Radius.circular(1.5),
      );
      c.drawRRect(r, Paint()..color = grip == key ? lit : DarkGrey.g100);
      c.drawRRect(r, linePaint(lit, 1.25));
    }
    // Slim edge-aligned pill side handles in the same clean style.
    for (var i = 0; i < 4; i++) {
      final key = 'side $i';
      if (h[key] case final s? when seen(key)) {
        final edge = i.isEven ? (pts[3] - pts[0]) : (pts[1] - pts[0]);
        final angle = math.atan2(edge.dy, edge.dx);
        final pillLen = grip == key ? 10.5 : 8.5;
        final pillThk = grip == key ? 4.0 : 3.5;
        c.save();
        c.translate(s.dx, s.dy);
        c.rotate(angle);
        final r = RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset.zero, width: pillLen, height: pillThk),
          const Radius.circular(1.6),
        );
        c.drawRRect(r, Paint()..color = grip == key ? lit : DarkGrey.g100);
        c.drawRRect(r, linePaint(lit, 1.25));
        c.restore();
      }
    }
    _own(c, h);
    final a = h['anchor']!;
    // Quiet minimal anchor ring at rest; expands to clean crosshair when dragging anchor.
    if (seen('anchor')) {
      if (grip == 'anchor') {
        c.drawCircle(a, 7.0, linePaint(lit, 1.25));
        for (final d in const [
          Offset(1, 0),
          Offset(-1, 0),
          Offset(0, 1),
          Offset(0, -1),
        ]) {
          c.drawLine(a + d * 3, a + d * 11, linePaint(lit, 1.15));
        }
      } else {
        c.drawCircle(
          a,
          3.2,
          Paint()..color = DarkGrey.g100.withValues(alpha: 0.85),
        );
        c.drawCircle(a, 3.2, linePaint(lit, 1.15));
      }
    }
  }

  /// Draws the selected layer's crop handles and dim mask.
  void _own(Canvas c, Map<String, Offset> h) {
    final lit = WindowTokens.accent.withValues(alpha: 1);
    bool seen(String k) => grip == null || grip == k;
    if (h['crop c0'] != null) {
      // Crop: the cut-away margin dimmed around the kept rectangle, as Google Slides shades a crop.
      final inner = Path()
        ..addPolygon([
          h['crop c0']!,
          h['crop c1']!,
          h['crop c2']!,
          h['crop c3']!,
        ], true);
      if (h['corner 0'] != null) {
        final outer = Path()
          ..addPolygon([
            h['corner 0']!,
            h['corner 1']!,
            h['corner 2']!,
            h['corner 3']!,
          ], true);
        c.drawPath(
          Path.combine(PathOperation.difference, outer, inner),
          Paint()..color = Grey.g00.withValues(alpha: 0.35),
        );
      }
      c.drawPath(inner, linePaint(lit, 1.25));
      for (var i = 0; i < 4; i++) {
        // A grip at each corner of the kept rectangle.
        if (h['crop c$i'] case final p? when seen('crop c$i')) {
          final big = grip == 'crop c$i' ? 1.4 : 1.0;
          c.drawCircle(p, 3.6 * big, Paint()..color = DarkGrey.g100);
          c.drawCircle(p, 3.6 * big, linePaint(lit, 1.25));
        }
      }
    }
    for (var i = 0; i < 4; i++) {
      // Crop: a clean bar on each side where the layer is cut.
      if (h['crop $i'] case final p? when seen('crop $i')) {
        final big = grip == 'crop $i' ? 1.4 : 1.0,
            along = i.isEven ? Offset(0, 7 * big) : Offset(7 * big, 0);
        c.drawLine(p - along, p + along, linePaint(lit, 2.5));
      }
    }
  }

  /// Draws an 8 px transparency checkerboard inside the composition rect.
  void _checkerboard(Canvas c, Rect comp) {
    final visible = comp.intersect(v.area);
    if (visible.isEmpty) return;
    c.save();
    c.clipRect(visible);
    c.drawRect(visible, Paint()..color = StageTokens.checkerA);
    const tile = 8.0;
    final light = Paint()..color = StageTokens.checkerB;
    final col0 = ((visible.left - comp.left) / tile).floor();
    final col1 = ((visible.right - comp.left) / tile).ceil();
    final row0 = ((visible.top - comp.top) / tile).floor();
    final row1 = ((visible.bottom - comp.top) / tile).ceil();
    for (var row = row0; row < row1; row++) {
      final y = comp.top + row * tile;
      for (var col = col0; col < col1; col++) {
        if (((row + col) & 1) == 0) continue;
        c.drawRect(Rect.fromLTWH(comp.left + col * tile, y, tile, tile), light);
      }
    }
    c.restore();
  }

  @override
  bool shouldRepaint(ViewPainter o) {
    if (o.part != part || o.v != v) return true;
    // The backdrop under the engine texture depends only on viewport, desk state, and alpha checkerboard.
    if (part == ViewPart.under) {
      return o.alpha != alpha || o.hasDesk != hasDesk || o.editView != editView;
    }
    // During normal playback (gizmos hidden, no Flutter camera gizmo pass), only grid/safe/guides/snap draw.
    if (part == ViewPart.over &&
        hideGizmos &&
        o.hideGizmos &&
        !keepCameraGizmos &&
        !o.keepCameraGizmos) {
      return o.grid != grid ||
          o.safe != safe ||
          o.met != met ||
          !listEquals(o.gaps, gaps) ||
          !listEquals(o.scene.guidesX, scene.guidesX) ||
          !listEquals(o.scene.guidesY, scene.guidesY) ||
          (o.scene.gizmos.isEmpty != scene.gizmos.isEmpty);
    }
    return o.scene != scene ||
        o.hasDesk != hasDesk ||
        o.sel != sel ||
        o.hover != hover ||
        o.grid != grid ||
        o.safe != safe ||
        o.alpha != alpha ||
        o.pivots != pivots ||
        o.met != met ||
        !listEquals(o.gaps, gaps) ||
        o.hideGizmos != hideGizmos ||
        o.keepCameraGizmos != keepCameraGizmos ||
        !identical(o.trail, trail) ||
        o.parent != parent ||
        o.grip != grip ||
        o.cameraTarget != cameraTarget ||
        o.cameraMode != cameraMode ||
        o.editView != editView ||
        o.cameraOrbiting != cameraOrbiting ||
        o.cameraHover != cameraHover ||
        o.falloffRing != falloffRing ||
        !listEquals(o.crop, crop);
  }
}
