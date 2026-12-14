// The stage's drawing tools: lasso, shape/text tools, pen and freehand brush.
import 'dart:math' as math;
import 'dart:ui' show Offset, Path, PathOperation, Rect;

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:flutter/services.dart' show HardwareKeyboard;

import 'package:perfect_freehand/perfect_freehand.dart'
    show getStrokeOutlinePoints, getStrokePoints, PointVector;
// The package does not export getStrokeRadius (how wide the pressure makes a
// point), so it is imported from src.
// ignore: implementation_imports
import 'package:perfect_freehand/src/get_stroke_radius.dart'
    show getStrokeRadius;

import 'package:motolii/widgets/gestures/text_gestures.dart' show textToType;
import 'package:motolii/workspace/stage/stage_context.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/stage/stroke_smooth.dart';

import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/window/panel_layout.dart'
    show StageViewKey;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentPoint;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd, sayWord, setNumber;
import 'package:motolii/workspace/state/media/create_service.dart'
    show addLayer;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    show reorderLayer;
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection, applyMarqueeSelection, currentLayerSelection;

/// Snaps [point] relative to [origin] to the nearest 45° angle while preserving distance.
Offset snapAngle45(Offset origin, Offset point) {
  final d = point - origin;
  final len = d.distance;
  if (len < 1e-3) return point;
  final angle =
      (math.atan2(d.dy, d.dx) / (math.pi / 4)).round() * (math.pi / 4);
  return origin + Offset(math.cos(angle) * len, math.sin(angle) * len);
}

/// Constrains a straight drag from [origin] to [point], magnetically snapping to
/// 0° / 45° / 90° when within 6°.
Offset snapStraight(Offset origin, Offset point) {
  final d = point - origin;
  final len = d.distance;
  if (len < 1e-3) return point;
  final raw = math.atan2(d.dy, d.dx);
  final snapped = (raw / (math.pi / 4)).round() * (math.pi / 4);
  if ((raw - snapped).abs() < 6 * math.pi / 180) {
    return origin + Offset(math.cos(snapped) * len, math.sin(snapped) * len);
  }
  return point;
}

/// Constrains a drag box from [origin] to [point] to a 1:1 square/circle.
Offset snapSquare(Offset origin, Offset point) {
  final d = point - origin;
  final side = math.max(d.dx.abs(), d.dy.abs());
  return Offset(
    origin.dx + (d.dx < 0 ? -side : side),
    origin.dy + (d.dy < 0 ? -side : side),
  );
}

class DrawTools extends ChangeNotifier {
  DrawTools(this._stage);

  final StageContext _stage;

  /// Where the pointer went down to draw, or null.
  Offset? get drawFrom => _drawFrom;
  Offset? _drawFrom;

  /// The lasso being drawn, in stage coordinates, or null.
  List<Offset>? get lasso => _lasso;
  List<Offset>? _lasso;

  // First pen point goes to the selected layer; later ones to layer -1 (the
  // path the pen created). The engine handles close/add/remove.
  bool _penning = false;

  /// Last anchor placed by the pen tool, in composition coordinates, for rubber-band & Shift snap.
  Offset? get penLast => _penning ? _penLast : null;
  Offset? _penLast;
  bool _penStartShift = false;

  /// Target screen point for the next pen anchor (45° snapped from [penLast] while Shift is held).
  Offset penTarget(StageViewport v, Offset local, {bool? shift}) {
    final useShift = shift ?? HardwareKeyboard.instance.isShiftPressed;
    if (_penning && _penLast != null && useShift) {
      return snapAngle45(v.toScreen(_penLast!), local);
    }
    return local;
  }

  /// Whether Shift was pressed when the current pen drag began (so pulling a
  /// handle with Shift does not jump the already-placed anchor).
  bool get penStartShift => _penStartShift;

