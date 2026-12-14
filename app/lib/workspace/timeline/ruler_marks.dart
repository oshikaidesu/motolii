// The ruler's marks and what a drag on the ruler does: it scrubs the playhead, moves the work area, or moves a marker.
// The project's markers work locators. A marker can be dragged by its flag and keeps its name;
// dragging it off the ruler, up or down, deletes it. Each of these is one undo step.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kDoubleTapSlop, kDoubleTapTimeout;
import 'package:flutter/services.dart';

import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/widgets/gestures/gestures.dart' show Gestures;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/live_edit.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/frame_snap.dart';
import 'package:motolii/workspace/state/timeline/timeline_grid.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

/// Which interactive zone of the 2-tier ruler the pointer is hovering over.
enum RulerHover { none, loopIn, loopOut, loopBody, loopLane, marker, scrub }

/// The work area and the markers as the ruler draws them, and the drag in hand on the ruler.
/// It notifies its listeners when a drag changes what the ruler draws.
class RulerMarks extends ChangeNotifier {
  /// The marks of the workspace that `workspaceOf` returns, laid out by `viewport`.
  /// `snapTo` gives the snapping to a set of frames, or null while snapping is off.
  RulerMarks({
    required this._workspaceOf,
    required this._viewport,
    required this._snapTo,
  });

  final WorkspaceController? Function() _workspaceOf;
  final TimelineViewport _viewport;
  final FrameSnap? Function(List<SnapTarget> targets) _snapTo;

  /// The workspace the timeline is shown in, read each time it is needed.
  WorkspaceController? get workspace => _workspaceOf();

  /// The first frame of the work area as the ruler draws it. It follows the pointer while the work area is dragged.
  int get workIn => _workIn;
  int _workIn = 0;

  /// The frame where the work area ends, as the ruler draws it.
  int get workOut => _workOut;
  int _workOut = 0;

  int? _workDrag; // 0 in, 1 out, 2 slide body, 3 paint new range, null scrub
  double _workGrab = 0;
  int _workPaintAnchor = 0;
  // Ableton-style vertical drag on the timecode ruler acts as magnifying-glass zoom;
  // Option/Alt+drag horizontally on the timecode ruler sweeps a Time Selection.
  bool _rulerZooming = false;
  bool _timeSelecting = false;
  int _timeSelectAnchor = 0;
  double _zoomStartY = 0;
  double _zoomStartLevel = 1;
  int _zoomAnchorFrame = 0;
  final _workCommit = PendingCommit();
  int? _activePointer;
  Offset? _downPos;
  bool _pointerDragging = false;
  DateTime? _lastTapAt;
  Offset _lastTapPos = Offset.zero;

  /// Callback fired when vertical ruler drag zooms the viewport (so Follow auto-pauses).
  VoidCallback? onViewportInteracted;

  /// Current hovered zone on the ruler (for loop handle/body highlights).
  RulerHover get hoverZone => _hoverZone;
  RulerHover _hoverZone = RulerHover.none;

  /// Active loop drag mode (`0` in, `1` out, `2` slide, `3` paint-new), or null.
  int? get activeLoopDrag => _workDrag;

  /// Cursor for the ruler's MouseRegion (updates without rebuilding timeline widgets).
  final ValueNotifier<MouseCursor> cursorNotifier = ValueNotifier(
    MouseCursor.defer,
  );

  static const double _handleHitPx = 10.0;

  @override
  void dispose() {
    cursorNotifier.dispose();
    super.dispose();
  }

  /// Classifies which zone of the 2-tier ruler lies under [p].
  RulerHover hitZone(Offset p) {
    final ws = workspace;
    if (ws == null) return RulerHover.none;
    if (p.dy <= TimelineMetrics.band + 1) {
      final v = _viewport.view;
      final a = v.x(_workIn), b = v.x(_workOut);
      final isCustom = _workIn > 0 || _workOut != ws.composition.duration;
      // Prefer the nearest handle when the loop range is very narrow.
      final da = (p.dx - a).abs(), db = (p.dx - b).abs();
      if (da <= _handleHitPx && da <= db) return RulerHover.loopIn;
      if (db <= _handleHitPx) return RulerHover.loopOut;
      if (p.dx > a && p.dx < b && isCustom) return RulerHover.loopBody;
      return RulerHover.loopLane;
    }
    if (flagAt(p) != null) return RulerHover.marker;
    return RulerHover.scrub;
  }

