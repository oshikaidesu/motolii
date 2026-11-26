// Pointer handling on the track area: hover cursors, clicks, and dragging a bar, a keyframe or a selection box.
// Delegates horizontal range/keyframe math to [TimelineSpanDrag] and separates cursor / selection-box
// notifiers so dragging repaints only the track canvas at 120 fps without rebuilding timeline widgets.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kDoubleTapSlop, kDoubleTapTimeout;
import 'package:flutter/services.dart';

import 'package:motolii/widgets/picks.dart' show clickKeys, pickOnClick;
import 'package:motolii/workspace/edits/make_relation.dart' show clickLayer;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/keyframe_moves.dart'
    show SlideEntry, commitCachedKeyMoves;
import 'package:motolii/workspace/state/media/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/audio_fade.dart'
    show layerHasAudio, readAudioFade;
import 'package:motolii/workspace/timeline/frame_snap.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_span_drag.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

/// Pointer handling on the track area: bar/keyframe drags, selection box, snap guides.
class TrackDrag extends ChangeNotifier {
  TrackDrag({
    required this._workspaceOf,
    required this._viewport,
    required this._rows,
    required this._slip,
    required this._snapTo,
  });

  final WorkspaceController? Function() _workspaceOf;
  final TimelineViewport _viewport;
  final TimelineRows _rows;
  final SlipEdit _slip;
  final FrameSnap? Function(List<SnapTarget> targets) _snapTo;

  WorkspaceController? get workspace => _workspaceOf();

  // Pure horizontal range & keyframe drag calculator.
  final _span = TimelineSpanDrag();
  // True after pointer release while waiting for the engine's committed snapshot,
  // holding the final preview in place so the tracks never flash back to the pre-drag position.
  bool _committing = false;

  // Project length and work-out at drag start so extending the project carries a full-length work area along.
  int _dragStartDuration = 0;
  bool _workWasFull = false;

  // Audio fade-in / fade-out corner drag on a video/sound bar.
  ({
    int id,
    bool isIn,
    int inF,
    int outF,
    int fadeInF,
    int fadeOutF,
    double peak,
  })?
  _fade;

  /// Live fade preview while dragging an audio fade corner, or null.
  ({int id, int fadeInF, int fadeOutF})? get fadePreview => _fade == null
      ? null
      : (id: _fade!.id, fadeInF: _fade!.fadeInF, fadeOutF: _fade!.fadeOutF);

  // Snap targets collected once at drag start.
  List<SnapTarget> _targets = const [];

  // Cached keyframe entries for 1-shot batch commit on release.
  List<SlideEntry> _slideCache = const [];
  List<SelectedKeyframe> _slideKeys = const [];
  // Non-null when dragging a keyframe on a single property lane so sibling lanes stay still.
  String? _slideProperty;

  /// Separate notifier for hover cursor changes (never repaints the tracks canvas).
  final cursorNotifier = ValueNotifier<MouseCursor>(MouseCursor.defer);
  MouseCursor get cursor => cursorNotifier.value;

  /// Separate notifier for the lasso selection box (never repaints the tracks canvas during bar drags).
  final selectionBoxNotifier = ValueNotifier<(Offset, Offset)?>(null);
  (Offset, Offset)? get selectionBox => selectionBoxNotifier.value;

  /// Current snap target (for guide line + indicator), or null.
  SnapTarget? get snappedAt => _span.snappedAt;

  /// Trim handle currently hitting its media source boundary, or null.
  ({int id, bool isHead})? get limitEdge => _span.limitEdge;

  /// Live range preview `(inF, outF)` for layer [id] while a bar drag is active, or null if unaffected.
  ({int inF, int outF})? barRangePreview(int? id, int inF, int outF) =>
      _span.previewBar(id, inF, outF);