  /// The pointer's path while the pen is down, or null. A scribble rather than a handle becomes a path of its own.
  List<Offset>? get penWay => _penWay == null
      ? null
      : StrokeStabilizer.liveSmooth(_penWay!, _stage.tool.smooth);
  List<Offset>? _penWay;

  /// The brush stroke so far, in stage coordinates, or null.
  /// Live-stabilized during drag and corner-preserving smoothed on release.
  List<Offset>? get brush => _brush == null
      ? null
      : _brushStraight
      ? _brush
      : StrokeStabilizer.liveSmooth(_brush!, _stage.tool.smooth);
  List<Offset>? _brush;
  Offset? _brushStart;
  bool _brushStraight = false;

  void endPenPath() {
    _penning = false;
    _penLast = null;
  }

  void brushDragStart(Offset local) {
    _brushStart = local;
    _brushStraight = HardwareKeyboard.instance.isShiftPressed;
    _brush = [local];
    notifyListeners();
  }

  void brushDragUpdate(Offset local) {
    // Keep straight-line mode fixed to whether Shift was held when the stroke started,
    // so touching Shift mid-stroke never destroys a curved stroke.
    if (_brushStraight && _brushStart != null) {
      _brush = [_brushStart!, snapStraight(_brushStart!, local)];
    } else {
      _brush!.add(local);
    }
    notifyListeners();
  }

  void brushDragCancel() {
    _brush = null;
    _brushStart = null;
    _brushStraight = false;
    notifyListeners();
  }

  void lassoDragStart(Offset local) {
    _lasso = [local];
    notifyListeners();
  }

  void lassoDragUpdate(Offset local) {
    if (_lasso == null || _lasso!.isEmpty) return;
    _lasso = [_lasso!.first, local];
    notifyListeners();
  }

  void lassoDragCancel() {
    _lasso = null;
    notifyListeners();
  }

  void drawDragStart(Offset local) {
    if (_stage.tool.make == 'pen') {
      _penWay = [local];
      _penStartShift = HardwareKeyboard.instance.isShiftPressed;
    }
    _drawFrom = local;
    notifyListeners();
  }

  void drawDragUpdate(Offset local) {
    _penWay?.add(local);
    notifyListeners();
  }

  void drawDragCancel() {
    _drawFrom = null;
    _penWay = null;
    _penStartShift = false;
    notifyListeners();
  }

  /// Creates one layer of the current tool's kind at [local], at its default size: a click with the tool.
  void drawAt(StageViewport v, Offset local) =>
      drawDragEnd(v, _drawFrom = local);

  /// Selects the layers whose visible bounds intersect the rectangular marquee.
  /// Skips locked and non-visual layers. Supports plain replace, Shift union, and Cmd toggle.
  void lassoDragEnd(StageViewport v, {bool? add, bool? span}) {
    final round = _lasso, ws = _stage.workspace;
    _lasso = null;
    notifyListeners();
    if (round == null || round.length < 2) return;
    final rect = Rect.fromPoints(round.first, round.last);
    if (rect.width < 2 && rect.height < 2) return;
    final path = Path()..addRect(rect);
    final pathBounds = rect;
    final scene = _stage.scene;
    final hits = <int>[];
    for (final l in scene.layers) {
      if (scene.isLocked(l.id) || is2dLayer(ws, l.id)) continue;
      // Match C++ `doc_hits_at`: skip non-visual layers and invisible null groups.
      if (!l.kind.isVisual) continue;
      final b = scene.box(l.id);
      if (b == null) continue;
      final screenCorners = [for (final c in b.corners) v.toScreen(c)];
      final layerPath = Path()..addPolygon(screenCorners, true);
      final layerBounds = layerPath.getBounds().inflate(1.0);
      if (!layerBounds.overlaps(pathBounds)) continue;
      if (scene.seen(l.id) case final seenRect?) {
        final screenSeen = Rect.fromPoints(
          v.toScreen(seenRect.topLeft),
          v.toScreen(seenRect.bottomRight),
        ).inflate(1.0);
        if (!screenSeen.overlaps(pathBounds)) continue;
      }
      if (path.contains(v.toScreen(b.c)) ||
          screenCorners.any(path.contains) ||
          !Path.combine(
            PathOperation.intersect,
            layerPath,
            path,
          ).getBounds().isEmpty) {
        hits.add(l.id);
      }
    }
    final result = applyMarqueeSelection<int>(
      now: currentLayerSelection(ws),
      hits: hits,
      add: add,
      span: span,
    );
    applyLayerSelection(ws, result.picked, lead: result.lead, inOrder: false);
  }

