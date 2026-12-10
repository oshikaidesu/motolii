// Keyframe slide, stretch-handle, and ease-stretch drag lifecycle and batch commit for the timeline track area.
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/foundation.dart' show VoidCallback;

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/keyframe_moves.dart'
    show SlideEntry, commitCachedKeyMoves, duplicateCachedKeyMoves;
import 'package:motolii/workspace/state/live_edit.dart';
import 'package:motolii/workspace/state/timeline/timeline_grid.dart';
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';
import 'package:motolii/workspace/timeline/timeline_span_drag.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// Owns keyframe slide/stretch pickup, live overlay pushes, and 1-shot batch commit on release.
class TrackKeyframeDrag {
  List<SlideEntry> _slideCache = const [];
  List<SelectedKeyframe> _slideKeys = const [];
  List<StretchPicked> _slideStretches = const [];

  /// Clears cached slide/stretch state when a drag is cancelled or superseded.
  void clear() {
    _slideCache = const [];
    _slideKeys = const [];
    _slideStretches = const [];
  }

  /// Stretch handles when >= 2 keyframes are selected, tracking live stretch endpoints.
  (int, int)? stretchHandles(WorkspaceController? ws, TimelineSpanDrag span) {
    if (span.liveStretchHandles case final live?) return live;
    if (ws == null || ws.keys.length < 2) return null;
    final first = ws.keys.first;
    var lo = span.previewKeyFrame(
      first.layer,
      first.frame,
      property: first.property,
    );
    var hi = lo;
    for (final k in ws.keys) {
      final f = span.previewKeyFrame(k.layer, k.frame, property: k.property);
      if (f < lo) lo = f;
      if (f > hi) hi = f;
    }
    return lo < hi ? (lo, hi) : null;
  }

  /// Starts a proportional stretch drag on the currently selected keyframes.
  List<SnapTarget> beginKeyStretch(
    WorkspaceController ws,
    TimelineSpanDrag span, {
    required bool isLeft,
    required int lo,
    required int hi,
    required VoidCallback onCancel,
  }) {
    final keys = ws.keys.toList();
    _slideKeys = keys;
    _slideStretches = const [];
    _slideCache = timeline_service.cacheSelectedSlide(ws, keys);
    span.beginKeyStretch(
      keys: keys,
      anchorFrame: isLeft ? hi : lo,
      fromFrame: lo,
      toFrame: hi,
    );
    ws.live.holdKeyOverlay(onCancel: onCancel);
    return ws.snapTargets(skip: {for (final k in keys) k.layer});
  }

  /// Starts sliding the held keyframe (or the whole selection if it is already selected).
  List<SnapTarget> beginKeySlide(
    WorkspaceController ws,
    TimelineSpanDrag span, {
    required int layerId,
    required int frame,
    double? grabFrame,
    String? property,
    required VoidCallback onCancel,
  }) {
    final held = (layer: layerId, frame: frame, property: property);
    final all = ws.keys.contains(held) ? ws.keys.toList() : [held];
    if (!ws.keys.contains(held)) ws.pickKey(held);
    return beginKeyBatchSlide(
      ws,
      span,
      keys: all,
      grabFrame: grabFrame ?? frame.toDouble(),
      snapAnchorFrame: frame,
      onCancel: onCancel,
    );
  }

  /// Starts sliding an explicit batch of [keys] (e.g. a vertical multi-layer slice from the Summary row).
  List<SnapTarget> beginKeyBatchSlide(
    WorkspaceController ws,
    TimelineSpanDrag span, {
    required List<SelectedKeyframe> keys,
    required num grabFrame,
    int? snapAnchorFrame,
    required VoidCallback onCancel,
  }) {
    ws.live.holdKeyOverlay(onCancel: onCancel);
    _slideKeys = keys;
    _slideStretches = const [];
    _slideCache = timeline_service.cacheSelectedSlide(ws, keys);
    span.beginKeySlide(
      keys: keys,
      grabFrame: grabFrame,
      snapAnchorFrame: snapAnchorFrame,
    );
    return ws.snapTargets(skip: {for (final k in keys) k.layer});
  }