  /// Live preview frame for a keyframe at `(layerId, origFrame)` during bar/keyframe drags.
  /// When [property] is given (a single property lane) and the active slide targets another lane,
  /// returns [origFrame] so sibling lanes do not falsely preview a move they will not commit.
  int previewKeyFrame(int? layerId, int origFrame, {String? property}) {
    if (_slideProperty != null &&
        property != null &&
        property != _slideProperty) {
      return origFrame;
    }
    return _span.previewKeyFrame(layerId, origFrame);
  }

  /// Stretch handles when ≥2 keyframes are selected, tracking live stretch endpoints.
  (int, int)? get stretchHandles {
    if (_span.liveStretchHandles case final live?) return live;
    final ws = workspace;
    if (ws == null || ws.keys.length < 2) return null;
    int lo = WorkspaceController.duration, hi = 0;
    for (final k in ws.keys) {
      final f = _span.previewKeyFrame(k.layer, k.frame);
      if (f < lo) lo = f;
      if (f > hi) hi = f;
    }
    return lo < hi ? (lo, hi) : null;
  }

  // Double-click detection on property lanes.
  DateTime? _lanePressed;
  Offset _laneAt = Offset.zero;

  /// Hover: update cursor only (no tracks repaint).
  void hover(Offset p) {
    final c = cursorAt(p);
    if (c != cursorNotifier.value) cursorNotifier.value = c;
  }

  static const _edgeMargin = 40.0;
  static const _edgeSpeedPerSec = 420.0;
  Offset? _dragPointer;

  /// Callback invoked when a track drag starts/ends so the pane can drive continuous horizontal edge auto-scroll.
  VoidCallback? onDragStateChanged;

  /// Whether any horizontal drag (bar, keyframe slide/stretch, or selection box) is active.
  bool get isDragging => (!_committing && _span.active) || selectionBox != null;

  /// Advances horizontal edge auto-scroll while the pointer is held near the left or right track edge.
  void autoScrollStep(double dtSeconds) {
    final p = _dragPointer;
    if (p == null || !isDragging) return;
    final w = _viewport.trackWidth;
    double speed = 0;
    if (p.dx < _edgeMargin) {
      final depth = (1 - p.dx / _edgeMargin).clamp(0.0, 1.0);
      speed = -_edgeSpeedPerSec * depth * depth;
    } else if (p.dx > w - _edgeMargin) {
      final depth = (1 - (w - p.dx) / _edgeMargin).clamp(0.0, 1.0);
      speed = _edgeSpeedPerSec * depth * depth;
    }
    if (speed == 0) return;
    final before = _viewport.scroll;
    _viewport.scrollBy(speed * math.min(dtSeconds, 0.1));
    if (_viewport.scroll != before) {
      move(p, fromAutoScroll: true);
    }
  }

  /// Drag start: bar, keyframe, fade, or selection box.
  void down(Offset p) {
    if (_committing) {
      _committing = false;
      _slideProperty = null;
      _span.clear();
    }
    _dragPointer = p;
    if (!_grab(p)) {
      selectionBoxNotifier.value = (p, p);
    } else if (_span.kind == SpanDragKind.bar ||
        _span.kind == SpanDragKind.head ||
        _span.kind == SpanDragKind.tail ||
        _span.kind == SpanDragKind.slip) {
      _viewport.freezeScale();
    }
    onDragStateChanged?.call();
  }

  void _boxUp() {
    final b = selectionBox;
    selectionBoxNotifier.value = null;
    if (b == null) return;
    final ws = workspace!, v = _viewport.view, r = Rect.fromPoints(b.$1, b.$2);
    // A click, not a box: the tap handler has already dealt with it.
    if (r.width < 4 && r.height < 4) return;
    final keys = <SelectedKeyframe>[], things = <int>[];
    for (var i = 0; i < _rows.order.length; i++) {
      // A box does not select points on a lane.
      if (_rows.order[i].value != null) continue;
      final l = ws.layers[_rows.order[i].layer],
          top = i * TimelineMetrics.row - _viewport.verticalScroll;
      if (top + TimelineMetrics.row < r.top ||
          top > r.bottom ||
          RowFlags(ws).isEffectivelyLocked(l.id)) {
        continue;
      }
      for (final k in l.keys) {
        if (v.x(k) >= r.left && v.x(k) <= r.right) {
          keys.add((layer: l.id, frame: k));
        }
      }
      if (v.x(l.outF) >= r.left && v.x(l.inF) <= r.right) things.add(l.id);
    }
    if (keys.isNotEmpty) {
      ws.pickKeys(keys);
    } else if (things.isNotEmpty) {
      ws.clearKeys();
      ws.pickMany(things, inOrder: false);
    }
  }

