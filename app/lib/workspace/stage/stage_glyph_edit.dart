// Stage direct manipulation for per-character/per-range text transforms (Touch Type style).
import 'dart:math' as math;

import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/cards/text/text_transform_strip.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart' show wordsPicked;
import 'package:motolii/workspace/stage/selection_handles.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart'
    show stageTextGlyphBasis, stageTextGlyphQuads;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Point-in-convex-quad hit test in screen coordinates.
bool _inQuad(List<Offset> q, Offset p) {
  if (q.length != 4) return false;
  var pos = 0, neg = 0;
  for (var i = 0; i < 4; i++) {
    final a = q[i], b = q[(i + 1) & 3];
    final cross = (b.dx - a.dx) * (p.dy - a.dy) - (b.dy - a.dy) * (p.dx - a.dx);
    if (cross > 1e-4) pos++;
    if (cross < -1e-4) neg++;
  }
  return pos == 0 || neg == 0;
}

/// Computes the union [ArtBox] (in comp px) covering clean glyph indices `[start, end)`.
ArtBox? glyphSelectionBox(
  List<List<Offset>> quads,
  int start,
  int end, {
  ({Offset ex, Offset ey})? basis,
}) {
  if (quads.isEmpty || start >= end) return null;
  final lo = start.clamp(0, quads.length - 1);
  final hi = end.clamp(lo + 1, quads.length);
  final ex = basis?.ex ?? const Offset(1, 0);
  final exLen = ex.distance;
  final angle = exLen > 1e-4 ? math.atan2(ex.dy, ex.dx) : 0.0;
  final c = math.cos(-angle), s = math.sin(-angle);
  var minX = double.infinity, maxX = double.negativeInfinity;
  var minY = double.infinity, maxY = double.negativeInfinity;
  for (var i = lo; i < hi; i++) {
    for (final pt in quads[i]) {
      final rx = pt.dx * c - pt.dy * s;
      final ry = pt.dx * s + pt.dy * c;
      if (rx < minX) minX = rx;
      if (rx > maxX) maxX = rx;
      if (ry < minY) minY = ry;
      if (ry > maxY) maxY = ry;
    }
  }
  if (!minX.isFinite || !maxX.isFinite) return null;
  final rcx = 0.5 * (minX + maxX), rcy = 0.5 * (minY + maxY);
  final cx = rcx * c + rcy * s, cy = -rcx * s + rcy * c;
  return ArtBox(
    Offset(cx, cy),
    Size(math.max(6.0, maxX - minX), math.max(6.0, maxY - minY)),
    angle,
    Offset(cx, cy),
  );
}

/// Resolves the active clean glyph range `(cleanStart, cleanEnd, rawStart, rawCount)` from [wordsPicked].
({int cleanStart, int cleanEnd, int rawStart, int rawCount})? activeGlyphRange(
  String rawText,
  int glyphCount,
) {
  final sel = wordsPicked.value;
  if (sel == null ||
      sel.end <= sel.start ||
      sel.text != rawText ||
      glyphCount <= 0) {
    return null;
  }
  final s = sel.start.clamp(0, rawText.length);
  final e = sel.end.clamp(0, rawText.length);
  if (e <= s) return null;
  final rawStart = rawText.substring(0, s).runes.length;
  final rawEnd = rawText.substring(0, e).runes.length;
  final cleanStart = rawToCleanTextIndex(
    rawText,
    rawStart,
  ).clamp(0, glyphCount);
  final cleanEnd = rawToCleanTextIndex(rawText, rawEnd).clamp(0, glyphCount);
  if (cleanEnd <= cleanStart) return null;
  return (
    cleanStart: cleanStart,
    cleanEnd: cleanEnd,
    rawStart: rawStart,
    rawCount: math.max(1, rawEnd - rawStart),
  );
}

/// Sets [wordsPicked] to cover clean glyph indices `[cleanStart, cleanEnd)`.
void setPickedGlyphRange(String rawText, int cleanStart, int cleanEnd) {
  final runes = rawText.runes.toList();
  final r0 = cleanToRawTextIndex(rawText, cleanStart).clamp(0, runes.length);
  final r1 = cleanEnd <= cleanStart
      ? r0
      : (cleanToRawTextIndex(rawText, cleanEnd - 1) + 1).clamp(
          r0,
          runes.length,
        );
  var u0 = 0;
  for (var i = 0; i < r0 && i < runes.length; i++) {
    u0 += runes[i] > 0xFFFF ? 2 : 1;
  }
  var u1 = u0;
  for (var i = r0; i < r1 && i < runes.length; i++) {
    u1 += runes[i] > 0xFFFF ? 2 : 1;
  }
  wordsPicked.value = (text: rawText, start: u0, end: u1);
}

