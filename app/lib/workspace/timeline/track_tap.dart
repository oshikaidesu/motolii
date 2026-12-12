// Click selection, deferred multi-select narrowing, lane double-click keyframe creation,
// and marquee box hit collection for the timeline track area.
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:flutter/gestures.dart' show kDoubleTapSlop, kDoubleTapTimeout;
import 'package:flutter/services.dart' show HardwareKeyboard;

import 'package:motolii/widgets/primitives/picks.dart' show clickKeys;

import 'package:motolii/workspace/state/ease/ease_writes.dart' show settleEase;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart';
import 'package:motolii/workspace/timeline/timeline_hit.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// Owns non-drag click selection, double-click lane keyframing, and marquee box selection.
class TrackTapSelection {
  DateTime? _lanePressed;
  Offset _laneAt = Offset.zero;
  // Single deferred release action when pointer down landed on an already multi-selected item or blank space,
  // so drags preserve the multi-selection while plain clicks narrow or clear on release.
  ({int? layer, SelectedKeyframe? key, StretchPicked? stretch, bool clear})?
  _pendingTap;
  ({bool add, bool span}) _downMods = (add: false, span: false);
  bool _downAlt = false;

  /// Clears any pending deferred tap release action.
  void clearPending() => _pendingTap = null;

  /// Immediate selection on pointer down (defers narrowing multi-selections until release).
  void tapDownHit(
    WorkspaceController ws,
    TimelineViewport viewport,
    Offset p,
    TrackHit hit,
  ) {
    clearPending();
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
      case BarTrimHit(:final layer) ||
          BarFadeHit(:final layer) ||
          BarBodyHit(:final layer):
        _selectBarOnDown(ws, layer.id, k);
      case EmptyTrackHit(:final layer, :final locked):
        if (layer != null && locked) {
          final f = viewport.view.frameAt(p.dx);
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

  /// Finishes deferred plain-click narrowing/clearing and lane double-click keyframe creation.
  void tapUpHit(
    WorkspaceController ws,
    TimelineViewport viewport,
    Offset p,
    TrackHit? latchedHit,
    TrackHit Function(Offset p) hitAt,
  ) {
    final pending = _pendingTap;
    final wasAlt = _downAlt;
    _downMods = (add: false, span: false);
    _downAlt = false;
    clearPending();

    if (wasAlt && projectOpen(ws)) {
      final hit = latchedHit ?? hitAt(p);
      if (hit case BarBodyHit(:final layer) || BarTrimHit(:final layer)) {
        timeline_service.toggleWorkClamp(ws, target: layer);
        return;
      }
      if (hit case LaneStretchHit(
        :final layer,
        :final property,
        :final fromFrame,
      )) {
        // Ableton-style Option+double-click on a curved lane segment resets it to Linear.
        final now = DateTime.now();
        final isDouble =
            _lanePressed != null &&
            now.difference(_lanePressed!) < kDoubleTapTimeout &&
            (p - _laneAt).distance < kDoubleTapSlop;
        _lanePressed = isDouble ? null : now;
        _laneAt = p;
        if (isDouble) {
          settleEase(ws, 'Linear', [
            (layer.id, property, fromFrame / ws.composition.frameRate),
          ], (_) {});
        }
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
      if (projectOpen(ws)) {
        final hit = latchedHit ?? hitAt(p);
        if (hit is LaneBlankHit) {
          if (_checkLaneDoubleClick(
            ws,
            viewport,
            hit.layer.id,
            hit.property,
            p,
          )) {
            return;
          }
          // Clicking empty space in a property lane clears key/stretch picks while keeping the layer selected.
          ws.clearKeys();
          return;
        }
      }
      ws.setTimeSelection(null, null);
      ws.select(null);
      return;
    }

    if (!projectOpen(ws)) return;
    switch (latchedHit ?? hitAt(p)) {
      case LaneStretchHit(:final layer, :final property) ||
          LaneBlankHit(:final layer, :final property):
        _checkLaneDoubleClick(ws, viewport, layer.id, property, p);
      default:
        break;
    }
  }

  /// Resolves a completed marquee box into keyframes, stretches, or layers (or forwards jittered clicks to tapUp).
  void commitBoxSelection(
    WorkspaceController ws,
    TimelineViewport viewport,
    TimelineRows rows,
    (Offset, Offset) box,
    TrackHit Function(Offset p) hitAt,
  ) {
    final v = viewport.view, r = Rect.fromPoints(box.$1, box.$2);
    // Mouse pan slop is 1 px, so a 1–3 px jittered click cancels onTapUp and lands here:
    // forward to tapUp so lane stretch/key clicks are never dropped.
    if (r.width < 4 && r.height < 4) {
      tapUpHit(ws, viewport, box.$1, null, hitAt);
      return;
    }
    final fps = ws.composition.frameRate;
    final keys = <SelectedKeyframe>[],
        stretches = <StretchPicked>[],
        things = <int>[];
    final seenKeys = <SelectedKeyframe>{},
        seenStretches = <StretchPicked>{},
        seenLayers = <int>{};
    for (var i = 0; i < rows.order.length; i++) {
      final entry = rows.order[i];
      final l = ws.layers[entry.layer],
          top = i * TimelineMetrics.row - viewport.verticalScroll;
      if (top + TimelineMetrics.row < r.top ||
          top > r.bottom ||
          RowFlags(ws).isEffectivelyLocked(l.id)) {
        continue;
      }
      if (entry.value case final prop?) {
        if (prop.isEmpty) continue;
        final lane = l.lanes.where((a) => a.name == prop).firstOrNull;
        if (lane == null) continue;
        final frames = [for (final sec in lane.at) (sec * fps).round()];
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

  bool _checkLaneDoubleClick(
    WorkspaceController ws,
    TimelineViewport viewport,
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
    final f = viewport.view.frameAt(p.dx);
    ws.after(
      timeline_service.addKeyframe(
        ws,
        layerId,
        property,
        math.max(0, f.round()) / ws.composition.frameRate,
      ),
    );
    return true;
  }
}