  /// Drag update: pure local math + CustomPainter repaint only (no widget rebuilds or SQLite writes).
  void move(Offset p, {bool fromAutoScroll = false}) {
    _dragPointer = p;
    if (selectionBox case (final from, _)?) {
      selectionBoxNotifier.value = (from, p);
      return;
    }
    if (_fade case final fd?) {
      final f = _viewport.view.frameAt(p.dx).round();
      final span = math.max(1, fd.outF - fd.inF);
      final nextIn = fd.isIn
          ? (f - fd.inF).clamp(0, span - fd.fadeOutF)
          : fd.fadeInF;
      final nextOut = fd.isIn
          ? fd.fadeOutF
          : (fd.outF - f).clamp(0, span - fd.fadeInF);
      if (nextIn != fd.fadeInF || nextOut != fd.fadeOutF) {
        _fade = (
          id: fd.id,
          isIn: fd.isIn,
          inF: fd.inF,
          outF: fd.outF,
          fadeInF: nextIn,
          fadeOutF: nextOut,
          peak: fd.peak,
        );
        notifyListeners();
      }
      return;
    }
    if (!_span.active) return;
    final ws = workspace!;
    final frameAt = _viewport.view.frameAt(p.dx);
    if (_span.kind == SpanDragKind.keyStretch) {
      if (_span.updateKeyStretch(frameAt)) {
        _pushKeyOverlay(ws);
        notifyListeners();
      }
      return;
    }
    if (_span.kind == SpanDragKind.keySlide) {
      final stagger =
          HardwareKeyboard.instance.isControlPressed &&
          HardwareKeyboard.instance.isAltPressed;
      final snapper = _snapTo(_targets);
      if (_span.updateKeySlide(
        frameAt,
        stagger: stagger,
        snap: snapper?.snap,
      )) {
        _pushKeyOverlay(ws);
        notifyListeners();
      }
      return;
    }
    if (!timeline_service.isConnected(ws)) return;
    final snapper = _snapTo(_targets);
    if (!_span.updateBar(frameAt, snap: snapper?.snap)) {
      return;
    }
    final b = _span.block!;
    if (_span.kind == SpanDragKind.slip) {
      _slip.slipBy(
        ws,
        b.leadId,
        _span.delta,
        barIn: b.leadIn,
        barOut: b.leadOut,
      );
      return;
    }
    // Both single-bar and multi-bar/group drags update the engine's in-memory
    // held overlay on quantized frame steps (0 SQLite writes until release).
    final part = switch (_span.kind) {
      SpanDragKind.head => 'head',
      SpanDragKind.tail => 'tail',
      _ => 'bar',
    };
    timeline_service.dragBarPart(
      ws,
      part,
      _span.delta / WorkspaceController.fps,
    );
    notifyListeners();
  }

  void _pushKeyOverlay(WorkspaceController ws) {
    if (!timeline_service.isConnected(ws) || _slideKeys.isEmpty) return;
    final fps = WorkspaceController.fps;
    final prop = _slideProperty ?? '';
    final buf = StringBuffer();
    for (final k in _slideKeys) {
      final to = _span.targetFrameFor(k.layer, k.frame);
      if (buf.isNotEmpty) buf.write(' ');
      buf
        ..write(k.layer)
        ..write('|')
        ..write(prop)
        ..write('|')
        ..write((k.frame / fps).toStringAsFixed(6))
        ..write(':')
        ..write((to / fps).toStringAsFixed(6));
    }
    timeline_service.dragKeyOverlay(ws, buf.toString());
  }