class _GlyphDragSnap {
  _GlyphDragSnap({
    required this.layer,
    required this.by,
    required this.grip,
    required this.rawStart,
    required this.rawCount,
    required this.startStyles,
    required this.startPerChar,
    required this.startLocal,
    required this.startComp,
    required this.centerLocal,
    required this.basis,
    required this.altSkew,
  });

  final int layer;
  final String by;
  final String? grip;
  final int rawStart;
  final int rawCount;
  final String startStyles;
  final List<GlyphTransformState> startPerChar;
  final Offset startLocal;
  final Offset startComp;
  final Offset centerLocal;
  final ({Offset ex, Offset ey}) basis;
  final bool altSkew;
  String lastWritten = '';
}

/// Manages Stage Touch-Type glyph hover, selection, and 1-Undo live drag transforms.
class StageGlyphController {
  StageGlyphController({required this.ws, required this.rebuild});

  final WorkspaceController Function() ws;
  final VoidCallback rebuild;

  int? hoverGlyph;
  _GlyphDragSnap? _drag;
  int? _anchorClean;

  bool get isDragging => _drag != null;

  /// Screen-space handles for the active selected glyph(s), or empty.
  Map<String, Offset> handles(StageViewport v, int layer) {
    final w = ws();
    final quads = stageTextGlyphQuads(w, layer);
    if (quads.isEmpty) return const {};
    final raw = layerWord(w, layer, 'text');
    final range = activeGlyphRange(raw, quads.length);
    if (range == null) return const {};
    final basis = stageTextGlyphBasis(w, layer);
    final box = glyphSelectionBox(
      quads,
      range.cleanStart,
      range.cleanEnd,
      basis: basis,
    );
    if (box == null) return const {};
    return selectionHandles(v.toScreen, box, knob: true);
  }

  /// Returns the clean glyph index under [local], or null.
  int? hitGlyphAt(StageViewport v, int layer, Offset local) {
    final quads = stageTextGlyphQuads(ws(), layer);
    for (var i = quads.length - 1; i >= 0; i--) {
      final scr = [for (final p in quads[i]) v.toScreen(p)];
      if (_inQuad(scr, local)) return i;
    }
    return null;
  }

  /// Updates hovered glyph index when glyph editing or range selection is active.
  bool updateHover(StageViewport v, int? layer, Offset? local) {
    final next = (layer == null || local == null)
        ? null
        : hitGlyphAt(v, layer, local);
    if (next == hoverGlyph) return false;
    hoverGlyph = next;
    return true;
  }

  /// Clicks a glyph on stage, syncing [wordsPicked] (Shift extends range).
  bool tapGlyph(StageViewport v, int layer, Offset local) {
    final idx = hitGlyphAt(v, layer, local);
    if (idx == null) return false;
    final raw = layerWord(ws(), layer, 'text');
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (shift && _anchorClean != null) {
      final a = math.min(_anchorClean!, idx);
      final b = math.max(_anchorClean!, idx) + 1;
      setPickedGlyphRange(raw, a, b);
    } else {
      _anchorClean = idx;
      setPickedGlyphRange(raw, idx, idx + 1);
    }
    rebuild();
    return true;
  }

  /// Checks whether [local] hits a glyph transform handle or selected glyph body.
  (String by, String? grip)? findHit(StageViewport v, int layer, Offset local) {
    final h = handles(v, layer);
    if (h.isNotEmpty) {
      final hit = hitSelectionHandle(
        h,
        local,
        altPressed: HardwareKeyboard.instance.isAltPressed,
      );
      if (hit != null) return hit;
      final c = [h['corner 0'], h['corner 1'], h['corner 2'], h['corner 3']];
      if (c.every((p) => p != null) && _inQuad(c.cast<Offset>(), local)) {
        return ('move', null);
      }
    }
    final gi = hitGlyphAt(v, layer, local);
    if (gi != null) return ('pick_move:$gi', null);
    return null;
  }

