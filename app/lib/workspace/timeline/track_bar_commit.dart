// Layer bar move, trim, group bulk-trim, and slip-edit startup, coalesced live pushes, and batch commits.
import 'dart:ui' show Offset;

import 'package:flutter/foundation.dart' show VoidCallback;

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/live_edit.dart';
import 'package:motolii/workspace/state/timeline/timeline_grid.dart';
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_span_drag.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// Owns bar/trim/slip drag startup, throttled live span updates, and 1-shot batch commits.
class TrackBarCommit {
  DateTime? _lastTrimPush;
  (double, double)? _pendingTrimSpan;
  int? _slipWasFrame;

  /// Restores any temporary slip-edit playhead seek and clears pending trim throttle state.
  void clearOnCancel(WorkspaceController? ws) {
    if (_slipWasFrame != null && ws != null) {
      ws.frame = _slipWasFrame!;
    }
    _slipWasFrame = null;
    _pendingTrimSpan = null;
    _lastTrimPush = null;
  }

  /// Starts a bar move, head/tail trim, or slip drag and returns snap targets for it.
  List<SnapTarget> beginBarDrag(
    WorkspaceController ws,
    TimelineSpanDrag span,
    SlipEdit slip,
    TimelineViewport viewport, {
    required Layer layer,
    required SpanDragKind kind,
    required Offset p,
    required VoidCallback onCancel,
  }) {
    // Keep multi-selection when grabbing or trimming one of the selected bars; avoid redundant select rebuilds.
    final isMultiBarOrTrim =
        (kind == SpanDragKind.bar ||
            kind == SpanDragKind.head ||
            kind == SpanDragKind.tail) &&
        ws.many.length > 1 &&
        ws.many.contains(layer.id);
    if (ws.selected != layer.id && !isMultiBarOrTrim) {
      ws.select(layer.id);
    }
    if (ws.playing) ws.playing = false;

    final Set<int> members;
    var childSpans = const <int, ({int inF, int outF})>{};
    var peerSpans = const <int, ({int inF, int outF})>{};
    var peerSourceBounds = const <int, (int, int)>{};
    var minIn = layer.inF;
    var maxOut = layer.outF;
    if (kind == SpanDragKind.bar) {
      final seeds = <int>{
        layer.id,
        if (ws.many.length > 1 && ws.many.contains(layer.id)) ...ws.many,
      };
      final byId = {for (final k in ws.layers) k.id: k};
      members = {
        layer.id,
        ...timeline_service.expandWithDescendants(ws, seeds),
      };
      for (final id in members) {
        if (byId[id] case final member?) {
          if (member.inF < minIn) minIn = member.inF;
          if (member.outF > maxOut) maxOut = member.outF;
        }
      }
      if (members.length > 1) {
        ws.live.holdBars([
          layer.id,
          for (final id in members)
            if (id != layer.id) id,
        ], onCancel: onCancel);
      } else {
        ws.live.hold(layer.id, onCancel: onCancel);
      }
    } else {
      members = {layer.id};
      if (kind == SpanDragKind.head || kind == SpanDragKind.tail) {
        final byId = {for (final k in ws.layers) k.id: k};
        final flags = RowFlags(ws);
        if (ws.many.length > 1 && ws.many.contains(layer.id)) {
          peerSpans = {
            for (final id in ws.many)
              if (id != layer.id &&
                  byId[id] != null &&
                  !flags.isEffectivelyLocked(id))
                id: (inF: byId[id]!.inF, outF: byId[id]!.outF),
          };
          peerSourceBounds = {
            for (final id in peerSpans.keys) id: ?slip.wholeOf(ws, byId[id]!),
          };
        }
        if (layer.kind == LayerKind.group) {
          final desc = timeline_service.expandWithDescendants(ws, [layer.id]);
          childSpans = {
            for (final id in desc)
              if (id != layer.id &&
                  byId[id] != null &&
                  !peerSpans.containsKey(id))
                id: (inF: byId[id]!.inF, outF: byId[id]!.outF),
          };
        }
      }
      ws.live.hold(layer.id, onCancel: onCancel);
    }

    slip.start(ws, layer);
    _slipWasFrame = null;
    if (kind == SpanDragKind.slip &&
        (ws.frame < layer.inF || ws.frame >= layer.outF)) {
      _slipWasFrame = ws.frame;
      ws.frame = layer.inF;
    }
    span.beginBar(
      kind: kind,
      block: SpanBlock(
        leadId: layer.id,
        leadIn: layer.inF,
        leadOut: layer.outF,
        memberIds: members,
        minIn: minIn,
        maxOut: maxOut,
        sourceBounds: slip.whole,
        childSpans: childSpans,
        peerSpans: peerSpans,
        peerSourceBounds: peerSourceBounds,
      ),
      grabFrame: viewport.view.frameAt(p.dx),
    );
    return ws.snapTargets(skip: {...members, ...ws.many});
  }