  /// Drag end. [keep] false = cancelled; commits range or keyframe batch in one undo step.
  void up({bool keep = true}) {
    _dragPointer = null;
    if (selectionBox != null) {
      if (keep) {
        _boxUp();
      } else {
        selectionBoxNotifier.value = null;
      }
      onDragStateChanged?.call();
      return;
    }
    if (_fade case final fd?) {
      final ws = workspace!;
      if (keep && timeline_service.isConnected(ws)) {
        ws.after(
          timeline_service.applyAudioFade(
            ws,
            fd.id,
            inF: fd.inF,
            outF: fd.outF,
            fadeInF: fd.fadeInF,
            fadeOutF: fd.fadeOutF,
            peak: fd.peak,
          ),
          (_, _) {
            _fade = null;
            ws.reread();
            notifyListeners();
          },
        );
      } else {
        _fade = null;
        notifyListeners();
      }
      return;
    }
    final ws = workspace!;
    final kind = _span.kind;
    if (kind == SpanDragKind.keySlide || kind == SpanDragKind.keyStretch) {
      final cache = _slideCache;
      final oldKeys = _slideKeys;
      final commit = keep && _span.moved && timeline_service.isConnected(ws);
      final targetMap = commit
          ? {
              for (final e in cache)
                (layer: e.layer, frame: e.frame): _span.targetFrameFor(
                  e.layer,
                  e.frame,
                ),
            }
          : const <SelectedKeyframe, int>{};
      final nextKeys = commit
          ? [
              for (final k in oldKeys)
                (layer: k.layer, frame: _span.targetFrameFor(k.layer, k.frame)),
            ]
          : const <SelectedKeyframe>[];
      _slideCache = const [];
      _slideKeys = const [];
      if (commit && targetMap.isNotEmpty) {
        // Hold preview until the committed snapshot arrives so keyframes never flicker back.
        _committing = true;
        onDragStateChanged?.call();
        ws.live.done(
          (m) {
            final touched = commitCachedKeyMoves(
              m,
              cache,
              (layer, frame) =>
                  targetMap[(layer: layer, frame: frame)] ?? frame,
            );
            // Clear the in-memory keyframe overlay atomically in the same render-thread batch.
            timeline_service.clearKeyOverlayInBatch(m);
            return touched;
          },
          (_) {
            _committing = false;
            _slideProperty = null;
            _span.clear();
            if (nextKeys.isNotEmpty) ws.pickKeys(nextKeys);
            ws.reread();
            notifyListeners();
          },
        );
        return;
      }
      timeline_service.dragKeyOverlay(ws, '');
      _slideProperty = null;
      _span.clear();
      onDragStateChanged?.call();
      notifyListeners();
      return;
    }

    final block = _span.block;
    final delta = _span.delta;
    final moved = _span.moved;
    final wasFullWork = _workWasFull;
    final oldDuration = _dragStartDuration;
    _workWasFull = false;
    _dragStartDuration = 0;

    if (block == null || !timeline_service.isConnected(ws)) {
      _span.clear();
      onDragStateChanged?.call();
      notifyListeners();
      return;
    }
    final commit = keep && moved && delta != 0;
    void finishClear() {
      _committing = false;
      _span.clear();
      notifyListeners();
    }

    if (keep && moved && ws.live.isOpen) {
      _committing = true;
      onDragStateChanged?.call();
      ws.live.letGo(keep: true, then: (_, _) => finishClear());
    } else {
      ws.live.letGo(keep: false);
      _span.clear();
      onDragStateChanged?.call();
      notifyListeners();
    }
    if (commit && wasFullWork && WorkspaceController.duration > oldDuration) {
      final (wFrom, _) = ws.work;
      ws.after(
        timeline_service.setWorkArea(
          ws,
          wFrom,
          WorkspaceController.duration / WorkspaceController.fps,
        ),
      );
    }
  }