  /// Creates a layer of the active tool's kind from a drag that started at [drawFrom] and ended at [to].
  /// A drag shorter than 6 screen pixels creates the layer at its default size.
  void drawDragEnd(StageViewport v, Offset to) {
    final from = _drawFrom, ws = _stage.workspace, kind = _stage.tool.make;
    _drawFrom = null;
    notifyListeners();
    if (from == null || !projectOpen(ws) || kind == null) return;
    final end =
        HardwareKeyboard.instance.isShiftPressed &&
            (kind == 'rect' || kind == 'circle')
        ? snapSquare(from, to)
        : to;
    final a = v.toComposition(from),
        b = v.toComposition(end),
        p = (documentPoint(ws) ?? 1),
        c = ws.composition.size;
    // Drawn out from its centre: twice the drag, centred on where the drag started.
    final centred = kind == 'circle' && _stage.tool.fromCentre;
    final mid = centred ? a : (a + b) / 2,
        d = centred ? (b - a) * 2 : b - a,
        tiny = d.distance < 6 / v.scale;
    final x = ((kind == 'text' || tiny ? a.dx : mid.dx) - c.width / 2) / p,
        y = (c.height / 2 - (kind == 'text' || tiny ? a.dy : mid.dy)) / p;
    final cut = _stage.tool.mask ? ws.selected : null;
    // Queue everything as one undo step. Layer -1 refers to the layer just added, which is selected once it exists.
    final before = stageLayers(ws).length;
    groupBegin(ws);
    var made = 0;
    ws.after(
      addLayer(
        ws,
        kind == 'text' ? '' : 'shape',
        kind == 'text' ? ws.bodyFace : kind,
      ),
      null,
      (t) => made = t,
    );
    setNumber(ws, -1, 'x', x);
    setNumber(ws, -1, 'y', y);
    // Apply the current drawing colours.
    applyChosenInks(ws, kind == 'text' ? 'text' : 'shape', kind);
    if (kind == 'text') {
      // The text starts at the drag origin (anchor_x = -1 = left edge).
      setNumber(ws, -1, 'anchor_x', -1);
    }
    if (cut != null) {
      // Mask: sits behind the selected layer and clips it. Invisible itself.
      final all = stageLayers(ws);
      if (all.contains(cut)) {
        reorderLayer(ws, -1, (all.indexOf(cut) - before).toDouble());
        setNumber(ws, cut, 'clip', 1);
        setNumber(ws, -1, 'opacity', 0);
      }
    }
    if (!tiny && kind != 'text') {
      if (kind == 'line') {
        // A line is 1/25 of a unit thick, as long as the drag and rotated to match it.
        setNumber(ws, -1, 'wide', d.distance / p / .04);
        setNumber(ws, -1, 'rotate', math.atan2(d.dy, d.dx) * 180 / math.pi);
      } else {
        setNumber(ws, -1, 'size', d.dy.abs() / p);
        setNumber(ws, -1, 'wide', d.dx.abs() / math.max(d.dy.abs(), 1e-3));
      }
    }
    ws.after(groupEnd(ws), (done, _) {
      if (!done || made <= 0) return;
      // The new text's field takes the keyboard at once (see parameter_tile.dart).
      if (kind == 'text') textToType = true;
      ws.select(made);
    });
    // Back to the select tool after one shape.
    ws.setView(StageViewKey.tool, 0);
  }