  /// Pushes the active bar/trim/slip preview to the engine. Returns true when callers should repaint.
  bool pushUpdate(
    WorkspaceController ws,
    TimelineSpanDrag span,
    SlipEdit slip,
  ) {
    final b = span.block!;
    if (span.kind == SpanDragKind.slip) {
      slip.slipBy(ws, b.leadId, span.delta, barIn: b.leadIn, barOut: b.leadOut);
      return false;
    }
    final fps = ws.composition.frameRate;
    // Coalesce engine span pushes to ~33ms while repainting Flutter immediately so video trim drags stay fluid.
    if (span.kind == SpanDragKind.head || span.kind == SpanDragKind.tail) {
      final target = span.targetLeadSpan!;
      final startSec = target.inF / fps;
      final durSec = (target.outF - target.inF) / fps;
      final now = DateTime.now();
      if (_lastTrimPush == null ||
          now.difference(_lastTrimPush!).inMilliseconds >= 33) {
        _lastTrimPush = now;
        _pendingTrimSpan = null;
        ws.live.updateBarSpan(startSec, durSec);
      } else {
        _pendingTrimSpan = (startSec, durSec);
      }
    } else {
      ws.live.updateBarPart('bar', span.delta / fps);
    }
    return true;
  }

  /// Commits or cancels the active bar/trim/slip drag as a single undo step.
  void finish(
    WorkspaceController ws,
    TimelineSpanDrag span,
    PendingCommit commitGate, {
    required bool keep,
    required SpanDragKind kind,
    required VoidCallback? onDragStateChanged,
    required VoidCallback onNotify,
  }) {
    final block = span.block;
    final moved = span.moved;

    if (block == null || !projectOpen(ws)) {
      span.clear();
      onDragStateChanged?.call();
      onNotify();
      return;
    }

    void finishClear(int token) {
      if (!commitGate.finish(token)) return;
      span.clear();
      onNotify();
    }

    final pendingSpan = _pendingTrimSpan;
    _pendingTrimSpan = null;
    _lastTrimPush = null;
    if (keep && moved && ws.live.isOpen) {
      if (pendingSpan != null &&
          (kind == SpanDragKind.head || kind == SpanDragKind.tail)) {
        ws.live.updateBarSpan(pendingSpan.$1, pendingSpan.$2);
      }
      final token = commitGate.start();
      _slipWasFrame = null;
      onDragStateChanged?.call();
      final fps = ws.composition.frameRate;
      if (span.isTrimmingChildren && span.targetLeadSpan != null) {
        final leadSpan = span.targetLeadSpan!;
        final nextChildren = span.targetChildSpans;
        final nextPeers = span.targetPeerSpans;
        final groupIds = {
          for (final l in ws.layers)
            if (l.kind == LayerKind.group) l.id,
        };
        ws.live.commitCarryBatch(
          (m) => timeline_service.appendGroupBulkTrimWrites(
            m,
            leadId: block.leadId,
            leadSpan: leadSpan,
            isHead: kind == SpanDragKind.head,
            origChildSpans: block.childSpans,
            nextChildSpans: nextChildren,
            groupIds: groupIds,
            origPeerSpans: block.peerSpans,
            nextPeerSpans: nextPeers,
            fps: fps,
          ),
          then: (done, why) {
            finishClear(token);
            if (!done && why.isNotEmpty) {
              ws.notice = 'Not taken: ${why.split(':').first}';
            }
          },
        );
      } else if (span.targetPeerSpans.isNotEmpty) {
        final nextPeers = span.targetPeerSpans;
        ws.live.commitCarryBatch(
          (m) => timeline_service.appendMultiBarTrimWrites(
            m,
            isHead: kind == SpanDragKind.head,
            origPeerSpans: block.peerSpans,
            nextPeerSpans: nextPeers,
            fps: fps,
          ),
          then: (done, why) {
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
      if (!ws.live.cancel()) {
        if (!keep && _slipWasFrame != null) {
          ws.frame = _slipWasFrame!;
        }
        _slipWasFrame = null;
        span.clear();
        onDragStateChanged?.call();
        onNotify();
      }
    }
  }
}