  /// The frame of the keyframe on [l]'s lane [name] closest to [x], within the hit radius; null when none is.
  int? _keyNear(Layer l, String name, double x) {
    final lane = l.lanes.where((a) => a.name == name).firstOrNull;
    if (lane == null) return null;
    final v = _viewport.view;
    int? pickFrame;
    double pickDx = TimelineMetrics.keyPicked + 2;
    for (final k in lane.at) {
      final frame = (k * WorkspaceController.fps).round();
      final dx = (v.x(frame) - x).abs();
      if (dx <= pickDx) {
        pickDx = dx;
        pickFrame = frame;
      }
    }
    return pickFrame;
  }

  /// Click on a property lane: select keyframe, select span between two, or double-click to add.
  void tapUp(Offset p) {
    final ws = workspace!, r = _rows.rowAt(p.dy), v = _viewport.view;
    if (!timeline_service.isConnected(ws) ||
        r == null ||
        r.value == null ||
        RowFlags(ws).isEffectivelyLocked(r.l.id)) {
      return;
    }
    final name = r.value!,
        row = _rows.laneRow(r.l, name),
        pts = row.lane ?? const [];
    if (pts.isEmpty) return;
    if (_keyNear(r.l, name, p.dx) case final frame?) {
      ws.pickKeys([(layer: r.l.id, frame: frame)]);
      return;
    }
    final now = DateTime.now(),
        twice =
            _lanePressed != null &&
            now.difference(_lanePressed!) < kDoubleTapTimeout &&
            (p - _laneAt).distance < kDoubleTapSlop;
    _lanePressed = twice ? null : now;
    _laneAt = p;
    final f = v.frameAt(p.dx);
    if (twice) {
      return ws.after(
        timeline_service.addKeyframe(
          ws,
          r.l.id,
          name,
          math.max(0, f.round()) / WorkspaceController.fps,
        ),
      );
    }
    final from = pts.where((q) => q.$1 <= f).lastOrNull?.$1,
        between = from != null && pts.any((q) => q.$1 > f);
    if (between) {
      final add =
          HardwareKeyboard.instance.isShiftPressed ||
          HardwareKeyboard.instance.isMetaPressed;
      ws.pickStretch(r.l.id, name, from, add: add);
    } else {
      ws.clearStretch();
    }
  }

  /// Press: select keyframe or layer, or clear.
  void tapDown(Offset p) {
    final ws = workspace!, v = _viewport.view;
    final r = _rows.rowAt(p.dy);
    if (r == null) {
      // Below the rows: clear selection (inspector shows the project).
      ws.clearKeys();
      ws.select(null);
      return;
    }
    // A lane handles its own click, on pointer up.
    if (r.value != null) return;
    final i = r.i, l = r.l;
    final cy =
        i * TimelineMetrics.row -
        _viewport.verticalScroll +
        TimelineMetrics.row / 2;
    if (!RowFlags(ws).isEffectivelyLocked(l.id) &&
        (p.dy - cy).abs() <= TimelineMetrics.bar / 2 + 2) {
      int? best;
      var bd = TimelineMetrics.keyPicked + 2;
      for (final k in l.keys) {
        final d = (v.x(k) - p.dx).abs();
        if (d <= bd) {
          bd = d;
          best = k;
        }
      }
      if (best != null) {
        // Cmd/Shift toggles (picks.dart).
        final SelectedKeyframe key = (layer: l.id, frame: best);
        final k = clickKeys();
        return k.add || k.span
            ? ws.pickKeys(
                pickOnClick<SelectedKeyframe>(
                  now: ws.keys,
                  lead: null,
                  id: key,
                  add: true,
                ).picked,
              )
            : ws.pickKey(key);
      }
    }
    final f = v.frameAt(p.dx);
    if (f >= l.inF && f <= l.outF) {
      final k = clickKeys();
      // Skip redundant selection churn when grabbing an already-selected bar (keeps drag start jank-free).
      if (!k.add &&
          !k.span &&
          (ws.selected == l.id || ws.many.contains(l.id))) {
        return;
      }
      clickLayer(ws, l.id, order: [for (final k in ws.layers) k.id]);
    } else {
      ws.clearStretch();
    }
  }