  /// Starts a 1-step Undo drag on the hit glyph handle/body.
  bool startDrag(StageViewport v, int layer, Offset local) {
    final found = findHit(v, layer, local);
    if (found == null) return false;
    final w = ws();
    final raw = layerWord(w, layer, 'text');
    final quads = stageTextGlyphQuads(w, layer);
    var (by, grip) = found;
    if (by.startsWith('pick_move:')) {
      final gi = int.parse(by.substring(10));
      _anchorClean = gi;
      setPickedGlyphRange(raw, gi, gi + 1);
      by = 'move';
    }
    final range = activeGlyphRange(raw, quads.length);
    if (range == null) return false;
    final basis =
        stageTextGlyphBasis(w, layer) ??
        (ex: const Offset(48, 0), ey: const Offset(0, 48));
    final box = glyphSelectionBox(
      quads,
      range.cleanStart,
      range.cleanEnd,
      basis: basis,
    );
    if (box == null) return false;
    final startStyles = layerWord(w, layer, 'text_styles');
    final startPerChar = [
      for (var i = 0; i < range.rawCount; i++)
        parseGlyphTransform(startStyles, range.rawStart + i, 1),
    ];
    w.live.hold(layer, onCancel: _clearDrag);
    _drag = _GlyphDragSnap(
      layer: layer,
      by: by,
      grip: grip,
      rawStart: range.rawStart,
      rawCount: range.rawCount,
      startStyles: startStyles,
      startPerChar: startPerChar,
      startLocal: local,
      startComp: v.toComposition(local),
      centerLocal: v.toScreen(box.c),
      basis: basis,
      altSkew: HardwareKeyboard.instance.isAltPressed && by == 'move',
    )..lastWritten = startStyles;
    rebuild();
    return true;
  }

  /// Updates the live glyph transform in `text_styles` during drag.
  void updateDrag(StageViewport v, Offset local) {
    final d = _drag;
    if (d == null) return;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    var next = d.startStyles;
    if (d.altSkew) {
      final delta = local - d.startLocal;
      final dSkx = (delta.dx * 0.35).clamp(-80.0, 80.0);
      final dSky = shift ? 0.0 : (delta.dy * 0.35).clamp(-80.0, 80.0);
      for (var i = 0; i < d.rawCount; i++) {
        final s = d.startPerChar[i];
        next = applyGlyphTransformToStyles(
          next,
          d.rawStart + i,
          1,
          s.copyWith(skx: s.skx + dSkx, sky: s.sky + dSky),
        );
      }
    } else if (d.by == 'move') {
      final dc = v.toComposition(local) - d.startComp;
      final ex = d.basis.ex, ey = d.basis.ey;
      final det = ex.dx * ey.dy - ex.dy * ey.dx;
      var dEmX = 0.0, dEmY = 0.0;
      if (det.abs() > 1e-4) {
        dEmX = (dc.dx * ey.dy - dc.dy * ey.dx) / det;
        dEmY = (ex.dx * dc.dy - ex.dy * dc.dx) / det;
      }
      if (shift) {
        if (dEmX.abs() >= dEmY.abs()) {
          dEmY = 0;
        } else {
          dEmX = 0;
        }
      }
      for (var i = 0; i < d.rawCount; i++) {
        final s = d.startPerChar[i];
        next = applyGlyphTransformToStyles(
          next,
          d.rawStart + i,
          1,
          s.copyWith(tx: s.tx + dEmX, ty: s.ty + dEmY),
        );
      }
    } else if (d.by == 'turn') {
      final a0 = (d.startLocal - d.centerLocal).direction;
      final a1 = (local - d.centerLocal).direction;
      var deg = (a1 - a0) * 180.0 / math.pi;
      while (deg > 180) {
        deg -= 360;
      }
      while (deg < -180) {
        deg += 360;
      }
      for (var i = 0; i < d.rawCount; i++) {
        final s = d.startPerChar[i];
        var target = s.rot + deg;
        if (shift) target = (target / 15.0).round() * 15.0;
        next = applyGlyphTransformToStyles(
          next,
          d.rawStart + i,
          1,
          s.copyWith(rot: target),
        );
      }
    } else if (d.by == 'scale' || d.by == 'edge') {
      final v0 = d.startLocal - d.centerLocal;
      final v1 = local - d.centerLocal;
      final exLen = d.basis.ex.distance;
      final eyLen = d.basis.ey.distance;
      final ux = exLen > 1e-4 ? d.basis.ex / exLen : const Offset(1, 0);
      final uy = eyLen > 1e-4 ? d.basis.ey / eyLen : const Offset(0, 1);
      final p0x = v0.dx * ux.dx + v0.dy * ux.dy;
      final p0y = v0.dx * uy.dx + v0.dy * uy.dy;
      final p1x = v1.dx * ux.dx + v1.dy * ux.dy;
      final p1y = v1.dx * uy.dx + v1.dy * uy.dy;
      double fx = 1.0, fy = 1.0;
      if (d.by == 'edge') {
        final sideIdx = d.grip != null && d.grip!.startsWith('side ')
            ? int.tryParse(d.grip!.substring(5))
            : null;
        if (sideIdx == 0 || sideIdx == 2) {
          final denom = p0x.abs() < 4 ? (p0x < 0 ? -4.0 : 4.0) : p0x;
          fx = (p1x / denom).clamp(-10.0, 10.0);
        } else {
          final denom = p0y.abs() < 4 ? (p0y < 0 ? -4.0 : 4.0) : p0y;
          fy = (p1y / denom).clamp(-10.0, 10.0);
        }
      } else {
        final r0 = math.max(8.0, v0.distance);
        final r1 = math.max(2.0, v1.distance);
        final uniform = shift || (p0x.abs() < 4 || p0y.abs() < 4);
        fx = uniform ? (r1 / r0) : (p1x / p0x).clamp(-10.0, 10.0);
        fy = uniform ? (r1 / r0) : (p1y / p0y).clamp(-10.0, 10.0);
      }
      for (var i = 0; i < d.rawCount; i++) {
        final s = d.startPerChar[i];
        next = applyGlyphTransformToStyles(
          next,
          d.rawStart + i,
          1,
          s.copyWith(sx: s.sx * fx, sy: s.sy * fy),
        );
      }
    }
    if (next != d.lastWritten) {
      d.lastWritten = next;
      ws().live.updateWord('text_styles', next);
    }
  }