  /// Places a pen point at [down] with its handle pulled out to [up]; a click, where the two are the same, makes a
  /// corner point. A scribble between them becomes a fitted path instead.
  void pen(StageViewport v, Offset down, Offset up) {
    final ws = _stage.workspace, way = _penWay, startShift = _penStartShift;
    _drawFrom = null;
    _penWay = null;
    _penStartShift = false;
    notifyListeners();
    if (!projectOpen(ws)) return;
    final shift = HardwareKeyboard.instance.isShiftPressed;
    if (way != null && scribbled(way, down, up)) {
      return _fit(v, shift ? [down, snapAngle45(down, up)] : way);
    }
    final dragged = (up - down).distance > 1;
    final anchor = penTarget(v, down, shift: dragged ? startShift : shift);
    final handleEnd = shift && dragged
        ? snapAngle45(anchor, anchor + (up - down))
        : anchor + (up - down);
    final a = v.toComposition(anchor),
        h = dragged ? v.toComposition(handleEnd) - a : Offset.zero;
    final first = !_penning;
    final cut = first && _stage.tool.mask ? ws.selected : null;
    final before = first ? stageLayers(ws).length : 0;
    final prevSelected = _stage.selected;
    final editingClosed =
        first &&
        cut == null &&
        prevSelected != null &&
        layerWord(ws, prevSelected, 'path').trimRight().endsWith('Z');
    _penning = !editingClosed;
    _penLast = editingClosed ? null : a;
    if (first && !editingClosed) groupBegin(ws);
    var made = 0;
    ws.after(
      stagePenPoint(
        ws,
        layer: first ? (cut != null ? 0 : (prevSelected ?? 0)) : -1,
        word: '${a.dx} ${a.dy} ${h.dx} ${h.dy}',
      ),
      (done, _) {
        if (!done || made <= 0) return;
        if (editingClosed && made != prevSelected) {
          // Clicked empty space while a closed path was selected: engine created a new open path.
          _penning = true;
          _penLast = a;
          applyChosenInks(ws, 'shape', 'path');
          ws.select(made);
          notifyListeners();
          return;
        }
        if (layerWord(ws, made, 'path').trimRight().endsWith('Z')) {
          endPenPath();
          if (!first) ws.setView(StageViewKey.tool, 0);
          notifyListeners();
        }
      },
      (t) => made = t,
    ); // On the first point a closed selected path gains or loses a point; otherwise a new path begins.
    if (first && !editingClosed) {
      applyChosenInks(ws, 'shape', 'path');
      if (cut != null) {
        final all = stageLayers(ws);
        if (all.contains(cut)) {
          reorderLayer(ws, -1, (all.indexOf(cut) - before).toDouble());
          setNumber(ws, cut, 'clip', 1);
          setNumber(ws, -1, 'opacity', 0);
        }
      }
      ws.after(
        groupEnd(ws),
        (done, _) => done && made > 0 ? ws.select(made) : null,
      );
    }
  }

  /// Whether the pointer path strayed more than 16 points from the straight line a handle is dragged along, so it was a
  /// freehand line, not a handle.
  static bool scribbled(List<Offset> way, Offset down, Offset up) {
    final d = up - down, long = d.distance;
    return way.any(
      (p) =>
          (long < 1
              ? (p - down).distance
              : ((p - down).dx * d.dy - (p - down).dy * d.dx).abs() / long) >
          16,
    );
  }