  bool _onPale(WorkspaceController ws, Layer l, Offset p) {
    final w = _slip.wholeOf(ws, l);
    final v = _viewport.view;
    return w != null && p.dx >= v.x(w.$1) && p.dx <= v.x(w.$2);
  }

  /// Returns `true` for fade-in corner, `false` for fade-out corner, or `null` if [p]
  /// is not on an audio fade handle of row [i] / layer [l].
  bool? _fadeHandleAt(WorkspaceController ws, int i, Layer l, Offset p) {
    if (!layerHasAudio(l) || RowFlags(ws).isEffectivelyLocked(l.id)) {
      return null;
    }
    final v = _viewport.view;
    final a = v.x(l.inF), b = v.x(l.outF);
    if (b - a < 22) return null;
    final cy =
        i * TimelineMetrics.row -
        _viewport.verticalScroll +
        TimelineMetrics.row / 2;
    final barTop = cy - TimelineMetrics.bar / 2;
    if (p.dy < barTop - 2 || p.dy > barTop + 10) return null;
    final fade = readAudioFade(l, fps: WorkspaceController.fps);
    final inX = fade.fadeInF > 0 ? v.x(l.inF + fade.fadeInF) : a + 6;
    final outX = fade.fadeOutF > 0 ? v.x(l.outF - fade.fadeOutF) : b - 6;
    if ((p.dx - inX).abs() <= 6) return true;
    if ((p.dx - outX).abs() <= 6) return false;
    return null;
  }

  /// Whether [y] falls inside the vertical span of rows whose layer has selected keyframes.
  bool _inStretchHandleSpan(WorkspaceController ws, double y) {
    final pickedLayers = {for (final k in ws.keys) k.layer};
    if (pickedLayers.isEmpty) return false;
    double topY = double.infinity, botY = -double.infinity;
    final order = _rows.order;
    for (var i = 0; i < order.length; i++) {
      final li = order[i].layer;
      if (li >= 0 &&
          li < ws.layers.length &&
          pickedLayers.contains(ws.layers[li].id)) {
        final y0 = i * TimelineMetrics.row - _viewport.verticalScroll;
        final y1 = y0 + TimelineMetrics.row;
        if (y0 < topY) topY = y0;
        if (y1 > botY) botY = y1;
      }
    }
    return y >= topY && y <= botY;
  }

  /// Cursor for the pointer at [p].
  MouseCursor cursorAt(Offset p) {
    final ws = workspace!, v = _viewport.view;
    if (stretchHandles case (final lo, final hi)?
        when _inStretchHandleSpan(ws, p.dy)) {
      final lx = v.x(lo), hx = v.x(hi);
      if ((p.dx - lx).abs() <= 6 || (p.dx - hx).abs() <= 6) {
        return SystemMouseCursors.resizeLeftRight;
      }
    }
    final r = _rows.rowAt(p.dy);
    if (r == null) return MouseCursor.defer;
    final l = r.l, a = v.x(l.inF), b = v.x(l.outF);
    if (r.value case final n?) {
      final at = timeline_service.keyframeTimes(ws, l.id, n),
          f = v.frameAt(p.dx) / WorkspaceController.fps;
      return at.any(
                (k) =>
                    (v.x((k * WorkspaceController.fps).round()) - p.dx).abs() <=
                    TimelineMetrics.keyPicked + 2,
              ) ||
              (at.isNotEmpty && f > at.first && f < at.last)
          ? SystemMouseCursors.click
          : SystemMouseCursors.precise;
    }
    if (RowFlags(ws).isEffectivelyLocked(l.id) ||
        p.dx < a - 6 ||
        p.dx > b + 6) {
      return _onPale(ws, l, p)
          ? SystemMouseCursors.grab
          : SystemMouseCursors.precise;
    }
    if (_fadeHandleAt(ws, r.i, l, p) != null) {
      return SystemMouseCursors.resizeLeftRight;
    }
    if (l.keys.any(
      (k) => (v.x(k) - p.dx).abs() <= TimelineMetrics.keyPicked + 2,
    )) {
      return SystemMouseCursors.click;
    }
    return (p.dx - a).abs() <= 6 || (p.dx - b).abs() <= 6
        ? SystemMouseCursors.resizeLeftRight
        : SystemMouseCursors.grab;
  }