  void _clearDrag() {
    if (_drag == null) return;
    _drag = null;
    rebuild();
  }

  /// Commits or cancels the active glyph drag (1 Undo on keep, 0 Undo on cancel).
  void endDrag({bool keep = true}) {
    final d = _drag;
    if (d == null) return;
    _drag = null;
    final w = ws();
    if (keep) {
      w.live.letGo(keep: true);
    } else {
      w.live.cancel();
    }
    rebuild();
  }
}

Paint _glyphStroke(Color c, [double w = 1]) => Paint()
  ..style = PaintingStyle.stroke
  ..strokeWidth = w
  ..strokeJoin = StrokeJoin.round
  ..color = c;

/// Paints glyph hover boxes and active glyph selection handles (works on GPU Desk & Golden).
void paintStageGlyphOverlay(
  Canvas c,
  StageViewport v, {
  required List<List<Offset>> quads,
  required ({Offset ex, Offset ey})? basis,
  required int? cleanStart,
  required int? cleanEnd,
  required int? hoverGlyph,
  required bool showAllOutlines,
}) {
  if (quads.isEmpty) return;
  final accent = WindowTokens.accent;
  if (showAllOutlines) {
    final subtle = _glyphStroke(accent.withValues(alpha: 0.24), 1.0);
    for (var i = 0; i < quads.length; i++) {
      final p = Path()
        ..addPolygon([for (final q in quads[i]) v.toScreen(q)], true);
      c.drawPath(p, subtle);
    }
  }
  if (hoverGlyph != null && hoverGlyph >= 0 && hoverGlyph < quads.length) {
    final scr = [for (final q in quads[hoverGlyph]) v.toScreen(q)];
    final p = Path()..addPolygon(scr, true);
    c.drawPath(p, Paint()..color = accent.withValues(alpha: 0.10));
    c.drawPath(p, _glyphStroke(accent.withValues(alpha: 0.65), 1.25));
  }
  if (cleanStart != null && cleanEnd != null && cleanEnd > cleanStart) {
    final box = glyphSelectionBox(quads, cleanStart, cleanEnd, basis: basis);
    if (box != null) {
      final h = selectionHandles(v.toScreen, box, knob: true);
      paintSelectionHandles(c, h, v.toScreen(box.top));
    }
  }
}
