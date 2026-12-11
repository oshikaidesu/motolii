// The workspace's Timeline panel.
// It has the transport and timecode on top, layer labels beside the track area, a ruler with the work area, and the playhead.
// The project lives in WorkspaceController. This panel keeps only how it is viewed, each part in an object the State owns:
// the zoom and scroll (TimelineViewport), the rows as laid out (TimelineRows), the media read for them
// (TimelineMediaCache), and the drags in hand on the ruler (RulerMarks) and on the tracks (TrackDrag, SlipEdit).
// The State itself keeps what needs a widget: the ticker, the focus, the listeners and the widget tree.
import 'package:motolii/workspace/timeline/timeline_tracks_view.dart';
import 'package:motolii/workspace/timeline/timeline_labels_view.dart';

import 'dart:developer' show Timeline;
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedFocusableDetector;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/project/window_settings.dart';
import 'package:motolii/widgets/gestures/gestures.dart' show Gestures;
import 'package:motolii/widgets/gestures/ime_guard.dart'
    show isEditableTextFocused;
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentNow;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/frame_snap.dart';
import 'package:motolii/workspace/state/timeline/timeline_grid.dart';
import 'package:motolii/workspace/timeline/ruler_marks.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_header.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_requests.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/track_drag.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

class TimelinePane extends StatefulWidget {
  const TimelinePane({super.key});
  @override
  State<TimelinePane> createState() => _TimelinePaneState();
}