  bool _grab(Offset p) {
    final ws = workspace!, v = _viewport.view;
    final r = _rows.rowAt(p.dy);
    if (!timeline_service.isConnected(ws) || r == null) return false;
    // Stretch handles: near the left/right ends of a multi-key selection within its row span.
    if (stretchHandles case (final lo, final hi)?
        when _inStretchHandleSpan(ws, p.dy)) {
      final lx = v.x(lo), hx = v.x(hi);
      final left = (p.dx - lx).abs() <= 6;
      if (left || (p.dx - hx).abs() <= 6) {
        final keys = ws.keys.toList();
        _slideProperty = null;
        _slideKeys = keys;
        _slideCache = timeline_service.cacheSelectedSlide(ws, keys);
        _span.beginKeyStretch(
          keys: keys,
          anchorFrame: left ? hi : lo,
          fromFrame: lo,
          toFrame: hi,
        );
        _targets = ws.snapTargets(skip: {for (final k in keys) k.layer});
        if (ws.playing) ws.playing = false;
        return true;
      }
    }
    // Lane keyframes can be dragged in time.
    if (r.value != null) {
      final name = r.value!;
      if (RowFlags(ws).isEffectivelyLocked(r.l.id)) return true;
      if (_keyNear(r.l, name, p.dx) case final frame?) {
        final held = (layer: r.l.id, frame: frame),
            all = ws.keys.contains(held) ? ws.keys.toList() : [held];
        if (!ws.keys.contains(held)) ws.pickKey(held);
        if (ws.playing) ws.playing = false;
        _slideProperty = name;
        _slideKeys = all;
        _slideCache = timeline_service.cacheSelectedSlide(
          ws,
          all,
          property: name,
        );
        _span.beginKeySlide(keys: all, grabFrame: frame);
        _targets = ws.snapTargets(skip: {r.l.id});
        return true;
      }
      // Inside a selected stretch: slide both boundary keyframes together.
      if (ws.stretches
              .where((s) => s.layer == r.l.id && s.name == name)
              .firstOrNull
          case final s?) {
        final f = v.frameAt(p.dx);
        if (f >= s.from && f <= s.to) {
          final both = [
            (layer: r.l.id, frame: s.from),
            (layer: r.l.id, frame: s.to),
          ];
          if (ws.playing) ws.playing = false;
          _slideProperty = name;
          _slideKeys = both;
          _slideCache = timeline_service.cacheSelectedSlide(
            ws,
            both,
            property: name,
          );
          _span.beginKeySlide(keys: both, grabFrame: f.round());
          _targets = ws.snapTargets(skip: {r.l.id, ...ws.many});
          return true;
        }
      }
      return true;
    }
    final l = r.l, a = v.x(l.inF), b = v.x(l.outF);
    final off = p.dx < a - 6 || p.dx > b + 6;
    if (RowFlags(workspace!).isEffectivelyLocked(l.id) ||
        (off && !_onPale(ws, l, p))) {
      return false;
    }
    if (_fadeHandleAt(ws, r.i, l, p) case final isIn?) {
      final vol =
          timeline_service.layerValue(
            ws,
            l.id,
            'volume',
            l.inF / WorkspaceController.fps,
          ) ??
          1.0;
      final fade = readAudioFade(
        l,
        fps: WorkspaceController.fps,
        fallbackPeak: vol,
      );
      ws.select(l.id);
      if (ws.playing) ws.playing = false;
      _fade = (
        id: l.id,
        isIn: isIn,
        inF: l.inF,
        outF: l.outF,
        fadeInF: fade.fadeInF,
        fadeOutF: fade.fadeOutF,
        peak: fade.peak,
      );
      notifyListeners();
      return true;
    }
    // Closest key within hit radius (not first-wins, which grabs wrong at dense zoom).
    int? pickK;
    double pickDx = TimelineMetrics.keyPicked + 2;
    for (final k in l.keys) {
      final dx = (v.x(k) - p.dx).abs();
      if (dx <= pickDx) {
        pickDx = dx;
        pickK = k;
      }
    }
    if (pickK case final k?) {
      final held = (layer: l.id, frame: k),
          all = ws.keys.contains(held) ? ws.keys.toList() : [held];
      if (!ws.keys.contains(held)) ws.pickKey(held);
      if (ws.playing) ws.playing = false;
      _slideProperty = null;
      _slideKeys = all;
      _slideCache = timeline_service.cacheSelectedSlide(ws, all);
      _span.beginKeySlide(keys: all, grabFrame: k);
      _targets = ws.snapTargets(skip: {l.id});
      return true;
    }

    final kind = off
        ? SpanDragKind.slip
        : (p.dx - b).abs() <= 6
        ? SpanDragKind.tail
        : ((p.dx - a).abs() <= 6 ? SpanDragKind.head : SpanDragKind.bar);
    // Keep multi-selection when grabbing one of the selected bars; avoid redundant select rebuilds.
    if (ws.selected != l.id &&
        !(kind == SpanDragKind.bar &&
            ws.many.length > 1 &&
            ws.many.contains(l.id))) {
      ws.select(l.id);
    }
    if (ws.playing) ws.playing = false;
    _dragStartDuration = WorkspaceController.duration;
    final (_, workTo) = ws.work;
    _workWasFull =
        (workTo * WorkspaceController.fps).round() >= _dragStartDuration - 1;

    final Set<int> members;
    var minIn = l.inF;
    var maxOut = l.outF;
    if (kind == SpanDragKind.bar) {
      final seeds = <int>{
        l.id,
        if (ws.many.length > 1 && ws.many.contains(l.id)) ...ws.many,
      };
      final byId = {for (final k in ws.layers) k.id: k};
      members = {l.id, ...timeline_service.expandWithDescendants(ws, seeds)};
      for (final id in members) {
        if (byId[id] case final layer?) {
          if (layer.inF < minIn) minIn = layer.inF;
          if (layer.outF > maxOut) maxOut = layer.outF;
        }
      }
      if (members.length > 1) {
        ws.live.holdBars([
          l.id,
          for (final id in members)
            if (id != l.id) id,
        ]);
      } else {
        ws.live.hold(l.id);
      }
    } else {
      members = {l.id};
      ws.live.hold(l.id);
    }

    _slip.start(ws, l);
    if (off && (ws.frame < l.inF || ws.frame >= l.outF)) ws.frame = l.inF;
    _targets = ws.snapTargets(skip: {...members, ...ws.many});
    _span.beginBar(
      kind: kind,
      block: SpanBlock(
        leadId: l.id,
        leadIn: l.inF,
        leadOut: l.outF,
        memberIds: members,
        minIn: minIn,
        maxOut: maxOut,
        sourceBounds: _slip.whole,
      ),
      grabFrame: v.frameAt(p.dx),
    );
    return true;
  }

  @override
  void dispose() {
    cursorNotifier.dispose();
    selectionBoxNotifier.dispose();
    super.dispose();
  }
}
