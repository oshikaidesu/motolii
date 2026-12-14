// Pointer handling on the track area: hover cursors, auto-scroll, and dispatching drags and clicks.
// Delegates horizontal math to [TimelineSpanDrag], clicks/marquee to [TrackTapSelection],
// keyframe slide/stretch commits to [TrackKeyframeDrag], and bar/trim/slip commits to [TrackBarCommit].
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:motolii/widgets/gestures/gestures.dart' show Gestures;

import 'package:motolii/workspace/easing/ease.dart' show Ease, EaseKind;
import 'package:motolii/workspace/easing/ease_text.dart' show said;
import 'package:motolii/workspace/state/ease/ease_writes.dart'
    show liveEase, settleEase;
import 'package:motolii/workspace/state/layer.dart' show SelectedKeyframe;
import 'package:motolii/workspace/state/live_edit.dart';
import 'package:motolii/workspace/state/timeline/timeline_grid.dart';
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    show commitBarOpacityFade;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/frame_snap.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_hit.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_span_drag.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/timeline/track_bar_commit.dart';
import 'package:motolii/workspace/timeline/track_keyframe_drag.dart';
import 'package:motolii/workspace/timeline/track_tap.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// Explicit interaction phase of the single timeline pointer state machine.
enum TimelineDragPhase {
  idle,
  armed,
  barMove,
  barTrimHead,
  barTrimTail,
  barSlip,
  keySlide,
  keyStretch,
  laneCurveBend,
  marquee,
  committing,
}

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

  // Pure horizontal range & keyframe drag calculator and dedicated gesture delegates.
  final _span = TimelineSpanDrag();
  final _keys = TrackKeyframeDrag();
  final _bars = TrackBarCommit();
  final _tap = TrackTapSelection();
  // Holds the final preview until the engine's committed snapshot arrives and guards late callbacks.
  final _commit = PendingCommit();

  // Single-pointer state machine: hit-tests once on pointer down and latches the hit across drag slop.
  int? _activePointer;
  Offset? _pointerDownPos;
  TrackHit? _pointerDownHit;
  bool _pointerDragging = false;

  void _clearPointerState() {
    _activePointer = null;
    _pointerDownPos = null;
    _pointerDownHit = null;
    _pointerDragging = false;
  }

  // Snap targets collected once at drag start.
  List<SnapTarget> _targets = const [];

  /// Separate notifier for hover cursor changes (never repaints the tracks canvas).
  final cursorNotifier = ValueNotifier<MouseCursor>(MouseCursor.defer);
  MouseCursor get cursor => cursorNotifier.value;

  /// Hovered bar trim edge `(id, isHead)` for crisp edge grip highlighting, or null.
  final hoveredTrimNotifier = ValueNotifier<({int id, bool isHead})?>(null);
  ({int id, bool isHead})? get hoveredTrim => hoveredTrimNotifier.value;

  /// Active head/tail trim edge readout for the live time HUD pill, or null when idle.
  ({int id, bool isHead, int frame, int delta})? get activeTrimHud {
    final b = _span.block;
    if (!_span.active || b == null) return null;
    if (_span.kind == SpanDragKind.head) {
      return (
        id: b.leadId,
        isHead: true,
        frame: b.leadIn + _span.delta,
        delta: _span.delta,
      );
    }
    if (_span.kind == SpanDragKind.tail) {
      return (
        id: b.leadId,
        isHead: false,
        frame: b.leadOut + _span.delta,
        delta: _span.delta,
      );
    }
    return null;
  }

  /// Separate notifier for the lasso selection box (never repaints the tracks canvas during bar drags).
  final selectionBoxNotifier = ValueNotifier<(Offset, Offset)?>(null);
  (Offset, Offset)? get selectionBox => selectionBoxNotifier.value;

  /// Current snap target (for guide line + indicator), or null.
  SnapTarget? get snappedAt => _span.snappedAt;

  /// Trim handle currently hitting its media source boundary, or null.
  ({int id, bool isHead})? get limitEdge => _span.limitEdge;

  /// Trim handle currently performing an Option+drag group bulk trim, or null.
  ({int id, bool isHead})? get bulkTrimEdge {
    final b = _span.block;
    if (b == null || !_span.isTrimmingChildren) return null;
    return (id: b.leadId, isHead: _span.kind == SpanDragKind.head);
  }

  /// Live range preview `(inF, outF)` for layer [id] while a bar drag is active, or null if unaffected.
  ({int inF, int outF})? barRangePreview(int? id, int inF, int outF) =>
      _span.previewBar(id, inF, outF);

  /// Live preview frame for a keyframe at `(layerId, origFrame)` during bar/keyframe drags.
  /// When [property] is given (a single property lane), only moves if that lane's key (or a bar summary key) is sliding.
  int previewKeyFrame(int? layerId, int origFrame, {String? property}) =>
      _span.previewKeyFrame(layerId, origFrame, property: property);

  /// Stretch handles when >= 2 keyframes are selected, tracking live stretch endpoints.
  (int, int)? get stretchHandles => _keys.stretchHandles(workspace, _span);

  /// Hover: update cursor and hovered trim edge highlight.
  void hover(Offset p) {
    if (_curveBend != null) {
      cursorNotifier.value = SystemMouseCursors.resizeUpDown;
      return;
    }
    final hit = hitAt(p);
    final c = (hit is LaneStretchHit && HardwareKeyboard.instance.isAltPressed)
        ? SystemMouseCursors.resizeUpDown
        : cursorForTrackHit(hit);
    if (c != cursorNotifier.value) cursorNotifier.value = c;
    final trim = hit is BarTrimHit
        ? (id: hit.layer.id, isHead: hit.isHead)
        : null;
    if (trim != hoveredTrimNotifier.value) hoveredTrimNotifier.value = trim;
  }

  /// Clears hover cursor and trim edge highlight when the pointer leaves the tracks area.
  void clearHover() {
    if (cursorNotifier.value != MouseCursor.defer) {
      cursorNotifier.value = MouseCursor.defer;
    }
    if (hoveredTrimNotifier.value != null) {
      hoveredTrimNotifier.value = null;
    }
  }

  static const _edgeMargin = 40.0;
  static const _edgeSpeedPerSec = 420.0;
  Offset? _dragPointer;

  /// Callback invoked when a track drag starts/ends so the pane can drive continuous horizontal edge auto-scroll.
  VoidCallback? onDragStateChanged;

  // Live opacity fade-in / fade-out drag on a bar's upper corner handle.
  ({int layerId, bool isHead, int inF, int outF, int origFrames, int frames})?
  _fadeDrag;

  /// Live preview fade duration in frames for [layerId] while dragging its fade corner.
  int previewFade(int layerId, {required bool isHead, required int fallback}) {
    final fd = _fadeDrag;
    if (fd != null && fd.layerId == layerId && fd.isHead == isHead) {
      return fd.frames;
    }
    return fallback;
  }

  // Ableton-style Option+drag curve bending directly on an open property lane segment.
  ({int layerId, String property, double atSec, double startY, double sign})?
  _curveBend;
  Ease? _curveBendEase;

  static Ease _bendEaseFor(double bend) {
    final b = bend.clamp(-1.0, 1.0);
    if (b.abs() < 0.03) {
      return const Ease(
        EaseKind.bezier,
        Offset(0.33, 0.33),
        Offset(0.67, 0.67),
      );
    }
    if (b > 0) {
      // Convex upward arc (ease-out).
      return Ease(
        EaseKind.bezier,
        Offset(0.33 - 0.28 * b, 0.33 + 0.62 * b),
        Offset(0.67 - 0.32 * b, 0.67 + 0.32 * b),
      );
    }
    final n = -b;
    // Concave downward arc (ease-in).
    return Ease(
      EaseKind.bezier,
      Offset(0.33 + 0.32 * n, 0.33 - 0.32 * n),
      Offset(0.67 + 0.28 * n, 0.67 - 0.62 * n),
    );
  }

  /// Current explicit phase of the timeline pointer state machine.
  TimelineDragPhase get phase {
    if (_commit.isPending) return TimelineDragPhase.committing;
    if (_curveBend != null) return TimelineDragPhase.laneCurveBend;
    if (_fadeDrag != null) {
      return _fadeDrag!.isHead
          ? TimelineDragPhase.barTrimHead
          : TimelineDragPhase.barTrimTail;
    }
    if (selectionBox != null) return TimelineDragPhase.marquee;
    if (_span.active) {
      return switch (_span.kind) {
        SpanDragKind.bar => TimelineDragPhase.barMove,
        SpanDragKind.head => TimelineDragPhase.barTrimHead,
        SpanDragKind.tail => TimelineDragPhase.barTrimTail,
        SpanDragKind.slip => TimelineDragPhase.barSlip,
        SpanDragKind.keySlide => TimelineDragPhase.keySlide,
        SpanDragKind.keyStretch => TimelineDragPhase.keyStretch,
        SpanDragKind.none => TimelineDragPhase.idle,
      };
    }
    return _activePointer != null
        ? TimelineDragPhase.armed
        : TimelineDragPhase.idle;
  }

  /// True while a primary pointer is held on the tracks (before or during drag).
  bool get isPointerActive => _activePointer != null;

  /// Whether any track drag (bar, fade, keyframe slide/stretch, curve bend, or selection box) is active.
  bool get isDragging =>
      (!_commit.isPending && _span.active) ||
      _fadeDrag != null ||
      _curveBend != null ||
      selectionBox != null;

  /// Furthest right frame of the active drag (used so edge auto-scroll never hits a wall while extending right).
  int? get liveMaxFrame => _span.liveMaxFrame;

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

  /// Unified pointer down: hit-tests once, latches the target, and runs immediate selection.
  void pointerDown(int pointer, Offset p) {
    if (_activePointer != null) return;
    _activePointer = pointer;
    _pointerDownPos = p;
    _pointerDragging = false;
    final hit = hitAt(p);
    _pointerDownHit = hit;
    _tap.tapDownHit(workspace!, _viewport, p, hit);
  }

  /// Unified pointer move: arms a drag once past [Gestures.dragSlop] using the latched down hit.
  void pointerMove(int pointer, Offset p) {
    if (pointer != _activePointer) return;
    if (!_pointerDragging) {
      final origin = _pointerDownPos!;
      if ((p - origin).distance < Gestures.dragSlop) return;
      _pointerDragging = true;
      _beginDragAt(origin, _pointerDownHit ?? hitAt(origin));
    }
    move(p);
  }

  /// Unified pointer up: finishes drag or runs plain-click release on the latched down hit.
  void pointerUp(int pointer, Offset p) {
    if (pointer != _activePointer) return;
    final wasDragging = _pointerDragging;
    final downPos = _pointerDownPos ?? p;
    final downHit = _pointerDownHit;
    _clearPointerState();
    if (wasDragging) {
      up(keep: true);
    } else {
      _tap.tapUpHit(workspace!, _viewport, downPos, downHit, hitAt);
    }
  }

  /// Unified pointer cancel: reverts any active drag without committing.
  void pointerCancel(int pointer) {
    if (pointer != _activePointer) return;
    final wasDragging = _pointerDragging;
    _clearPointerState();
    _tap.clearPending();
    if (wasDragging) up(keep: false);
  }

  /// Starts sliding a vertical slice of keyframes from the pinned Summary row.
  bool beginSummarySlide(List<SelectedKeyframe> keys, int grabFrame) {
    final ws = workspace;
    if (ws == null || !projectOpen(ws) || keys.isEmpty) return false;
    final wasPending = _commit.isPending;
    _commit.reset();
    if (wasPending) {
      _keys.clear();
      _span.clear();
    }
    _targets = _keys.beginKeyBatchSlide(
      ws,
      _span,
      keys: keys,
      grabFrame: grabFrame,
      snapAnchorFrame: grabFrame,
      onCancel: _onLiveCancelled,
    );
    _viewport.freezeScale();
    onDragStateChanged?.call();
    notifyListeners();
    return true;
  }

  /// Starts stretching the currently selected keyframes from the pinned Summary row.
  bool beginSummaryStretch({
    required bool isLeft,
    required int lo,
    required int hi,
  }) {
    final ws = workspace;
    if (ws == null || !projectOpen(ws) || ws.keys.length < 2) return false;
    final wasPending = _commit.isPending;
    _commit.reset();
    if (wasPending) {
      _keys.clear();
      _span.clear();
    }
    _targets = _keys.beginKeyStretch(
      ws,
      _span,
      isLeft: isLeft,
      lo: lo,
      hi: hi,
      onCancel: _onLiveCancelled,
    );
    _viewport.freezeScale();
    onDragStateChanged?.call();
    notifyListeners();
    return true;
  }

  /// Drag start: bar, keyframe, or selection box.
  void down(Offset p) => _beginDragAt(p, hitAt(p));

  void _beginDragAt(Offset p, TrackHit hit) {
    _tap.clearPending();
    final wasPending = _commit.isPending;
    _commit.reset();
    if (wasPending) {
      _keys.clear();
      _span.clear();
    }
    _dragPointer = p;
    if (!_grabHit(p, hit)) {
      selectionBoxNotifier.value = (p, p);
    } else if (_span.active) {
      // Lock horizontal scale across ALL bar and keyframe drags so extending right
      // never shrinks pixelsPerFrame mid-gesture.
      _viewport.freezeScale();
    }
    onDragStateChanged?.call();
  }

  /// Drag update: pure local math + CustomPainter repaint only (no widget rebuilds or SQLite writes).
  void move(Offset p, {bool fromAutoScroll = false}) {
    _dragPointer = p;
    if (_fadeDrag case final fd?) {
      final f = _viewport.view.frameAt(p.dx).round();
      final maxLen = math.max(0, fd.outF - fd.inF);
      final next = fd.isHead
          ? (f - fd.inF).clamp(0, maxLen)
          : (fd.outF - f).clamp(0, maxLen);
      if (next != fd.frames) {
        _fadeDrag = (
          layerId: fd.layerId,
          isHead: fd.isHead,
          inF: fd.inF,
          outF: fd.outF,
          origFrames: fd.origFrames,
          frames: next,
        );
        notifyListeners();
      }
      return;
    }
    if (_curveBend case final bend?) {
      final ws = workspace;
      if (ws == null || !projectOpen(ws)) return;
      final amount = ((bend.startY - p.dy) / 72.0 * bend.sign).clamp(-1.0, 1.0);
      final next = _bendEaseFor(amount);
      _curveBendEase = next;
      liveEase(ws, next, [(bend.layerId, bend.property, bend.atSec)]);
      notifyListeners();
      return;
    }
    if (selectionBox case (final from, _)?) {
      selectionBoxNotifier.value = (from, p);
      return;
    }
    if (!_span.active) return;
    final ws = workspace!;
    final frameAt = _viewport.view.frameAt(p.dx);
    if (_span.kind == SpanDragKind.keyStretch) {
      final snapper = _snapTo(_targets);
      if (_span.updateKeyStretch(frameAt, snap: snapper?.snap)) {
        _keys.pushOverlay(ws, _span);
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
        _keys.pushOverlay(ws, _span);
        notifyListeners();
      }
      return;
    }
    if (!projectOpen(ws)) return;
    final snapper = _snapTo(_targets);
    if (!_span.updateBar(
      frameAt,
      snap: snapper?.snap,
      trimChildren: HardwareKeyboard.instance.isAltPressed,
    )) {
      return;
    }
    if (_bars.pushUpdate(ws, _span, _slip)) {
      notifyListeners();
    }
  }

  void _onLiveCancelled() {
    _bars.clearOnCancel(workspace);
    _dragPointer = null;
    _fadeDrag = null;
    _curveBend = null;
    _curveBendEase = null;
    _keys.clear();
    _clearPointerState();
    _tap.clearPending();
    _span.clear();
    onDragStateChanged?.call();
    notifyListeners();
  }

  /// Drag end. [keep] false = cancelled; commits range or keyframe batch in one undo step.
  void up({bool keep = true}) {
    _dragPointer = null;
    if (!keep) {
      _clearPointerState();
      _tap.clearPending();
    }
    if (_fadeDrag case final fd?) {
      _fadeDrag = null;
      final ws = workspace;
      if (keep && ws != null && projectOpen(ws) && fd.frames != fd.origFrames) {
        commitBarOpacityFade(
          ws,
          layerId: fd.layerId,
          isHead: fd.isHead,
          inF: fd.inF,
          outF: fd.outF,
          origFrames: fd.origFrames,
          frames: fd.frames,
        );
      }
      onDragStateChanged?.call();
      notifyListeners();
      return;
    }
    if (_curveBend case final bend?) {
      final ease = _curveBendEase;
      _curveBend = null;
      _curveBendEase = null;
      final ws = workspace;
      if (ws != null) {
        if (keep && ease != null) {
          settleEase(ws, said(ease), [
            (bend.layerId, bend.property, bend.atSec),
          ], (_) {});
        } else {
          ws.live.cancel();
        }
      }
      onDragStateChanged?.call();
      notifyListeners();
      return;
    }
    if (selectionBox case final box?) {
      selectionBoxNotifier.value = null;
      if (keep) {
        _tap.commitBoxSelection(workspace!, _viewport, _rows, box, hitAt);
      }
      onDragStateChanged?.call();
      return;
    }
    final ws = workspace!;
    final kind = _span.kind;
    if (kind == SpanDragKind.keySlide || kind == SpanDragKind.keyStretch) {
      _keys.finish(
        ws,
        _span,
        _commit,
        keep: keep,
        kind: kind,
        onDragStateChanged: onDragStateChanged,
        onNotify: notifyListeners,
      );
      return;
    }
    _bars.finish(
      ws,
      _span,
      _commit,
      keep: keep,
      kind: kind,
      onDragStateChanged: onDragStateChanged,
      onNotify: notifyListeners,
    );
  }

  /// Unified hit-test at [p] shared by hover cursor, click, and drag pickup.
  TrackHit hitAt(Offset p) => hitTestTrack(
    ws: workspace!,
    viewport: _viewport,
    rows: _rows,
    p: p,
    stretchHandles: stretchHandles,
    slipRangeOf: (l) => _slip.wholeOf(workspace!, l),
  );

  /// Click release (only fires when the gesture did not become a drag).
  void tapUp(Offset p) => _tap.tapUpHit(workspace!, _viewport, p, null, hitAt);

  bool _grabHit(Offset p, TrackHit hit) {
    final ws = workspace!, v = _viewport.view;
    if (!projectOpen(ws)) return false;

    switch (hit) {
      case StretchHandleHit(:final isLeft, :final lo, :final hi):
        _targets = _keys.beginKeyStretch(
          ws,
          _span,
          isLeft: isLeft,
          lo: lo,
          hi: hi,
          onCancel: _onLiveCancelled,
        );
        return true;

      case LaneKeyHit(:final layer, :final property, :final frame):
        _targets = _keys.beginKeySlide(
          ws,
          _span,
          layerId: layer.id,
          frame: frame,
          grabFrame: v.frameAt(p.dx),
          property: property,
          onCancel: _onLiveCancelled,
        );
        return true;

      case LaneStretchHit(:final layer, :final property, :final fromFrame):
        if (HardwareKeyboard.instance.isAltPressed) {
          // Ableton-style Option+drag directly on an automation lane segment bends its curve live.
          final fps = ws.composition.frameRate;
          final lane = layer.lanes.where((a) => a.name == property).firstOrNull;
          var sign = 1.0;
          if (lane != null) {
            final idx = lane.at.indexWhere(
              (s) => (s * fps).round() == fromFrame,
            );
            if (idx >= 0 && idx + 1 < lane.values.length) {
              if (lane.values[idx + 1] < lane.values[idx]) sign = -1.0;
            }
          }
          _curveBend = (
            layerId: layer.id,
            property: property,
            atSec: fromFrame / fps,
            startY: p.dy,
            sign: sign,
          );
          _curveBendEase = null;
          cursorNotifier.value = SystemMouseCursors.resizeUpDown;
          return true;
        }
        final targets = _keys.beginStretchSlide(
          ws,
          _span,
          layerId: layer.id,
          property: property,
          frameAt: v.frameAt(p.dx),
          onCancel: _onLiveCancelled,
        );
        if (targets == null) return false;
        _targets = targets;
        return true;

      case LaneBlankHit():
        return false;

      case BarKeyHit(:final layer, :final frame):
        _targets = _keys.beginKeySlide(
          ws,
          _span,
          layerId: layer.id,
          frame: frame,
          grabFrame: v.frameAt(p.dx),
          onCancel: _onLiveCancelled,
        );
        return true;

      case BarSlipHit(:final layer):
        _targets = _bars.beginBarDrag(
          ws,
          _span,
          _slip,
          _viewport,
          layer: layer,
          kind: SpanDragKind.slip,
          p: p,
          onCancel: _onLiveCancelled,
        );
        return true;
      case BarFadeHit(:final layer, :final isHead):
        final fps = ws.composition.frameRate;
        final opLane = layer.lanes
            .where((a) => a.name == 'opacity')
            .firstOrNull;
        var curFade = 0;
        if (opLane != null &&
            opLane.at.length >= 2 &&
            opLane.values.length == opLane.at.length) {
          final kf = [for (final s in opLane.at) (s * fps).round()];
          if (isHead &&
              (kf.first - layer.inF).abs() <= 1 &&
              opLane.values.first <= 0.05 &&
              opLane.values[1] >= 0.95) {
            curFade = (kf[1] - layer.inF).clamp(0, layer.outF - layer.inF);
          } else if (!isHead &&
              (kf.last - layer.outF).abs() <= 1 &&
              opLane.values.last <= 0.05 &&
              opLane.values[kf.length - 2] >= 0.95) {
            curFade = (layer.outF - kf[kf.length - 2]).clamp(
              0,
              layer.outF - layer.inF,
            );
          }
        }
        _fadeDrag = (
          layerId: layer.id,
          isHead: isHead,
          inF: layer.inF,
          outF: layer.outF,
          origFrames: curFade,
          frames: curFade,
        );
        return true;
      case BarTrimHit(:final layer, :final isHead):
        _targets = _bars.beginBarDrag(
          ws,
          _span,
          _slip,
          _viewport,
          layer: layer,
          kind: isHead ? SpanDragKind.head : SpanDragKind.tail,
          p: p,
          onCancel: _onLiveCancelled,
        );
        return true;
      case BarBodyHit(:final layer):
        _targets = _bars.beginBarDrag(
          ws,
          _span,
          _slip,
          _viewport,
          layer: layer,
          kind: SpanDragKind.bar,
          p: p,
          onCancel: _onLiveCancelled,
        );
        return true;

      case EmptyTrackHit():
        return false;
    }
  }

  @override
  void dispose() {
    cursorNotifier.dispose();
    hoveredTrimNotifier.dispose();
    selectionBoxNotifier.dispose();
    super.dispose();
  }
}