  MouseCursor _cursorFor(RulerHover z) {
    if (_rulerZooming) return SystemMouseCursors.resizeUpDown;
    if (_timeSelecting) return SystemMouseCursors.resizeLeftRight;
    if (_workDrag == 0 || _workDrag == 1) {
      return SystemMouseCursors.resizeLeftRight;
    }
    if (_workDrag == 2) return SystemMouseCursors.grabbing;
    if (_workDrag == 3) return SystemMouseCursors.resizeLeftRight;
    if (_markHeld != null) return SystemMouseCursors.grabbing;
    return switch (z) {
      RulerHover.loopIn ||
      RulerHover.loopOut => SystemMouseCursors.resizeLeftRight,
      RulerHover.loopBody || RulerHover.marker => SystemMouseCursors.grab,
      RulerHover.loopLane => SystemMouseCursors.click,
      RulerHover.scrub || RulerHover.none => MouseCursor.defer,
    };
  }

  void _syncCursor() {
    final next = _cursorFor(_hoverZone);
    if (cursorNotifier.value != next) cursorNotifier.value = next;
  }

  /// Updates ruler hover highlight and cursor without rebuilding widgets.
  void hover(Offset p) {
    final next = hitZone(p);
    if (next != _hoverZone) {
      _hoverZone = next;
      notifyListeners();
    }
    _syncCursor();
  }

  /// Clears hover highlight when pointer exits the ruler.
  void clearHover() {
    if (_hoverZone != RulerHover.none) {
      _hoverZone = RulerHover.none;
      notifyListeners();
    }
    _syncCursor();
  }

  (double, String)? _markHeld;
  int _markTo = 0;
  // Where on its flag the marker was grabbed, in frames.
  // It is kept during the drag
  // Without it the marker jumped to the pointer, and one grabbed by the end of its name moved 0.47 s.
  double _markGrab = 0;
  bool _markOff = false;

  /// Whether a marker, work-area, time-selection, or ruler-zoom drag is currently in progress.
  bool get isDragging =>
      _markHeld != null || _workDrag != null || _rulerZooming || _timeSelecting;

  /// Takes the project's work area, unless it is being dragged. Called while the timeline is built, so it does not
  /// notify.
  void takeWorkArea() {
    if (_workDrag == null && !_workCommit.isPending) {
      final ws = workspace!;
      final (from, to) = ws.work;
      final fps = ws.composition.frameRate;
      _workIn = (from * fps).round();
      _workOut = (to * fps).round();
    }
  }

  /// The marker whose flag is under the pointer [p], if any.
  (double, String)? flagAt(Offset p) {
    if (p.dy < TimelineMetrics.band + 1 || p.dy > TimelineMetrics.band + 15) {
      return null;
    }
    final ws = workspace!;
    final fps = ws.composition.frameRate;
    final view = _viewport.view;
    final xs = [
      for (final m in ws.marks) view.x((m.$1 * fps).round()).roundToDouble(),
    ];
    for (final m in ws.marks.reversed) {
      final x = view.x((m.$1 * fps).round()).roundToDouble();
      if (p.dx >= x - 2 && p.dx <= x + markerFlagRoom(m.$2, x, xs)) return m;
    }
    return null;
  }

  bool _cancelled = false;
  int _workStartIn = 0;
  int _workStartOut = 0;

  /// Unified single-pointer down on the ruler.
  void pointerDown(int pointer, Offset p) {
    if (_activePointer != null) return;
    _activePointer = pointer;
    _downPos = p;
    _pointerDragging = false;
    down(p);
  }

