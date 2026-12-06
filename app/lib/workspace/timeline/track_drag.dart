// Pointer handling on the track area: hover cursors, clicks, and dragging a bar, a keyframe or a selection box.
// Delegates horizontal range/keyframe math to [TimelineSpanDrag] and separates cursor / selection-box
// notifiers so dragging repaints only the track canvas at 120 fps without rebuilding timeline widgets.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show kDoubleTapSlop, kDoubleTapTimeout;
import 'package:flutter/services.dart';

import 'package:motolii/widgets/gestures.dart' show Gestures;
import 'package:motolii/widgets/picks.dart' show clickKeys;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/keyframe_moves.dart'
    show SlideEntry, commitCachedKeyMoves, duplicateCachedKeyMoves;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue;
import 'package:motolii/workspace/state/media/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/pending_commit.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/media/audio_fade.dart'
    show readAudioFade;
import 'package:motolii/workspace/timeline/frame_snap.dart';
import 'package:motolii/workspace/state/snap_target.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_hit.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart';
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
  DateTime? _lastTrimPush;
  (double, double)? _pendingTrimSpan;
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

  // Audio fade-in / fade-out corner drag on a video/sound bar.
  ({
    int id,
    bool isIn,
    int inF,
    int outF,
    int fadeInF,
    int fadeOutF,
    double peak,
    bool moved,
  })?
  _fade;
  int? _slipWasFrame;

  /// Live fade preview while dragging an audio fade corner, or null.
  ({int id, int fadeInF, int fadeOutF})? get fadePreview => _fade == null
      ? null
      : (id: _fade!.id, fadeInF: _fade!.fadeInF, fadeOutF: _fade!.fadeOutF);

  // Snap targets collected once at drag start.
  List<SnapTarget> _targets = const [];

  // Cached keyframe entries for 1-shot batch commit on release.
  List<SlideEntry> _slideCache = const [];
  List<SelectedKeyframe> _slideKeys = const [];
  List<StretchPicked> _slideStretches = const [];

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

  /// Stretch handles when ≥2 keyframes are selected, tracking live stretch endpoints.
  (int, int)? get stretchHandles {
    if (_span.liveStretchHandles case final live?) return live;
    final ws = workspace;
    if (ws == null || ws.keys.length < 2) return null;
    final first = ws.keys.first;
    var lo = _span.previewKeyFrame(
      first.layer,
      first.frame,
      property: first.property,
    );
    var hi = lo;
    for (final k in ws.keys) {
      final f = _span.previewKeyFrame(k.layer, k.frame, property: k.property);
      if (f < lo) lo = f;
      if (f > hi) hi = f;
    }
    return lo < hi ? (lo, hi) : null;
  }

  // Double-click detection on property lanes.
  DateTime? _lanePressed;
  Offset _laneAt = Offset.zero;
  // Single deferred release action when pointer down landed on an already multi-selected item or blank space,
  // so drags preserve the multi-selection while plain clicks narrow or clear on release.
  ({int? layer, SelectedKeyframe? key, StretchPicked? stretch, bool clear})?
  _pendingTap;
  ({bool add, bool span}) _downMods = (add: false, span: false);
  bool _downAlt = false;

  void _clearPendingTaps() => _pendingTap = null;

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

  /// True while a primary pointer is held on the tracks (before or during drag).
  bool get isPointerActive => _activePointer != null;

  /// Whether any track drag (bar, keyframe slide/stretch, fade, or selection box) is active.
  bool get isDragging =>
      (!_commit.isPending && (_span.active || _fade != null)) ||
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
    _tapDownHit(p, hit);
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
      _tapUpHit(downPos, downHit);
    }
  }

  /// Unified pointer cancel: reverts any active drag without committing.
  void pointerCancel(int pointer) {
    if (pointer != _activePointer) return;
    final wasDragging = _pointerDragging;
    _clearPointerState();
    _clearPendingTaps();
    if (wasDragging) up(keep: false);
  }

  /// Drag start: bar, keyframe, fade, or selection box.
  void down(Offset p) => _beginDragAt(p, hitAt(p));

  void _beginDragAt(Offset p, TrackHit hit) {
    _clearPendingTaps();
    final wasPending = _commit.isPending;
    _commit.reset();
    if (wasPending) {
      _slideStretches = const [];
      _fade = null;
      _span.clear();
    }
    _dragPointer = p;
    if (!_grabHit(p, hit)) {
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
    // Mouse pan slop is 1 px, so a 1–3 px jittered click cancels onTapUp and lands here:
    // forward to tapUp so lane stretch/key clicks are never dropped.
    if (r.width < 4 && r.height < 4) {
      tapUp(b.$1);
      return;
    }
    final keys = <SelectedKeyframe>[],
        stretches = <StretchPicked>[],
        things = <int>[];
    final seenKeys = <SelectedKeyframe>{},
        seenStretches = <StretchPicked>{},
        seenLayers = <int>{};
    for (var i = 0; i < _rows.order.length; i++) {
      final entry = _rows.order[i];
      final l = ws.layers[entry.layer],
          top = i * TimelineMetrics.row - _viewport.verticalScroll;
      if (top + TimelineMetrics.row < r.top ||
          top > r.bottom ||
          RowFlags(ws).isEffectivelyLocked(l.id)) {
        continue;
      }
      if (entry.value case final prop?) {
        if (prop.isEmpty) continue;
        final lane = l.lanes.where((a) => a.name == prop).firstOrNull;
        if (lane == null) continue;
        final frames = [
          for (final sec in lane.at) (sec * WorkspaceController.fps).round(),
        ];
        for (final k in frames) {
          if (v.x(k) >= r.left && v.x(k) <= r.right) {
            final sk = (layer: l.id, frame: k, property: prop);
            if (seenKeys.add(sk)) keys.add(sk);
          }
        }
        for (var j = 0; j + 1 < frames.length; j++) {
          final xa = v.x(frames[j]), xb = v.x(frames[j + 1]);
          if (xb >= r.left && xa <= r.right) {
            final st = resolveTimelineStretch(ws, l.id, prop, frames[j]);
            if (st != null && seenStretches.add(st)) stretches.add(st);
          }
        }
        continue;
      }
      // On closed layer rows, marquee selects layers rather than hijacking into 1 summary keyframe.
      if (v.x(l.outF) >= r.left &&
          v.x(l.inF) <= r.right &&
          seenLayers.add(l.id)) {
        things.add(l.id);
      }
    }
    final mods = clickKeys();
    final isAdd = mods.add || _downMods.add;
    final isSpan = mods.span || _downMods.span;
    _downMods = (add: false, span: false);
    applyTimelineBoxSelection(
      ws,
      hitKeys: keys,
      hitStretches: stretches,
      hitLayers: things,
      add: isAdd,
      span: isSpan,
    );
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
          moved: true,
        );
        notifyListeners();
      }
      return;
    }
    if (!_span.active) return;
    final ws = workspace!;
    final frameAt = _viewport.view.frameAt(p.dx);
    if (_span.kind == SpanDragKind.keyStretch) {
      final snapper = _snapTo(_targets);
      if (_span.updateKeyStretch(frameAt, snap: snapper?.snap)) {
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
    if (!_span.updateBar(
      frameAt,
      snap: snapper?.snap,
      trimChildren: HardwareKeyboard.instance.isAltPressed,
    )) {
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
    // Single source of truth: trims send exact absolute (start, duration) from drag-start
    // snapshot so Dart preview and C++ engine can never drift or collapse.
    // Coalesce engine span pushes to ~33ms while notifying Flutter immediately so video trim drags stay fluid.
    if (_span.kind == SpanDragKind.head || _span.kind == SpanDragKind.tail) {
      final span = _span.targetLeadSpan!;
      final fps = WorkspaceController.fps;
      final startSec = span.inF / fps;
      final durSec = (span.outF - span.inF) / fps;
      final now = DateTime.now();
      if (_lastTrimPush == null ||
          now.difference(_lastTrimPush!).inMilliseconds >= 33) {
        _lastTrimPush = now;
        _pendingTrimSpan = null;
        timeline_service.dragBarSpan(ws, startSec, durSec);
      } else {
        _pendingTrimSpan = (startSec, durSec);
      }
    } else {
      timeline_service.dragBarPart(
        ws,
        'bar',
        _span.delta / WorkspaceController.fps,
      );
    }
    notifyListeners();
  }

  void _pushKeyOverlay(WorkspaceController ws) {
    if (!timeline_service.isConnected(ws) || _slideKeys.isEmpty) return;
    final fps = WorkspaceController.fps;
    final buf = StringBuffer();
    for (final k in _slideKeys) {
      final to = _span.targetFrameFor(k.layer, k.frame, k.property);
      if (buf.isNotEmpty) buf.write(' ');
      buf
        ..write(k.layer)
        ..write('|')
        ..write(k.property ?? '')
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
    if (!keep) {
      _clearPointerState();
      _clearPendingTaps();
    }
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
      if (keep && fd.moved && timeline_service.isConnected(ws)) {
        final token = _commit.start();
        onDragStateChanged?.call();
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
            if (!_commit.finish(token)) return;
            _fade = null;
            ws.reread();
            notifyListeners();
          },
        );
      } else {
        _fade = null;
        onDragStateChanged?.call();
        notifyListeners();
      }
      return;
    }
    final ws = workspace!;
    final kind = _span.kind;
    if (kind == SpanDragKind.keySlide || kind == SpanDragKind.keyStretch) {
      final cache = _slideCache;
      final oldKeys = _slideKeys;
      final oldStretches = _slideStretches;
      final commit = keep && _span.moved && timeline_service.isConnected(ws);
      final targetMap = commit
          ? {
              for (final e in cache)
                (layer: e.layer, frame: e.frame, property: e.property): _span
                    .targetFrameFor(e.layer, e.frame, e.property),
            }
          : const <SelectedKeyframe, int>{};
      final nextKeys = commit
          ? [
              for (final k in oldKeys)
                (
                  layer: k.layer,
                  frame: _span.targetFrameFor(k.layer, k.frame, k.property),
                  property: k.property,
                ),
            ]
          : const <SelectedKeyframe>[];
      final nextStretchStarts = commit
          ? [
              for (final s in oldStretches)
                (
                  layer: s.layer,
                  name: s.name,
                  from: _span.targetFrameFor(s.layer, s.from, s.name),
                ),
            ]
          : const <({int layer, String name, int from})>[];
      _slideCache = const [];
      _slideKeys = const [];
      _slideStretches = const [];
      if (commit && targetMap.isNotEmpty) {
        // Option+drag (without Ctrl stagger) duplicates keyframes in place like AE / Blender / Premiere.
        final duplicate =
            kind == SpanDragKind.keySlide &&
            HardwareKeyboard.instance.isAltPressed &&
            !HardwareKeyboard.instance.isControlPressed;
        // Hold preview until the committed snapshot arrives so keyframes never flicker back.
        final token = _commit.start();
        onDragStateChanged?.call();
        ws.live.done(
          (m) {
            final touched = duplicate
                ? duplicateCachedKeyMoves(
                    m,
                    cache,
                    (layer, frame, property) =>
                        targetMap[(
                          layer: layer,
                          frame: frame,
                          property: property,
                        )] ??
                        frame,
                  )
                : commitCachedKeyMoves(
                    m,
                    cache,
                    (layer, frame, property) =>
                        targetMap[(
                          layer: layer,
                          frame: frame,
                          property: property,
                        )] ??
                        frame,
                  );
            // Clear the in-memory keyframe overlay atomically in the same render-thread batch.
            timeline_service.clearKeyOverlayInBatch(m);
            return touched;
          },
          (_) {
            if (!_commit.finish(token)) return;
            _span.clear();
            ws.reread();
            if (nextStretchStarts.isNotEmpty) {
              final restored = [
                for (final s in nextStretchStarts)
                  ?ws.stretchAt(s.layer, s.name, s.from),
              ];
              if (restored.isNotEmpty) {
                ws.pickStretches(restored, lead: restored.last);
              }
            } else if (nextKeys.isNotEmpty) {
              ws.pickKeys(nextKeys);
            }
            notifyListeners();
          },
        );
        return;
      }
      timeline_service.dragKeyOverlay(ws, '');
      _span.clear();
      onDragStateChanged?.call();
      notifyListeners();
      return;
    }

    final block = _span.block;
    final moved = _span.moved;

    if (block == null || !timeline_service.isConnected(ws)) {
      _span.clear();
      onDragStateChanged?.call();
      notifyListeners();
      return;
    }
    void finishClear(int token) {
      if (!_commit.finish(token)) return;
      _span.clear();
      notifyListeners();
    }

    final pendingSpan = _pendingTrimSpan;
    _pendingTrimSpan = null;
    _lastTrimPush = null;
    if (keep && moved && ws.live.isOpen) {
      if (pendingSpan != null &&
          (kind == SpanDragKind.head || kind == SpanDragKind.tail)) {
        timeline_service.dragBarSpan(ws, pendingSpan.$1, pendingSpan.$2);
      }
      final token = _commit.start();
      _slipWasFrame = null;
      onDragStateChanged?.call();
      if (_span.isTrimmingChildren && _span.targetLeadSpan != null) {
        final leadSpan = _span.targetLeadSpan!;
        final nextChildren = _span.targetChildSpans;
        final groupIds = {
          for (final l in ws.layers)
            if (l.kind == LayerKind.group) l.id,
        };
        ws.live.releaseLocal();
        ws.after(
          timeline_service.commitGroupBulkTrim(
            ws,
            leadId: block.leadId,
            leadSpan: leadSpan,
            isHead: kind == SpanDragKind.head,
            origChildSpans: block.childSpans,
            nextChildSpans: nextChildren,
            groupIds: groupIds,
            origPeerSpans: block.peerSpans,
            nextPeerSpans: _span.targetPeerSpans,
          ),
          (done, why) {
            finishClear(token);
            if (!done && why.isNotEmpty) {
              ws.notice = 'Not taken: ${why.split(':').first}';
            }
          },
        );
      } else if (_span.targetPeerSpans.isNotEmpty) {
        final nextPeers = _span.targetPeerSpans;
        ws.live.releaseLocal();
        ws.after(
          timeline_service.commitMultiBarTrim(
            ws,
            isHead: kind == SpanDragKind.head,
            origPeerSpans: block.peerSpans,
            nextPeerSpans: nextPeers,
          ),
          (done, why) {
            finishClear(token);
            if (!done && why.isNotEmpty) {
              ws.notice = 'Not taken: ${why.split(':').first}';
            }
          },
        );
      } else {
        ws.live.letGo(
          keep: true,
          then: (done, why) {
            finishClear(token);
            if (!done && why.isNotEmpty) {
              ws.notice = 'Not taken: ${why.split(':').first}';
            }
          },
        );
      }
    } else {
      if (!keep && _slipWasFrame != null) {
        ws.frame = _slipWasFrame!;
      }
      _slipWasFrame = null;
      ws.live.letGo(keep: false);
      _span.clear();
      onDragStateChanged?.call();
      notifyListeners();
    }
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

  /// Click release (only fires when the gesture did not become a drag):
  /// finishes deferred plain-click narrowing/clearing and handles property-lane double-click keyframe creation.
  void tapUp(Offset p) => _tapUpHit(p, null);

  void _tapUpHit(Offset p, TrackHit? latchedHit) {
    final ws = workspace!;
    final pending = _pendingTap;
    final wasAlt = _downAlt;
    _downMods = (add: false, span: false);
    _downAlt = false;
    _clearPendingTaps();

    if (wasAlt && timeline_service.isConnected(ws)) {
      final hit = latchedHit ?? hitAt(p);
      if (hit
          case BarBodyHit(:final layer) ||
              BarFadeHit(:final layer) ||
              BarTrimHit(:final layer)) {
        timeline_service.toggleWorkClamp(ws, target: layer);
        return;
      }
    }

    if (pending?.key case final key?) {
      ws.pickKey(key);
      return;
    }
    if (pending?.stretch case final st?) {
      ws.pickStretches([st], lead: st);
      return;
    }
    if (pending?.layer case final id?) {
      ws.select(id);
      ws.selection.lead = id;
      return;
    }
    if (pending?.clear == true) {
      if (timeline_service.isConnected(ws)) {
        final hit = latchedHit ?? hitAt(p);
        if (hit is LaneBlankHit) {
          if (_checkLaneDoubleClick(ws, hit.layer.id, hit.property, p)) {
            return;
          }
          // Clicking empty space in a property lane clears key/stretch picks while keeping the layer selected.
          ws.clearKeys();
          return;
        }
      }
      ws.select(null);
      return;
    }

    if (!timeline_service.isConnected(ws)) return;
    switch (latchedHit ?? hitAt(p)) {
      case LaneStretchHit(:final layer, :final property) ||
          LaneBlankHit(:final layer, :final property):
        _checkLaneDoubleClick(ws, layer.id, property, p);
      default:
        break;
    }
  }

  bool _checkLaneDoubleClick(
    WorkspaceController ws,
    int layerId,
    String property,
    Offset p,
  ) {
    final now = DateTime.now();
    final twice =
        _lanePressed != null &&
        now.difference(_lanePressed!) < kDoubleTapTimeout &&
        (p - _laneAt).distance < kDoubleTapSlop;
    _lanePressed = twice ? null : now;
    _laneAt = p;
    if (!twice) return false;
    final f = _viewport.view.frameAt(p.dx);
    ws.after(
      timeline_service.addKeyframe(
        ws,
        layerId,
        property,
        math.max(0, f.round()) / WorkspaceController.fps,
      ),
    );
    return true;
  }

  /// Press: unified immediate selection for bars, keys, and stretches (both bar rows and property lanes).
  /// When clicking an already multi-selected item without modifiers, defers narrowing to [tapUp] so dragging moves all.
  void tapDown(Offset p) => _tapDownHit(p, hitAt(p));

  void _tapDownHit(Offset p, TrackHit hit) {
    _clearPendingTaps();
    final ws = workspace!;
    final k = clickKeys();
    _downMods = k;
    _downAlt = HardwareKeyboard.instance.isAltPressed;

    switch (hit) {
      case StretchHandleHit():
        return;
      case LaneKeyHit(:final layer, :final property, :final frame):
        final SelectedKeyframe key = (
          layer: layer.id,
          frame: frame,
          property: property,
        );
        if (!k.add && !k.span && ws.keys.length > 1 && ws.keys.contains(key)) {
          _pendingTap = (layer: null, key: key, stretch: null, clear: false);
          return;
        }
        selectTimelineKeyframe(
          ws,
          key,
          order: orderedLaneKeyframesFor(
            ws,
            includeLayer: layer.id,
            includeProperty: property,
          ),
          add: k.add,
          span: k.span,
        );
      case LaneStretchHit(
        :final layer,
        :final property,
        :final fromFrame,
        :final laneFrames,
      ):
        final target = resolveTimelineStretch(
          ws,
          layer.id,
          property,
          fromFrame,
        );
        if (!k.add &&
            !k.span &&
            target != null &&
            ws.stretches.length > 1 &&
            ws.stretches.contains(target)) {
          _pendingTap = (layer: null, key: null, stretch: target, clear: false);
          return;
        }
        selectTimelineStretch(
          ws,
          layer.id,
          property,
          fromFrame,
          laneFrames: laneFrames,
          add: k.add,
          span: k.span,
        );
      case LaneBlankHit():
        if (!k.add && !k.span) {
          _pendingTap = (layer: null, key: null, stretch: null, clear: true);
        }
      case BarKeyHit(:final layer, :final frame):
        final SelectedKeyframe key = (
          layer: layer.id,
          frame: frame,
          property: null,
        );
        if (!k.add && !k.span && ws.keys.length > 1 && ws.keys.contains(key)) {
          _pendingTap = (layer: null, key: key, stretch: null, clear: false);
          return;
        }
        selectTimelineKeyframe(ws, key, add: k.add, span: k.span);
      case BarFadeHit(:final layer) ||
          BarTrimHit(:final layer) ||
          BarBodyHit(:final layer):
        _selectBarOnDown(ws, layer.id, k);
      case EmptyTrackHit(:final layer, :final locked):
        if (layer != null && locked) {
          final f = _viewport.view.frameAt(p.dx);
          if (f >= layer.inF && f <= layer.outF) {
            _selectBarOnDown(ws, layer.id, k);
            ws.notice = 'Layer is locked';
            return;
          }
        }
        if (!k.add && !k.span) {
          _pendingTap = (layer: null, key: null, stretch: null, clear: true);
        }
      case BarSlipHit():
        if (!k.add && !k.span) {
          _pendingTap = (layer: null, key: null, stretch: null, clear: true);
        }
    }
  }

  void _selectBarOnDown(
    WorkspaceController ws,
    int layerId,
    ({bool add, bool span}) k,
  ) {
    if (!k.add && !k.span) {
      if (ws.many.length > 1 && ws.many.contains(layerId)) {
        _pendingTap = (layer: layerId, key: null, stretch: null, clear: false);
        return;
      }
      if (ws.selected == layerId &&
          ws.many.isEmpty &&
          ws.keys.isEmpty &&
          ws.stretches.isEmpty) {
        return;
      }
    }
    selectTimelineLayer(ws, layerId, add: k.add, span: k.span);
  }

  /// Cursor for the pointer at [p].
  MouseCursor cursorAt(Offset p) => cursorForTrackHit(hitAt(p));

  bool _grabHit(Offset p, TrackHit hit) {
    final ws = workspace!, v = _viewport.view;
    if (!timeline_service.isConnected(ws)) return false;

    switch (hit) {
      case StretchHandleHit(:final isLeft, :final lo, :final hi):
        final keys = ws.keys.toList();
        _slideKeys = keys;
        _slideStretches = const [];
        _slideCache = timeline_service.cacheSelectedSlide(ws, keys);
        _span.beginKeyStretch(
          keys: keys,
          anchorFrame: isLeft ? hi : lo,
          fromFrame: lo,
          toFrame: hi,
        );
        _targets = ws.snapTargets(skip: {for (final k in keys) k.layer});
        if (ws.playing) ws.playing = false;
        return true;

      case LaneKeyHit(:final layer, :final property, :final frame):
        return _beginKeySlide(
          ws,
          layerId: layer.id,
          frame: frame,
          property: property,
        );

      case LaneStretchHit(:final layer, :final property):
        // Inside any selected stretch on this lane: slide ALL selected stretches across lanes together.
        final f = v.frameAt(p.dx);
        final hitSelected = ws.stretches.any(
          (s) =>
              s.layer == layer.id &&
              s.name == property &&
              f >= s.from &&
              f <= s.to,
        );
        if (!hitSelected) return false;
        final flags = RowFlags(ws);
        final activeStretches = [
          for (final s in ws.stretches)
            if (!flags.isEffectivelyLocked(s.layer)) s,
        ];
        if (activeStretches.isEmpty) return false;
        final boundary = <SelectedKeyframe>{
          for (final s in activeStretches) ...[
            (layer: s.layer, frame: s.from, property: s.name),
            (layer: s.layer, frame: s.to, property: s.name),
          ],
        }.toList();
        if (ws.playing) ws.playing = false;
        _slideKeys = boundary;
        _slideStretches = activeStretches;
        _slideCache = timeline_service.cacheSelectedSlide(ws, boundary);
        _span.beginKeySlide(keys: boundary, grabFrame: f.round());
        _targets = ws.snapTargets(
          skip: {for (final s in activeStretches) s.layer, ...ws.many},
        );
        return true;

      case LaneBlankHit():
        return false;

      case BarFadeHit(:final layer, :final isIn):
        final vol =
            layerValue(
              ws,
              layer.id,
              'volume',
              layer.inF / WorkspaceController.fps,
            ) ??
            1.0;
        final fade = readAudioFade(
          layer,
          fps: WorkspaceController.fps,
          fallbackPeak: vol,
        );
        ws.select(layer.id);
        if (ws.playing) ws.playing = false;
        _fade = (
          id: layer.id,
          isIn: isIn,
          inF: layer.inF,
          outF: layer.outF,
          fadeInF: fade.fadeInF,
          fadeOutF: fade.fadeOutF,
          peak: fade.peak,
          moved: false,
        );
        notifyListeners();
        return true;

      case BarKeyHit(:final layer, :final frame):
        return _beginKeySlide(ws, layerId: layer.id, frame: frame);

      case BarSlipHit(:final layer):
        return _beginBarDrag(ws, layer, SpanDragKind.slip, p);
      case BarTrimHit(:final layer, :final isHead):
        return _beginBarDrag(
          ws,
          layer,
          isHead ? SpanDragKind.head : SpanDragKind.tail,
          p,
        );
      case BarBodyHit(:final layer):
        return _beginBarDrag(ws, layer, SpanDragKind.bar, p);

      case EmptyTrackHit():
        return false;
    }
  }

  bool _beginKeySlide(
    WorkspaceController ws, {
    required int layerId,
    required int frame,
    String? property,
  }) {
    final held = (layer: layerId, frame: frame, property: property);
    final all = ws.keys.contains(held) ? ws.keys.toList() : [held];
    if (!ws.keys.contains(held)) ws.pickKey(held);
    if (ws.playing) ws.playing = false;
    _slideKeys = all;
    _slideStretches = const [];
    _slideCache = timeline_service.cacheSelectedSlide(ws, all);
    _span.beginKeySlide(keys: all, grabFrame: frame);
    _targets = ws.snapTargets(skip: {for (final k in all) k.layer});
    return true;
  }

  bool _beginBarDrag(
    WorkspaceController ws,
    Layer l,
    SpanDragKind kind,
    Offset p,
  ) {
    // Keep multi-selection when grabbing or trimming one of the selected bars; avoid redundant select rebuilds.
    final isMultiBarOrTrim =
        (kind == SpanDragKind.bar ||
            kind == SpanDragKind.head ||
            kind == SpanDragKind.tail) &&
        ws.many.length > 1 &&
        ws.many.contains(l.id);
    if (ws.selected != l.id && !isMultiBarOrTrim) {
      ws.select(l.id);
    }
    if (ws.playing) ws.playing = false;

    final Set<int> members;
    var childSpans = const <int, ({int inF, int outF})>{};
    var peerSpans = const <int, ({int inF, int outF})>{};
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
      if (kind == SpanDragKind.head || kind == SpanDragKind.tail) {
        final byId = {for (final k in ws.layers) k.id: k};
        final flags = RowFlags(ws);
        if (ws.many.length > 1 && ws.many.contains(l.id)) {
          peerSpans = {
            for (final id in ws.many)
              if (id != l.id &&
                  byId[id] != null &&
                  !flags.isEffectivelyLocked(id))
                id: (inF: byId[id]!.inF, outF: byId[id]!.outF),
          };
        }
        if (l.kind == LayerKind.group) {
          final desc = timeline_service.expandWithDescendants(ws, [l.id]);
          childSpans = {
            for (final id in desc)
              if (id != l.id && byId[id] != null && !peerSpans.containsKey(id))
                id: (inF: byId[id]!.inF, outF: byId[id]!.outF),
          };
        }
      }
      ws.live.hold(l.id);
    }

    _slip.start(ws, l);
    _slipWasFrame = null;
    if (kind == SpanDragKind.slip && (ws.frame < l.inF || ws.frame >= l.outF)) {
      _slipWasFrame = ws.frame;
      ws.frame = l.inF;
    }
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
        childSpans: childSpans,
        peerSpans: peerSpans,
      ),
      grabFrame: _viewport.view.frameAt(p.dx),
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