class _TimelinePaneState extends State<TimelinePane>
    with
        TickerProviderStateMixin,
        TimelineRequests<TimelinePane>,
        TimelineLabelsView<TimelinePane>,
        TimelineTracksView<TimelinePane> {
  late final Ticker _ticker = createTicker(_tick);
  late final Ticker _autoScrollTicker = createTicker(_autoScrollTick);
  Duration _autoScrollLast = Duration.zero;
  late final Ticker _flingTicker = createTicker(_flingTick);
  Simulation? _flingSim;
  bool _flingHorizontal = true;
  double _flingPpf = 1;
  // One closure, kept so that the listener removed is the one that was added.
  late final VoidCallback _listener = _changed;
  late final VoidCallback _rateListener = _rateChanged;
  late final VoidCallback _pickedListener = _revealSelected;
  int? _lastRevealedId;
  final _focus = FocusNode(debugLabel: 'timeline');

  late final _zoomAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 120),
  )..addListener(_zoomStep);
  // AbsentMotion reorder timings: 100ms lift, 120ms sibling slide, 150ms drop settle.
  late final _liftAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 100),
  )..addListener(_liftStep);
  late final _shiftAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 120),
  )..addListener(_shiftStep);
  late final _dropAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 150),
  )..addListener(_dropStep);
  VoidCallback? _onDropDone;
  double _zoomFrom = 1, _zoomTo = 1;
  int _zoomAnchor = 0;
  double _scrollFrom = 0;
  double? _scrollTo;
  @override
  WorkspaceController? workspace;

  /// The zoom, the scroll and the size of the track area.
  @override
  late final viewport = TimelineViewport(
    () =>
        workspace?.composition.duration ?? CompositionSettings.defaultDuration,
    minSpan: () =>
        (workspace?.composition.frameRate ??
            CompositionSettings.defaultFrameRate) *
        10,
    dragExtent: () =>
        math.max(drag.liveMaxFrame ?? 0, ruler.isDragging ? ruler.workOut : 0),
  );

  /// The beats, video frames, thumbnails and waveforms read for the rows.
  @override
  final media = TimelineMediaCache();

  /// Where a trimmed video's whole source lies along its row, and the drag that slips it.
  @override
  late final slip = SlipEdit(media: media);

  /// The work area and the markers on the ruler, and the drag in hand there.
  @override
  late final ruler = RulerMarks(
    workspaceOf: () => workspace,
    viewport: viewport,
    snapTo: _snapTo,
  );

  /// The rows in the order they are laid out, and what each one shows.
  @override
  late final rows = TimelineRows(
    workspaceOf: () => workspace,
    viewport: viewport,
    media: media,
    slip: slip,
  );

  /// The bar, keyframe or selection box being dragged on the tracks, and the cursor over them.
  @override
  late final drag = TrackDrag(
    workspaceOf: () => workspace,
    viewport: viewport,
    rows: rows,
    slip: slip,
    snapTo: _snapTo,
  );
  int _lastFrame = -1;

  /// The width of the layer-name column, dragged by the divider between the names and the tracks.
  late double _labelWidth = TimelineMetrics.label;

  @override
  void initState() {
    super.initState();
    // viewport, ruler, drag and slip repaint directly via CustomPainter.repaint without rebuilding widgets;
    // only async media loads (frames/waveforms) trigger a widget rebuild.
    media.addListener(_rebuild);
    rows.onFilterChanged = _rebuild;
    rows.onLiftStart = () {
      _liftAnim.forward(from: 0);
      _syncAutoScroll();
    };
    rows.onShiftChanged = () => _shiftAnim.forward(from: 0);
    rows.onDropSettle = (done) {
      _liftAnim.stop();
      _syncAutoScroll(forceStopReorder: true);
      _onDropDone = done;
      _dropAnim.forward(from: 0).whenCompleteOrCancel(() {
        final cb = _onDropDone;
        _onDropDone = null;
        cb?.call();
      });
    };
    drag.onDragStateChanged = () {
      if (drag.isDragging && (workspace?.playing ?? false)) {
        _followPaused = true;
      }
      _syncAutoScroll();
    };
    ruler.onViewportInteracted = _pauseFollow;
    HardwareKeyboard.instance.addHandler(_escapeKey);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ws = WorkspaceScope.read(context);
    if (ws != workspace) {
      workspace?.on[WorkspaceAspect.playing]!.removeListener(_listener);
      workspace?.previewRateListenable.removeListener(_rateListener);
      workspace?.on[WorkspaceAspect.picked]!.removeListener(_pickedListener);
      workspace = ws
        ..on[WorkspaceAspect.playing]!.addListener(_listener)
        ..previewRateListenable.addListener(_rateListener)
        ..on[WorkspaceAspect.picked]!.addListener(_pickedListener);
      // Bind timeline request listeners to the active workspace instance.
      listenForRequests(ws);
      timeline_service.syncLoopPreference(ws);
      if (ws.playing) {
        SchedulerBinding.instance.addPostFrameCallback(
          (_) => mounted ? _changed() : null,
        );
      }
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_escapeKey);
    workspace?.on[WorkspaceAspect.playing]!.removeListener(_listener);
    workspace?.previewRateListenable.removeListener(_rateListener);
    workspace?.on[WorkspaceAspect.picked]!.removeListener(_pickedListener);
    _ticker.dispose();
    _autoScrollTicker.dispose();
    _flingTicker.dispose();
    _zoomAnim.dispose();
    _liftAnim.dispose();
    _shiftAnim.dispose();
    _dropAnim.dispose();
    viewport.dispose();
    media.dispose();
    ruler.dispose();
    rows.dispose();
    slip.dispose();
    drag.dispose();
    _focus.dispose();
    disposeRequests();
    super.dispose();
  }

  // ---------------------------------------------------------------- play

  int _startFrame = -1;
  int _seenSeekEpoch = -1;
  bool _clockCaughtUp = false;
  bool _followPaused = false;
  double _startClockSec = 0.0;
  double _slowFrame = 0.0;
  Duration? _slowLastTick;
  Duration _seekStartedAt = Duration.zero;

  void _pauseFollow() {
    if (workspace?.playing == true) _followPaused = true;
  }

  @override
  void resumeFollow() => _followPaused = false;

  void _rateChanged() {
    final ws = workspace;
    if (ws == null) return;
    _startFrame = ws.frame;
    _seenSeekEpoch = ws.playhead.seekEpoch;
    _clockCaughtUp = false;
    _startClockSec = documentNow(ws) ?? 0.0;
    _seekStartedAt = Duration.zero;
    _slowFrame = ws.frame.toDouble();
    _slowLastTick = null;
  }

  void _changed() {
    final ws = workspace!;
    if (ws.playing && !_ticker.isActive) {
      _ticker.start();
      _followPaused = false;
      _lastFrame = -1;
      _startFrame = ws.frame;
      _seenSeekEpoch = ws.playhead.seekEpoch;
      _clockCaughtUp = false;
      _startClockSec = documentNow(ws) ?? 0.0;
      _seekStartedAt = Duration.zero;
      _slowFrame = ws.frame.toDouble();
      _slowLastTick = null;
    } else if (!ws.playing && _ticker.isActive) {
      _ticker.stop();
      _slowLastTick = null;
    }
    _follow(ws.frame);
  }

  // The tick is wrapped in a named span so it shows up in Flutter's timeline.
  void _tick(Duration e) => Timeline.timeSync('ws tick', () => _tickNow(e));

  void _tickNow(Duration e) {
    final ws = workspace;
    if (ws == null || !ws.playing) return;
    if (ws.playhead.seekEpoch != _seenSeekEpoch) {
      _seenSeekEpoch = ws.playhead.seekEpoch;
      _startFrame = ws.frame;
      _startClockSec = documentNow(ws) ?? 0.0;
      _seekStartedAt = e;
      _slowFrame = ws.frame.toDouble();
      _clockCaughtUp = false;
    }
    final fps = ws.composition.frameRate;
    final rate = ws.previewRate;
    final loopOn = timeline_service.isLooping(ws);
    final (wFrom, wTo) = ws.work;
    final wIn = math.max(0, (wFrom * fps).round());
    final wOut = math.max(0, (wTo * fps).round());
    final useWork = loopOn && wOut > wIn;
    final startF = useWork ? wIn : 0;
    final endF = useWork ? wOut : math.max(1, ws.composition.duration);

    if ((rate - 1.0).abs() >= 1e-4) {
      final dt = _slowLastTick == null
          ? 0.0
          : ((e - _slowLastTick!).inMicroseconds / 1e6).clamp(0.0, 0.1);
      _slowLastTick = e;
      _slowFrame += dt * fps * rate;
      if (_slowFrame >= endF) {
        if (loopOn) {
          final span = math.max(1, endF - startF);
          _slowFrame = startF + ((_slowFrame - startF) % span);
        } else {
          _slowFrame = endF.toDouble();
          _lastFrame = endF;
          ws.playhead.stepPreview(endF);
          ws.playing = false;
          _follow(endF);
          return;
        }
      }
      final next = math.max(0, _slowFrame.round());
      _lastFrame = next;
      ws.playhead.stepPreview(next);
      _follow(next);
      return;
    }
    // The engine keeps the clock. The playhead shows the time of the last frame it drew.
    final nowSec = documentNow(ws) ?? 0.0;
    final candidate = math.max(0, (nowSec * fps).round());
    final rewindingFromEnd = loopOn && _startFrame >= endF;
    // Ignore stale pre-seek/pre-rewind snapshot frames until the engine clock
    // actually reaches the requested frame (measured from `_seekStartedAt`).
    if (!_clockCaughtUp) {
      final elapsedMs = (e - _seekStartedAt).inMilliseconds;
      if (rewindingFromEnd) {
        if (candidate < endF ||
            (_seekStartedAt == Duration.zero &&
                (nowSec - _startClockSec).abs() > 1e-4)) {
          _clockCaughtUp = true;
        } else if (elapsedMs < 600) {
          return;
        } else {
          _clockCaughtUp = true;
        }
      } else if ((candidate - _startFrame).abs() <= 4 || elapsedMs > 300) {
        _clockCaughtUp = true;
      } else {
        return;
      }
    }
    _lastFrame = candidate;
    ws.frame = _lastFrame;
    _follow(_lastFrame);
  }

  void _toggle() {
    final ws = workspace!;
    ws.playing = !ws.playing;
  }

  void _step(int d) {
    final ws = workspace!;
    // Single-frame step pauses to inspect that exact frame; larger jumps (Start/End/timecode)
    // seek live WITHOUT stopping playback.
    if (d.abs() == 1) {
      ws.playing = false;
      ws.seek(ws.frame + d, setInsert: true);
    } else {
      _followPaused = false;
      ws.seek(ws.frame + d, setInsert: true);
    }
    _follow(ws.frame);
  }

  bool _escapeKey(KeyEvent e) {
    if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
      // Only consume Escape when the timeline itself owns an active drag or time selection;
      // other panels (e.g. EaseTool) may hold workspace.live open.
      final had = drag.isDragging || ruler.isDragging || rows.isReordering;
      if (had) {
        if (ruler.isDragging) ruler.cancel();
        if (rows.isReordering) rows.reorderCancel();
        if (drag.isDragging) drag.up(keep: false);
        return true;
      }
      if (workspace?.timeSelection != null) {
        workspace!.setTimeSelection(null, null);
        return true;
      }
    }
    return false;
  }

  // ---------------------------------------------------------------- view

  // Draws the timeline again after one of the objects it owns has changed.
  void _rebuild() => setState(() {});

  @override
  void setZoom(double z, {int? anchor, double? scroll, bool animate = true}) {
    final target = z.clamp(TimelineMetrics.minZoom, TimelineMetrics.maxZoom);
    final at = anchor ?? workspace!.frame;
    if (!animate) {
      _zoomAnim.stop();
      viewport.setZoom(target, anchor: at);
      if (scroll != null) viewport.scrollTo(scroll);
      return;
    }
    _zoomFrom = viewport.zoom;
    _zoomTo = target;
    _zoomAnchor = at;
    _scrollFrom = viewport.scroll;
    _scrollTo = scroll;
    _zoomAnim.forward(from: 0);
  }

  @override
  void fitView() {
    _zoomAnim.stop();
    viewport.fitToSpan();
  }

  void _liftStep() =>
      rows.setLiftProgress(Curves.easeOutCubic.transform(_liftAnim.value));

  void _shiftStep() =>
      rows.setShiftProgress(Curves.easeOutCubic.transform(_shiftAnim.value));

  void _dropStep() =>
      rows.setDropProgress(Curves.easeOutCubic.transform(_dropAnim.value));

  void _syncAutoScroll({bool forceStopReorder = false}) {
    final need = (!forceStopReorder && rows.isReordering) || drag.isDragging;
    if (need) {
      if (!_autoScrollTicker.isActive) {
        _autoScrollLast = Duration.zero;
        _autoScrollTicker.start();
      }
    } else if (_autoScrollTicker.isActive) {
      _autoScrollTicker.stop();
    }
  }

  void _autoScrollTick(Duration elapsed) {
    if (_autoScrollLast != Duration.zero) {
      final dt = (elapsed - _autoScrollLast).inMicroseconds / 1e6;
      if (rows.isReordering) rows.autoScrollStep(dt);
      if (drag.isDragging) drag.autoScrollStep(dt);
    }
    _autoScrollLast = elapsed;
  }

  void _stopFling() {
    _flingSim = null;
    if (_flingTicker.isActive) _flingTicker.stop();
  }

  void _flingTick(Duration elapsed) {
    final sim = _flingSim;
    if (sim == null) return _stopFling();
    final t = elapsed.inMicroseconds / 1e6;
    final pos = sim.x(t);
    if (_flingHorizontal) {
      final before = viewport.scroll;
      viewport.scrollTo(pos / _flingPpf);
      if (t > 0 && viewport.scroll == before && sim.dx(t).abs() > 1) {
        return _stopFling();
      }
    } else {
      final before = viewport.verticalScroll;
      viewport.scrollRowsBy(pos - before);
      if (t > 0 && viewport.verticalScroll == before && sim.dx(t).abs() > 1) {
        return _stopFling();
      }
    }
    if (sim.isDone(t)) _stopFling();
  }

  void _zoomStep() {
    final t = Curves.easeOut.transform(_zoomAnim.value);
    final logFrom = math.log(_zoomFrom), logTo = math.log(_zoomTo);
    final nextZoom = math.exp(logFrom + (logTo - logFrom) * t);
    if (_scrollTo case final targetScroll?) {
      viewport.setZoomAndScroll(
        nextZoom,
        _scrollFrom + (targetScroll - _scrollFrom) * t,
      );
    } else {
      viewport.setZoom(nextZoom, anchor: _zoomAnchor);
    }
  }

  void _revealSelected() {
    final ws = workspace;
    final id = ws?.selected;
    if (!mounted || ws == null || id == null || id == _lastRevealedId) {
      _lastRevealedId = id;
      return;
    }
    _lastRevealedId = id;
    // Never scroll rows out from under an active pointer or track drag.
    if (drag.isPointerActive || drag.isDragging) return;
    final rowIndex = rows.order.indexWhere(
      (o) => o.value == null && ws.layers[o.layer].id == id,
    );
    if (rowIndex >= 0) {
      viewport.revealRow(rowIndex, rows.order.length);
    }
  }

  /// Keeps the playhead in view when zoomed in: auto-pauses when the user manually scrolls,
  /// zooms, or drags during playback (Ableton Follow convention), resuming on re-play or ruler click.
  void _follow(int f) {
    if (!mounted || _followPaused) return;
    if ((WindowFile.get('FollowPlayhead') ?? 'true') != 'true') return;
    viewport.follow(f);
  }

  /// A two-finger trackpad slide scrolls the tracks like a wheel, in the opposite direction, so the content follows the fingers.
  /// A pinch zooms around the frame under the fingers, as in Final Cut, Cavalry and Theatre.js.
  @override
  void fingersStart() => _stopFling();
  @override
  void fingers(Offset by, Offset at) => scrollBy(-by, at: at);
  @override
  void fingersEnd(Offset velocity) {
    if (HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return;
    }
    final horiz =
        HardwareKeyboard.instance.isShiftPressed ||
        velocity.dx.abs() > velocity.dy.abs();
    final speed = -(horiz
        ? (velocity.dx.abs() > velocity.dy.abs() ? velocity.dx : velocity.dy)
        : velocity.dy);
    if (speed.abs() < 40) return;
    _stopFling();
    final ppf = viewport.view.pixelsPerFrame;
    final metrics = horiz
        ? FixedScrollMetrics(
            minScrollExtent: 0,
            maxScrollExtent:
                math.max(
                  viewport.overviewSpan,
                  viewport.scroll + viewport.visible * 3,
                ) *
                ppf,
            pixels: viewport.scroll * ppf,
            viewportDimension: viewport.trackWidth,
            axisDirection: AxisDirection.right,
            devicePixelRatio: View.of(context).devicePixelRatio,
          )
        : FixedScrollMetrics(
            minScrollExtent: 0,
            maxScrollExtent: math.max(
              0.0,
              rows.order.length * TimelineMetrics.row +
                  TimelineViewport.verticalHeadroom -
                  viewport.rowsHeight,
            ),
            pixels: viewport.verticalScroll,
            viewportDimension: viewport.rowsHeight,
            axisDirection: AxisDirection.down,
            devicePixelRatio: View.of(context).devicePixelRatio,
          );
    final sim = const BouncingScrollPhysics().createBallisticSimulation(
      metrics,
      speed,
    );
    if (sim == null) return;
    _flingHorizontal = horiz;
    _flingPpf = ppf;
    _flingSim = sim;
    _flingTicker.start();
  }

  @override
  void pinch(double by, Offset at) {
    _pauseFollow();
    _stopFling();
    _zoomAnim.stop();
    viewport.setZoom(
      viewport.zoom * by,
      anchor: viewport.view
          .frameAt(at.dx)
          .round()
          .clamp(0, viewport.overviewSpan.round()),
    );
  }

  @override
  void scrollBy(Offset d, {Offset? at}) {
    _stopFling();
    final sideways =
        HardwareKeyboard.instance.isShiftPressed || d.dx.abs() > d.dy.abs();
    if (HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      _pauseFollow();
      _zoomAnim.stop();
      final anchor = at != null
          ? viewport.view
                .frameAt(at.dx)
                .round()
                .clamp(0, viewport.overviewSpan.round())
          : workspace!.frame;
      final delta = d.dy != 0 ? d.dy : d.dx;
      viewport.setZoom(
        viewport.zoom * math.exp(-delta * Gestures.zoomWheelRate),
        anchor: anchor,
      );
    } else if (sideways) {
      _pauseFollow();
      viewport.scrollBy(d.dx.abs() > d.dy.abs() ? d.dx : d.dy);
    } else {
      viewport.scrollRowsBy(d.dy);
    }
  }

  FrameSnap? _snapTo(List<SnapTarget> targets) {
    if (HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isControlPressed ||
        (WindowFile.get('SnapTimeline') ?? 'true') != 'true') {
      return null;
    }
    final ppf = viewport.view.pixelsPerFrame;
    // When zoomed far out, restrict snapping to playhead and clip edges to avoid jitter.
    final zoomedOut = ppf < 0.5;
    final activeTargets = zoomedOut
        ? [
            for (final t in targets)
              if (t.kind == SnapKind.playhead ||
                  t.kind == SnapKind.layerIn ||
                  t.kind == SnapKind.layerOut)
                t,
          ]
        : targets;
    return FrameSnap(
      targets: activeTargets,
      beats: zoomedOut ? null : workspace!.beats,
      pixelsPerFrame: ppf,
    );
  }

  @override
  void overviewScrollTo(double scroll) {
    _pauseFollow();
    _zoomAnim.stop();
    viewport.scrollTo(scroll);
  }

  @override
  void overviewZoom(double zoom, int anchor) {
    _pauseFollow();
    _zoomAnim.stop();
    viewport.setZoom(zoom, anchor: anchor);
  }

  // ---------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    ruler.takeWorkArea();
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.layers,
      WorkspaceAspect.picked,
      WorkspaceAspect.animating,
    });
    final drawn = rows.layOut();
    return Focus(
      focusNode: _focus,
      child: TapRegion(
        onTapInside: (_) {
          if (!isEditableTextFocused()) _focus.requestFocus();
        },
        child: ColoredBox(
          color: WindowTokens.body,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ListenableBuilder(
                listenable: viewport.zoomChanged,
                builder: (_, _) => TimelineHeader(
                  ws: ws,
                  zoom: viewport.zoom,
                  onToggle: _toggle,
                  onStep: _step,
                  onLoop: () => timeline_service.toggleLooping(ws),
                  onZoom: (z, {anchor, animate = true}) =>
                      setZoom(z, anchor: anchor, animate: animate),
                  onFit: fitView,
                  onMark: setMark,
                ),
              ),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      width: _labelWidth,
                      child: Stack(
                        children: [
                          // Labels listen only to vertical scroll and reorder animations, never horizontal scroll.
                          ListenableBuilder(
                            listenable: Listenable.merge([
                              viewport.verticalChanged,
                              rows,
                            ]),
                            builder: (_, _) => labels(ws, drawn),
                          ).withHints(const [
                            ActionHint.lmb('select'),
                            ActionHint.dblClick('rename'),
                            ActionHint.drag('reorder'),
                            ActionHint.rmb('menu'),
                          ]),
                          // The resize handle overlays the header's right edge (its empty padding), so dragging it
                          // resizes the column without adding any gap between the names and the tracks.
                          Positioned(
                            top: 0,
                            right: 0,
                            width: TimelineMetrics.grip,
                            height: TimelineMetrics.ruler,
                            child: _ResizeHandle(
                              onDrag: (dx) => setState(
                                () => _labelWidth = (_labelWidth + dx).clamp(
                                  TimelineMetrics.labelMin,
                                  TimelineMetrics.labelMax,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(
                      width: TimelineMetrics.divider,
                      child: ColoredBox(color: WindowTokens.ground),
                    ),
                    Expanded(
                      child: tracks(ws, drawn).withHints(const [
                        ActionHint.drag('move'),
                        ActionHint.cmd('nosnap'),
                        ActionHint.dblClick('keyframe'),
                        ActionHint.scroll('zoom'),
                        ActionHint.rmb('menu'),
                      ]),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The handle that resizes the name column, overlaid on the header's right edge (the "LAYER n" row). It is invisible until
/// hovered, when an accent line lights at the column edge beside the divider to show the grab point; dragged left or right
/// it resizes the column, as a table column is resized by its heading. It covers only the header, so the drag is only there.
class _ResizeHandle extends StatefulWidget {
  const _ResizeHandle({required this.onDrag});

  /// The pointer's horizontal movement during a drag, in logical pixels.
  final ValueChanged<double> onDrag;
  @override
  State<_ResizeHandle> createState() => _ResizeHandleState();
}

class _ResizeHandleState extends State<_ResizeHandle> {
  bool _hot = false;
  @override
  Widget build(BuildContext context) => NakedFocusableDetector(
    canRequestFocus: false,
    mouseCursor: SystemMouseCursors.resizeColumn,
    onHoverChange: (over) => setState(() => _hot = over),
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: (d) => widget.onDrag(d.delta.dx),
      child: Align(
        alignment: Alignment.centerRight,
        child: AnimatedContainer(
          duration: Motion.durOf(context, Motion.effectsFastDur),
          curve: Motion.curveOf(context, Motion.effectsFastCurve),
          width: _hot ? 2.0 : 0.0,
          height: double.infinity,
          color: WindowTokens.accentInk,
        ),
      ),
    ),
  );
}