  /// Unified single-pointer move on the ruler.
  void pointerMove(int pointer, Offset p) {
    if (pointer != _activePointer) return;
    if (!_pointerDragging &&
        _downPos != null &&
        (p - _downPos!).distance >= Gestures.dragSlop) {
      _pointerDragging = true;
      // Ableton Beat-Time Ruler convention: predominantly vertical drag zooms around cursor X.
      if (_workDrag == null && _markHeld == null) {
        final d = p - _downPos!;
        if (d.dy.abs() > d.dx.abs() * 1.15) {
          _rulerZooming = true;
          _timeSelecting = false;
          _zoomStartY = _downPos!.dy;
          _zoomStartLevel = _viewport.zoom;
          _zoomAnchorFrame = _viewport.view
              .frameAt(_downPos!.dx)
              .round()
              .clamp(0, _viewport.overviewSpan.round());
          onViewportInteracted?.call();
          _syncCursor();
        }
      }
    }
    if (_rulerZooming) {
      final dy = p.dy - _zoomStartY;
      final next = (_zoomStartLevel * math.exp(dy * 0.012)).clamp(
        TimelineMetrics.minZoom,
        TimelineMetrics.maxZoom,
      );
      _viewport.setZoom(next, anchor: _zoomAnchorFrame);
      return;
    }
    if (_pointerDragging || (_workDrag == null && _markHeld == null)) {
      move(p);
    }
  }

  /// Unified single-pointer up on the ruler: routes pre-slop release to tap / double-tap.
  void pointerUp(
    int pointer,
    Offset p, {
    required void Function(Offset p) onTap,
    required void Function(Offset p) onDoubleTap,
  }) {
    if (pointer != _activePointer) return;
    final wasDragging = _pointerDragging;
    final downPos = _downPos ?? p;
    _activePointer = null;
    _downPos = null;
    _pointerDragging = false;
    if (wasDragging) {
      end();
      return;
    }
    final now = DateTime.now();
    final isDouble =
        _lastTapAt != null &&
        now.difference(_lastTapAt!) < kDoubleTapTimeout &&
        (downPos - _lastTapPos).distance < kDoubleTapSlop;
    _lastTapAt = isDouble ? null : now;
    _lastTapPos = downPos;
    if (isDouble) {
      cancel();
      onDoubleTap(downPos);
    } else {
      end();
      onTap(downPos);
    }
  }

  /// Unified single-pointer cancel on the ruler.
  void pointerCancel(int pointer) {
    if (pointer != _activePointer) return;
    _activePointer = null;
    _downPos = null;
    _pointerDragging = false;
    cancel();
  }

  /// A press on the ruler at [p]: picks up the marker, the end of the work area or the work area under it, or else
  /// moves the playhead there.
  void down(Offset p) {
    final ws = workspace!;
    final fps = ws.composition.frameRate;
    final v = _viewport.view, f = v.frameAt(p.dx);
    _cancelled = false;
    _workDrag = null;
    _workCommit.reset();
    if (flagAt(p) case final flag?) {
      _markHeld = flag;
      _markTo = (flag.$1 * fps).round();
      _markGrab = f - flag.$1 * fps;
      _markOff = false;
      return;
    }
    if (p.dy <= TimelineMetrics.band + 1) {
      if (ws.live.isOpen) ws.live.settle();
      final a = v.x(_workIn), b = v.x(_workOut);
      _workStartIn = _workIn;
      _workStartOut = _workOut;
      _viewport.freezeScale();
      final isCustom = _workIn > 0 || _workOut != ws.composition.duration;
      final da = (p.dx - a).abs(), db = (p.dx - b).abs();
      if (da <= _handleHitPx && da <= db) {
        _workDrag = 0;
        _workGrab = f - _workIn;
        _syncCursor();
        return;
      } else if (db <= _handleHitPx) {
        _workDrag = 1;
        _workGrab = f - _workOut;
        _syncCursor();
        return;
      } else if (p.dx > a && p.dx < b && isCustom) {
        _workDrag = 2;
        _workGrab = f - _workIn;
        _syncCursor();
        return;
      } else {
        // Dragging on empty loop lane (or across a full-comp brace) paints a new loop range;
        // releasing without drag routes to rulerTap which toggles Loop ON/OFF.
        _workDrag = 3;
        final rawAnchor = f.round();
        var anchor = rawAnchor < 0 ? 0 : rawAnchor;
        final snapped = _snapTo(ws.snapTargets())?.nearest(anchor);
        if (snapped != null) anchor = snapped.frame;
        _workPaintAnchor = anchor;
        _syncCursor();
        return;
      }
    }
    if (HardwareKeyboard.instance.isAltPressed) {
      _timeSelecting = true;
      final rawAnchor = f.round();
      var anchor = rawAnchor < 0 ? 0 : rawAnchor;
      if (HardwareKeyboard.instance.isShiftPressed) {
        final snapped = _snapTo(ws.snapTargets())?.nearest(anchor);
        if (snapped != null) anchor = snapped.frame;
      }
      _timeSelectAnchor = anchor;
      ws.setTimeSelection(null, null);
      _syncCursor();
      return;
    }
    move(p);
  }