  /// Starts sliding all unlocked selected ease stretches together, or returns null if [frameAt] missed them.
  List<SnapTarget>? beginStretchSlide(
    WorkspaceController ws,
    TimelineSpanDrag span, {
    required int layerId,
    required String property,
    required double frameAt,
    required VoidCallback onCancel,
  }) {
    final hitSelected = ws.stretches.any(
      (s) =>
          s.layer == layerId &&
          s.name == property &&
          frameAt >= s.from &&
          frameAt <= s.to,
    );
    if (!hitSelected) return null;
    final flags = RowFlags(ws);
    final activeStretches = [
      for (final s in ws.stretches)
        if (!flags.isEffectivelyLocked(s.layer)) s,
    ];
    if (activeStretches.isEmpty) return null;
    final boundary = <SelectedKeyframe>{
      for (final s in activeStretches) ...[
        (layer: s.layer, frame: s.from, property: s.name),
        (layer: s.layer, frame: s.to, property: s.name),
      ],
    }.toList();
    ws.live.holdKeyOverlay(onCancel: onCancel);
    _slideKeys = boundary;
    _slideStretches = activeStretches;
    _slideCache = timeline_service.cacheSelectedSlide(ws, boundary);
    span.beginKeySlide(
      keys: boundary,
      grabFrame: frameAt,
      snapAnchorFrame: activeStretches.first.from,
    );
    return ws.snapTargets(
      skip: {for (final s in activeStretches) s.layer, ...ws.many},
    );
  }

  /// Pushes live preview keyframe timings to the engine overlay during slide/stretch.
  void pushOverlay(WorkspaceController ws, TimelineSpanDrag span) {
    if (!projectOpen(ws) || _slideKeys.isEmpty) return;
    final fps = ws.composition.frameRate;
    final buf = StringBuffer();
    for (final k in _slideKeys) {
      final to = span.targetFrameFor(k.layer, k.frame, k.property);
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
    ws.live.updateKeyOverlay(buf.toString());
  }

  /// Commits (or duplicates on Option+drag) or cancels the active keyframe/stretch drag.
  void finish(
    WorkspaceController ws,
    TimelineSpanDrag span,
    PendingCommit commitGate, {
    required bool keep,
    required SpanDragKind kind,
    required VoidCallback? onDragStateChanged,
    required VoidCallback onNotify,
  }) {
    final cache = _slideCache;
    final oldKeys = _slideKeys;
    final oldStretches = _slideStretches;
    final commit = keep && span.moved && projectOpen(ws);
    final targetMap = commit
        ? {
            for (final e in cache)
              (layer: e.layer, frame: e.frame, property: e.property): span
                  .targetFrameFor(e.layer, e.frame, e.property),
          }
        : const <SelectedKeyframe, int>{};
    final nextKeys = commit
        ? [
            for (final k in oldKeys)
              (
                layer: k.layer,
                frame: span.targetFrameFor(k.layer, k.frame, k.property),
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
                from: span.targetFrameFor(s.layer, s.from, s.name),
              ),
          ]
        : const <({int layer, String name, int from})>[];
    clear();

    if (commit && targetMap.isNotEmpty) {
      // Option+drag (without Ctrl stagger) duplicates keyframes in place.
      final duplicate =
          kind == SpanDragKind.keySlide &&
          HardwareKeyboard.instance.isAltPressed &&
          !HardwareKeyboard.instance.isControlPressed;
      // Hold preview until the committed snapshot arrives so keyframes never flicker back.
      final token = commitGate.start();
      onDragStateChanged?.call();
      final fps = ws.composition.frameRate;
      ws.live.commitKeyOverlay(
        (m) => duplicate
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
                fps: fps,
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
                fps: fps,
              ),
        then: (_) {
          if (!commitGate.finish(token)) return;
          span.clear();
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
          onNotify();
        },
      );
      return;
    }
    if (!ws.live.cancel()) {
      span.clear();
      onDragStateChanged?.call();
      onNotify();
    }
  }
}