  /// Fits a smooth path to the pen scribble [way] according to the active Smooth level.
  /// A closed scribble becomes a filled path; an open one becomes a stroke.
  void _fit(StageViewport v, List<Offset> way) {
    final ws = _stage.workspace;
    // The fitted path is complete, so the next pen click starts a new one.
    _penning = false;
    final smooth = _stage.tool.smooth;
    final cleanWay = StrokeStabilizer.finishSmooth(way, smooth);
    final errPx = StrokeStabilizer.curveErrorPx(smooth);
    final points = [for (final p in cleanWay) v.toComposition(p)],
        error =
            (v.toComposition(cleanWay.first + Offset(errPx, 0)) - points.first)
                .distance;
    final closed = (points.first - points.last).distance < 4 * error;
    final cut = _stage.tool.mask ? ws.selected : null;
    final before = stageLayers(ws).length;
    groupBegin(ws);
    var made = 0;
    ws.after(
      stageFitCurve(
        ws,
        '$error ${[for (final p in points) '${p.dx} ${p.dy}'].join(' ')}',
      ),
      (done, why) => done ? null : ws.notice = why,
      (t) => made = t,
    );
    if (closed || cut != null) {
      applyChosenInks(ws, 'shape', 'path');
    } else {
      sayWord(ws, -1, 'fill', 'none');
      sayWord(
        ws,
        -1,
        'stroke',
        ws.ink.isEmpty || ws.ink.contains(' ') ? 'ffffff' : ws.ink,
      );
      setNumber(ws, -1, 'stroke_width', 6);
    }
    if (cut != null) {
      final all = stageLayers(ws);
      if (all.contains(cut)) {
        reorderLayer(ws, -1, (all.indexOf(cut) - before).toDouble());
        setNumber(ws, cut, 'clip', 1);
        setNumber(ws, -1, 'opacity', 0);
      }
    }
    ws.after(
      groupEnd(ws),
      (done, _) => done && made > 0 ? ws.select(made) : null,
    );
    ws.setView(StageViewKey.tool, 0);
  }

  /// Turns the brush stroke into a drawing layer, or erases from the selected drawing with the eraser.
  void brushDragEnd(StageViewport v) {
    final way = _brush, straight = _brushStraight, ws = _stage.workspace;
    _brush = null;
    _brushStart = null;
    _brushStraight = false;
    notifyListeners();
    if (way == null || way.length < 2 || !projectOpen(ws)) return;
    final smooth = _stage.tool.smooth;
    final stabilized = straight
        ? [
            for (var i = 0; i <= 12; i++)
              Offset.lerp(way.first, way.last, i / 12)!,
          ]
        : StrokeStabilizer.finishSmooth(way, smooth);
    final options = StrokeStabilizer.brushOptions(
      _stage.tool.brushSize,
      smooth,
    );
    final points = getStrokePoints([
      for (final p in stabilized)
        PointVector.fromOffset(offset: v.toComposition(p)),
    ], options: options);
    if (points.length < 2) return;
    getStrokeOutlinePoints(
      points,
      options: options,
      rememberSimulatedPressure: true,
    );
    final said = [
      for (final p in points)
        '${p.point.x} ${p.point.y} ${2 * getStrokeRadius(options.size, options.thinning, p.pressure, options.easing) / options.size}',
    ];
    if (_stage.tool.brushTool == 3) {
      // The eraser removes from the selected drawing.
      final into = ws.selected;
      if (into == null) {
        ws.notice = 'Pick a drawing to erase from';
        return;
      }
      ws.after(
        stageBrushStroke(
          ws,
          layer: into,
          word: '3 ${options.size} ${said.join(' ')}',
        ),
        (done, why) {
          if (!done) ws.notice = why;
        },
      );
      return;
    }
    groupBegin(ws);
    var made = 0;
    ws.after(
      stageBrushStroke(
        ws,
        word: '${_stage.tool.brushTool} ${options.size} ${said.join(' ')}',
      ),
      null,
      (t) => made = t,
    );
    // An outline with no fill shows nothing, so default to white.
    sayWord(ws, -1, 'fill', ws.ink.isEmpty ? 'ffffff' : ws.ink);
    ws.after(
      groupEnd(ws),
      (done, _) => done && made > 0 ? ws.select(made) : null,
    );
  }
}