  /// The pointer moved to [p] during a drag on the ruler.
  void move(Offset p) {
    if (_cancelled) return;
    final ws = workspace!;
    final fps = ws.composition.frameRate;
    final f = _viewport.view.frameAt(p.dx).round();
    if (_timeSelecting) {
      var target = f < 0 ? 0 : f;
      if (HardwareKeyboard.instance.isShiftPressed) {
        final snapped = _snapTo(ws.snapTargets())?.nearest(target);
        if (snapped != null) target = snapped.frame;
      }
      ws.setTimeSelection(_timeSelectAnchor, target);
      return;
    }
    if (_markHeld != null) {
      final rawMark = (_viewport.view.frameAt(p.dx) - _markGrab).round();
      _markTo = rawMark < 0 ? 0 : rawMark;
      // Dragged off the ruler: the marker is deleted on release.
      _markOff =
          p.dy < -TimelineMetrics.ruler * .6 ||
          p.dy > TimelineMetrics.ruler * 1.6;
      notifyListeners();
      return;
    }
    final minSpan = math.max(1, fps >= 10 ? fps ~/ 10 : 1);
    switch (_workDrag) {
      case 0:
        // Allow short ~0.1s work areas for looping tight micro-motions; snap edge to timeline stops.
        var target = (_viewport.view.frameAt(p.dx) - _workGrab).round();
        final snapped = _snapTo(workspace!.snapTargets())?.nearest(target);
        if (snapped != null) target = snapped.frame;
        final maxIn = _workOut - minSpan;
        _workIn = target < 0
            ? 0
            : (target > maxIn ? (maxIn < 0 ? 0 : maxIn) : target);
        notifyListeners();
      case 1:
        var target = (_viewport.view.frameAt(p.dx) - _workGrab).round();
        final snapped = _snapTo(workspace!.snapTargets())?.nearest(target);
        if (snapped != null) target = snapped.frame;
        final minOut = _workIn + minSpan;
        _workOut = target < minOut ? minOut : target;
        notifyListeners();
      case 2:
        final len = _workOut - _workIn < minSpan ? minSpan : _workOut - _workIn;
        final rawA = (_viewport.view.frameAt(p.dx) - _workGrab).round();
        var a = rawA < 0 ? 0 : rawA;
        final snap = _snapTo(ws.snapTargets());
        if (snap != null) {
          final snapIn = snap.nearest(a);
          final snapOut = snap.nearest(a + len);
          if (snapIn != null &&
              (snapOut == null ||
                  (snapIn.frame - a).abs() <=
                      (snapOut.frame - (a + len)).abs())) {
            a = snapIn.frame < 0 ? 0 : snapIn.frame;
          } else if (snapOut != null) {
            final s = snapOut.frame - len;
            a = s < 0 ? 0 : s;
          }
        }
        _workIn = a;
        _workOut = a + len;
        notifyListeners();
      case 3:
        final rawTarget = _viewport.view.frameAt(p.dx).round();
        var target = rawTarget < 0 ? 0 : rawTarget;
        final snapped = _snapTo(ws.snapTargets())?.nearest(target);
        if (snapped != null) target = snapped.frame;
        var lo = target < _workPaintAnchor ? target : _workPaintAnchor;
        var hi = target < _workPaintAnchor ? _workPaintAnchor : target;
        if (hi - lo < minSpan) {
          if (target >= _workPaintAnchor) {
            hi = lo + minSpan;
          } else {
            lo = hi - minSpan < 0 ? 0 : hi - minSpan;
            if (hi - lo < minSpan) hi = lo + minSpan;
          }
        }
        _workIn = lo;
        _workOut = hi;
        notifyListeners();
      default:
        // Ableton Scrub Area convention: jump/scrub live WITHOUT stopping playback.
        // Holding Shift while dragging snaps to keyframes, markers, beats, and layer edges.
        final shift = HardwareKeyboard.instance.isShiftPressed;
        final target = shift
            ? _snapTo(workspace!.snapTargets())?.nearest(f)?.frame ?? f
            : f;
        workspace!.seek(target, setInsert: true);
    }
  }

