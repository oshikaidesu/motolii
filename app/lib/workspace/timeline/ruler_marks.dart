// The ruler's marks and what a drag on the ruler does: it scrubs the playhead, moves the work area, or moves a marker.
// The project's markers work locators. A marker can be dragged by its flag and keeps its name;
// dragging it off the ruler, up or down, deletes it. Each of these is one undo step.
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

  int? _workDrag; // 0 in, 1 out, 2 both, null scrub
  double _workGrab = 0;
  final _workCommit = PendingCommit();
  int? _activePointer;
  Offset? _downPos;
  bool _pointerDragging = false;
  DateTime? _lastTapAt;
  Offset _lastTapPos = Offset.zero;

  (double, String)? _markHeld;
  int _markTo = 0;
  // Where on its flag the marker was grabbed, in frames.
  // It is kept during the drag
  // Without it the marker jumped to the pointer, and one grabbed by the end of its name moved 0.47 s.
  double _markGrab = 0;
  bool _markOff = false;

  /// Whether a marker or work-area drag is currently in progress on the ruler.
  bool get isDragging => _markHeld != null || _workDrag != null;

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
    if (p.dy <= TimelineMetrics.band + 2) {
      final a = v.x(_workIn), b = v.x(_workOut);
      _workStartIn = _workIn;
      _workStartOut = _workOut;
      if ((p.dx - a).abs() <= 6) {
        _workDrag = 0;
        _workGrab = f - _workIn;
        return;
      } else if ((p.dx - b).abs() <= 6) {
        _workDrag = 1;
        _workGrab = f - _workOut;
        return;
      } else if (p.dx > a &&
          p.dx < b &&
          (_workOut - _workIn) < ws.composition.duration) {
        _workDrag = 2;
        _workGrab = f - _workIn;
        return;
      }
    }
    move(p);
  }

  /// The pointer moved to [p] during a drag on the ruler.
  void move(Offset p) {
    if (_cancelled) return;
    final ws = workspace!;
    final duration = ws.composition.duration;
    final fps = ws.composition.frameRate;
    final f = _viewport.view.frameAt(p.dx).round();
    if (_markHeld != null) {
      _markTo = (_viewport.view.frameAt(p.dx) - _markGrab).round().clamp(
        0,
        duration,
      );
      // Dragged off the ruler: the marker is deleted on release.
      _markOff =
          p.dy < -TimelineMetrics.ruler * .6 ||
          p.dy > TimelineMetrics.ruler * 1.6;
      notifyListeners();
      return;
    }
    final totalDur = duration < 1 ? 1 : duration;
    final minSpan = (fps ~/ 10).clamp(1, totalDur);
    switch (_workDrag) {
      case 0:
        // Allow short ~0.1s work areas for looping tight micro-motions; snap edge to timeline stops.
        var target = (_viewport.view.frameAt(p.dx) - _workGrab).round();
        final snapped = _snapTo(workspace!.snapTargets())?.nearest(target);
        if (snapped != null) target = snapped.frame;
        _workIn = target.clamp(0, (_workOut - minSpan).clamp(0, totalDur));
        notifyListeners();
      case 1:
        var target = (_viewport.view.frameAt(p.dx) - _workGrab).round();
        final snapped = _snapTo(workspace!.snapTargets())?.nearest(target);
        if (snapped != null) target = snapped.frame;
        _workOut = target.clamp(
          (_workIn + minSpan).clamp(0, totalDur),
          totalDur,
        );
        notifyListeners();
      case 2:
        final len = (_workOut - _workIn).clamp(0, totalDur),
            maxStart = totalDur - len,
            a = (_viewport.view.frameAt(p.dx) - _workGrab).round().clamp(
              0,
              maxStart < 0 ? 0 : maxStart,
            );
        _workIn = a;
        _workOut = a + len;
        notifyListeners();
      default:
        // Stop active playback when scrubbing the ruler so the engine seeks instead of snapping back.
        if (workspace!.playing) workspace!.playing = false;
        // Holding Shift while dragging the time indicator snaps it to what it passes.
        final shift = HardwareKeyboard.instance.isShiftPressed;
        workspace!.frame = shift
            ? _snapTo(workspace!.snapTargets())?.nearest(f)?.frame ?? f
            : f;
    }
  }

  /// Ends a drag on the ruler. The work area becomes the project's on release, as one undo step.
  void end() {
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
        // Released where it was grabbed, so a small shake is not a drag. Treated as a click on the marker.
        ws.requests.selectedMarker.value = (at, name);
        ws
          ..playing = false
          ..frame = _markTo;
      }
      notifyListeners();
      return;
    }
    if (_workDrag != null &&
        (_workIn != _workStartIn || _workOut != _workStartOut)) {
      // Work-area drag previews locally and commits once on release via PendingCommit
      // (no LiveEdit gesture is needed because work-in/out does not mutate rendered layer values).
      final token = _workCommit.start();
      _workDrag = null;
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
  }

  /// Escape pressed while dragging: cancel without writing.
  void cancel() {
    _cancelled = true;
    _activePointer = null;
    _downPos = null;
    _pointerDragging = false;
    _markHeld = null;
    _workDrag = null;
    _workCommit.reset();
    takeWorkArea();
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