  /// Ends a drag on the ruler. The work area becomes the project's on release, as one undo step.
  void end() {
    if (_rulerZooming) {
      _rulerZooming = false;
      _timeSelecting = false;
      _syncCursor();
      return;
    }
    if (_timeSelecting) {
      _timeSelecting = false;
      _syncCursor();
      return;
    }
    if (_cancelled) {
      _cancelled = false;
      return;
    }
    final ws = workspace!;
    final fps = ws.composition.frameRate;
    if (_markHeld case (final at, final name)?) {
      _markHeld = null;
      final to = _markTo / fps;
      if (_markOff) {
        ws.after(timeline_service.removeMarker(ws, at));
      } else if ((to - at).abs() >= 0.5 / fps) {
        // Moved: one undo step, and the name and colour are kept (the colour moves with the marker).
        ws.after(timeline_service.moveMarker(ws, at, to, name));
      } else {
        // Released where it was grabbed: click on marker jumps playhead without stopping playback.
        ws.requests.selectedMarker.value = (at, name);
        ws.seek(_markTo, setInsert: true);
      }
      _syncCursor();
      notifyListeners();
      return;
    }
    if (_workDrag != null &&
        (_workIn != _workStartIn || _workOut != _workStartOut)) {
      // Defining or adjusting a loop range on the ruler automatically activates Loop
      // (Ableton / Logic Cycle convention) so Space plays the framed range at once.
      timeline_service.setLooping(ws, true);
      // Work-area drag previews locally and commits once on release via PendingCommit
      // (no LiveEdit gesture is needed because work-in/out does not mutate rendered layer values).
      final token = _workCommit.start();
      _workDrag = null;
      _syncCursor();
      ws.after(
        timeline_service.setWorkArea(ws, _workIn / fps, _workOut / fps),
        (_, _) {
          if (!_workCommit.finish(token)) return;
          takeWorkArea();
          notifyListeners();
        },
      );
      return;
    }
    _workDrag = null;
    _syncCursor();
  }

  /// Escape pressed while dragging: cancel without writing.
  void cancel() {
    _cancelled = true;
    _activePointer = null;
    _downPos = null;
    _pointerDragging = false;
    _markHeld = null;
    _workDrag = null;
    _rulerZooming = false;
    _timeSelecting = false;
    _workCommit.reset();
    takeWorkArea();
    _syncCursor();
    notifyListeners();
  }

  /// The markers on the ruler, as frame and name. These are the project's named times.
  List<(int, String)> get markers {
    final ws = workspace!;
    final fps = ws.composition.frameRate;
    return [
      for (final (at, name) in ws.marks)
        if ((at, name) != _markHeld)
          ((at * fps).round(), name)
        else if (!_markOff)
          // The marker being dragged is drawn where the pointer holds it, and disappears when dragged off the ruler.
          (_markTo, name),
    ];
  }

  /// The markers' colours by frame. The marker being dragged uses the frame where the pointer holds it.
  Map<int, Color> get markerColors {
    final ws = workspace!;
    final fps = ws.composition.frameRate;
    return {
      for (final MapEntry(key: at, value: k) in ws.markColors.entries)
        (_markHeld?.$1 == at ? _markTo : (at * fps).round()): labelColor(k - 1),
    };
  }

  /// Frames where the selected group's intro ends and its outro starts, for marking on the ruler.
  /// They are the End of intro and Start of outro values of the group's Element card (the engine's doc_element_clock).
  List<int> get retimed => workspace!.layer?.retimed ?? const [];
}
