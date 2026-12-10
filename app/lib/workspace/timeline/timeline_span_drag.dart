// Pure time-range drag engine for timeline bars, group/multi-selection blocks, and keyframes.
// Keeps horizontal drag math (clamping, snapping, range preview, keyframe slide/stagger/stretch)
// completely decoupled from Flutter widgets and engine FFI so dragging runs at 120 fps with zero rebuilds.
import 'dart:math' as math;

import 'package:motolii/workspace/state/timeline/timeline_grid.dart';

/// Which horizontal drag operation is active on the timeline.
enum SpanDragKind { none, bar, head, tail, slip, keySlide, keyStretch }

/// A keyframe coordinate `(layer, frame, property)` targeted by a keyframe drag.
typedef SpanKey = ({int layer, int frame, String? property});

/// Immutable snapshot of a contiguous time-range block (lead layer + multi-selected peers + descendants).
class SpanBlock {
  const SpanBlock({
    required this.leadId,
    required this.leadIn,
    required this.leadOut,
    required this.memberIds,
    required this.minIn,
    required this.maxOut,
    this.sourceBounds,
    this.childSpans = const {},
    this.peerSpans = const {},
    this.peerSourceBounds = const {},
  });

  final int leadId;
  final int leadIn;
  final int leadOut;

  /// All layers moving as one time block (includes [leadId], multi-selected layers, and descendants).
  final Set<int> memberIds;

  /// Earliest in-frame across [memberIds] at drag start (clamps left travel so no member goes < 0).
  final int minIn;

  /// Latest out-frame across [memberIds] at drag start (provides group right-edge snap).
  final int maxOut;

  /// Optional media source `(minIn, maxOut)` for the lead layer when trimming or slipping video/audio.
  final (int, int)? sourceBounds;

  /// Original `(inF, outF)` of unlocked descendants when trimming a group edge (for Option+drag bulk trim).
  final Map<int, ({int inF, int outF})> childSpans;

  /// Original `(inF, outF)` of other multi-selected unlocked bars trimmed simultaneously with [leadId].
  final Map<int, ({int inF, int outF})> peerSpans;

  /// Optional media source `(minIn, maxOut)` per peer layer so multi-bar trims clamp each video to its own source.
  final Map<int, (int, int)> peerSourceBounds;

  bool get isMulti => memberIds.length > 1;
}

/// Pure stateful calculator for horizontal timeline drags.
class TimelineSpanDrag {
  SpanDragKind _kind = SpanDragKind.none;
  SpanBlock? _block;
  double _grabFrame = 0;
  int _delta = 0;
  int? _lastDelta;
  bool _moved = false;
  bool _trimChildren = false;
  ({int id, bool isHead})? _limitEdge;
  SnapTarget? _snappedAt;

  // Keyframe slide / stagger / stretch state.
  List<SpanKey> _keys = const [];
  Map<SpanKey, int> _keyTargets = const {};
  double _keyGrab = 0;
  int _keySnapAnchor = 0;
  bool _stagger = false;
  int _stretchAnchor = 0;
  int _stretchFrom = 0;
  int _stretchTo = 0;
  int _stretchEdge = 0;

  SpanDragKind get kind => _kind;
  bool get active => _kind != SpanDragKind.none;
  bool get moved {
    if (!_moved) return false;
    return switch (_kind) {
      SpanDragKind.bar ||
      SpanDragKind.head ||
      SpanDragKind.tail ||
      SpanDragKind.slip => _delta != 0,
      SpanDragKind.keySlide || SpanDragKind.keyStretch =>
        _keyTargets.entries.any((e) => e.value != e.key.frame),
      SpanDragKind.none => false,
    };
  }

  SpanBlock? get block => _block;
  int get delta => _delta;
  ({int id, bool isHead})? get limitEdge => _limitEdge;
  SnapTarget? get snappedAt => _snappedAt;
  bool get stagger => _stagger;

  /// True while an Option+drag bulk trim of a group's descendants is active.
  bool get isTrimmingChildren =>
      _trimChildren &&
      (_kind == SpanDragKind.head || _kind == SpanDragKind.tail) &&
      (_block?.childSpans.isNotEmpty ?? false);

  /// Active stretch handle endpoints `(lo, hi)` while stretching, or null when idle.
  (int, int)? get liveStretchHandles {
    if (_kind != SpanDragKind.keyStretch) return null;
    final lo = math.min(_stretchAnchor, _stretchEdge);
    final hi = math.max(_stretchAnchor, _stretchEdge);
    return lo < hi ? (lo, hi) : null;
  }

  /// Begins a bar move, head/tail trim, or slip drag for [block].
  void beginBar({
    required SpanDragKind kind,
    required SpanBlock block,
    required double grabFrame,
  }) {
    assert(
      kind == SpanDragKind.bar ||
          kind == SpanDragKind.head ||
          kind == SpanDragKind.tail ||
          kind == SpanDragKind.slip,
    );
    clear();
    _kind = kind;
    _block = block;
    _grabFrame = grabFrame;
  }

  /// Updates an active bar/trim/slip drag to pointer [frameAtPointer].
  /// Returns true only when the quantized delta, snap guide, bulk-trim mode, or media-limit state changed.
  bool updateBar(
    double frameAtPointer, {
    ({int by, SnapTarget? caught})? Function(int by, List<int> ends)? snap,
    bool trimChildren = false,
  }) {
    final b = _block;
    if (b == null) return false;
    var by = (frameAtPointer - _grabFrame).round();

    if (_kind == SpanDragKind.slip) {
      final whole = b.sourceBounds;
      if (whole != null) {
        by = by.clamp(
          math.min(0, b.leadOut - whole.$2),
          math.max(0, b.leadIn - whole.$1),
        );
      }
      if (by == _lastDelta) return false;
      _lastDelta = by;
      _delta = by;
      _moved = true;
      return true;
    }

    final ends = <int>[
      if (_kind != SpanDragKind.tail) b.leadIn,
      if (_kind != SpanDragKind.head) b.leadOut,
      if (_kind == SpanDragKind.bar && b.minIn != b.leadIn) b.minIn,
      if (_kind == SpanDragKind.bar && b.maxOut != b.leadOut) b.maxOut,
    ];
    final snapped = snap?.call(by, ends);
    final nextSnap = snapped?.caught;
    if (snapped != null) by = snapped.by;

    if (_kind == SpanDragKind.bar) {
      by = math.max(by, -b.minIn);
    } else if (_kind == SpanDragKind.tail) {
      by = math.max(by, b.leadIn + 1 - b.leadOut);
    } else if (_kind == SpanDragKind.head) {
      by = math.min(by, b.leadOut - 1 - b.leadIn);
      by = math.max(by, -b.leadIn);
    }

    ({int id, bool isHead})? nextLimit;
    if (b.sourceBounds case final whole?) {
      if (_kind == SpanDragKind.head && b.leadIn + by < whole.$1) {
        by = whole.$1 - b.leadIn;
        nextLimit = (id: b.leadId, isHead: true);
      } else if (_kind == SpanDragKind.tail && b.leadOut + by > whole.$2) {
        by = whole.$2 - b.leadOut;
        nextLimit = (id: b.leadId, isHead: false);
      }
    }

    final bulk = trimChildren && b.childSpans.isNotEmpty;
    if (by == _lastDelta &&
        bulk == _trimChildren &&
        nextLimit == _limitEdge &&
        nextSnap == _snappedAt) {
      return false;
    }
    _lastDelta = by;
    _delta = by;
    _trimChildren = bulk;
    _limitEdge = nextLimit;
    _snappedAt = nextSnap;
    _moved = true;
    return true;
  }

  /// Begins a keyframe slide (or Control+Alt stagger) drag for [keys].
  /// [grabFrame] keeps continuous pointer precision so initial pickup never jumps by ±1 frame,
  /// while [snapAnchorFrame] anchors magnetic snap checks to the grabbed keyframe's exact frame.
  void beginKeySlide({
    required List<SpanKey> keys,
    required num grabFrame,
    int? snapAnchorFrame,
  }) {
    clear();
    _kind = SpanDragKind.keySlide;
    _keys = List<SpanKey>.of(keys)..sort((a, b) => a.frame.compareTo(b.frame));
    _keyGrab = grabFrame.toDouble();
    _keySnapAnchor = snapAnchorFrame ?? grabFrame.round();
    _lastDelta = 0;
    _keyTargets = {for (final k in _keys) k: k.frame};
  }

  /// Updates an active keyframe slide/stagger drag to [frameAtPointer].
  /// Returns true only when mapped target frames or snap indicator changed.
  bool updateKeySlide(
    double frameAtPointer, {
    required bool stagger,
    ({int by, SnapTarget? caught})? Function(int by, List<int> ends)? snap,
  }) {
    if (_kind != SpanDragKind.keySlide) return false;
    var by = (frameAtPointer - _keyGrab).round();
    final snapped = snap?.call(by, [_keySnapAnchor]);
    final nextSnap = snapped?.caught;
    if (snapped != null) by = snapped.by;

    if (by == _lastDelta && stagger == _stagger && nextSnap == _snappedAt) {
      return false;
    }

    // Clamp as a group so multi-selected keyframes preserve their relative spacing at frame 0.
    var clampedBy = by;
    if (_keys.isNotEmpty) {
      if (!stagger || _keys.length < 2) {
        clampedBy = math.max(by, -_keys.first.frame);
      } else if (by < 0) {
        final n = _keys.length - 1;
        var minBy = by;
        for (var i = 1; i < _keys.length; i++) {
          final floorBy = -((_keys[i].frame * n) / i).floor();
          if (floorBy > minBy) minBy = floorBy;
        }
        clampedBy = math.max(by, minBy);
      }
    }
    if (clampedBy == _lastDelta &&
        stagger == _stagger &&
        nextSnap == _snappedAt) {
      return false;
    }
    _lastDelta = clampedBy;
    _delta = clampedBy;
    _stagger = stagger;
    _snappedAt = nextSnap;
    _moved = true;

    final next = <SpanKey, int>{};
    if (stagger && _keys.length >= 2) {
      final n = _keys.length - 1;
      for (var i = 0; i < _keys.length; i++) {
        final k = _keys[i];
        next[k] = math.max(0, k.frame + (clampedBy * i / n).round());
      }
    } else {
      for (final k in _keys) {
        next[k] = math.max(0, k.frame + clampedBy);
      }
    }
    _keyTargets = next;
    return true;
  }

  /// Begins a proportional keyframe stretch about [anchorFrame].
  void beginKeyStretch({
    required List<SpanKey> keys,
    required int anchorFrame,
    required int fromFrame,
    required int toFrame,
  }) {
    clear();
    _kind = SpanDragKind.keyStretch;
    _keys = List<SpanKey>.of(keys);
    _stretchAnchor = anchorFrame;
    _stretchFrom = fromFrame;
    _stretchTo = toFrame;
    _stretchEdge = anchorFrame == fromFrame ? toFrame : fromFrame;
    _keyTargets = {for (final k in _keys) k: k.frame};
  }

  /// Updates an active keyframe stretch to [frameAtPointer].
  /// Always computes directly from original keyframe positions (no cumulative drift).
  /// Dragging past the anchor cleanly reverses keyframe order instead of bouncing back.
  bool updateKeyStretch(
    double frameAtPointer, {
    ({int by, SnapTarget? caught})? Function(int by, List<int> ends)? snap,
  }) {
    if (_kind != SpanDragKind.keyStretch) return false;
    final origEdge = _stretchAnchor == _stretchFrom ? _stretchTo : _stretchFrom;
    final origSignedSpan = origEdge - _stretchAnchor;
    if (origSignedSpan == 0) return false;
    var rawEdge = frameAtPointer.round();
    final snapped = snap?.call(rawEdge - origEdge, [origEdge]);
    final nextSnap = snapped?.caught;
    if (snapped != null) rawEdge = origEdge + snapped.by;
    var newEdge = math.max(0, rawEdge);
    if (newEdge == _stretchAnchor) {
      newEdge = math.max(0, _stretchAnchor + (origSignedSpan > 0 ? 1 : -1));
    }
    if (newEdge == _lastDelta && nextSnap == _snappedAt) return false;
    _lastDelta = newEdge;
    _stretchEdge = newEdge;
    _snappedAt = nextSnap;
    _moved = true;

    final scale = (newEdge - _stretchAnchor) / origSignedSpan;
    final next = <SpanKey, int>{};
    for (final k in _keys) {
      next[k] = math.max(
        0,
        _stretchAnchor + ((k.frame - _stretchAnchor) * scale).round(),
      );
    }
    _keyTargets = next;
    return true;
  }

  /// Authoritative absolute `(inF, outF)` for the lead layer during bar/trim drags.
  /// Shared by preview painting and engine updates so Dart and C++ never drift.
  ({int inF, int outF})? get targetLeadSpan {
    final b = _block;
    if (b == null) return null;
    return switch (_kind) {
      SpanDragKind.head => (inF: b.leadIn + _delta, outF: b.leadOut),
      SpanDragKind.tail => (inF: b.leadIn, outF: b.leadOut + _delta),
      SpanDragKind.bar => (inF: b.leadIn + _delta, outF: b.leadOut + _delta),
      _ => null,
    };
  }

  /// Target `(inF, outF)` for child [childId] during an active Option+drag group bulk trim, or null if unchanged.
  ({int inF, int outF})? childTrimSpan(int childId) {
    final b = _block;
    if (b == null || !isTrimmingChildren || _delta == 0) return null;
    final orig = b.childSpans[childId];
    if (orig == null) return null;
    if (_kind == SpanDragKind.tail) {
      final newOut = b.leadOut + _delta;
      if (_delta > 0) {
        // Extending: follow children flush with the group's tail edge (within 1 frame); leave earlier ends alone.
        if (orig.outF >= b.leadOut - 1) {
          return (inF: orig.inF, outF: math.max(orig.inF + 1, newOut));
        }
      } else if (orig.outF > newOut && orig.inF < newOut) {
        // Shrinking: clamp any child protruding past the new group tail.
        return (inF: orig.inF, outF: newOut);
      }
      return null;
    }
    if (_kind == SpanDragKind.head) {
      final newIn = b.leadIn + _delta;
      if (_delta < 0) {
        // Extending left: follow children flush with the group's head edge (within 1 frame).
        if (orig.inF <= b.leadIn + 1) {
          return (inF: math.min(orig.outF - 1, newIn), outF: orig.outF);
        }
      } else if (orig.inF < newIn && orig.outF > newIn) {
        // Shrinking right: trim any child starting before the new group head.
        return (inF: newIn, outF: orig.outF);
      }
    }
    return null;
  }

  /// All descendant layers modified by the current Option+drag group bulk trim.
  Map<int, ({int inF, int outF})> get targetChildSpans {
    final b = _block;
    if (b == null || !isTrimmingChildren || _delta == 0) return const {};
    return {for (final id in b.childSpans.keys) id: ?childTrimSpan(id)};
  }

  /// Target `(inF, outF)` for a multi-selected peer bar during simultaneous head/tail trim, or null.
  ({int inF, int outF})? peerTrimSpan(int peerId) {
    final b = _block;
    if (b == null || _delta == 0) return null;
    if (_kind != SpanDragKind.head && _kind != SpanDragKind.tail) return null;
    final orig = b.peerSpans[peerId];
    if (orig == null) return null;
    final bounds = b.peerSourceBounds[peerId];
    if (_kind == SpanDragKind.head) {
      final lo = bounds != null ? math.max(0, bounds.$1) : 0;
      final nextIn = (orig.inF + _delta).clamp(lo, orig.outF - 1);
      return nextIn == orig.inF ? null : (inF: nextIn, outF: orig.outF);
    }
    var nextOut = math.max(orig.inF + 1, orig.outF + _delta);
    if (bounds != null && nextOut > bounds.$2) {
      nextOut = math.max(orig.inF + 1, bounds.$2);
    }
    return nextOut == orig.outF ? null : (inF: orig.inF, outF: nextOut);
  }

  /// All multi-selected peer bars modified by the current simultaneous head/tail trim.
  Map<int, ({int inF, int outF})> get targetPeerSpans {
    final b = _block;
    if (b == null || _delta == 0 || b.peerSpans.isEmpty) return const {};
    return {for (final id in b.peerSpans.keys) id: ?peerTrimSpan(id)};
  }

  /// Live `(inF, outF)` preview for bar [id], or null if unaffected by the active drag.
  ({int inF, int outF})? previewBar(int? id, int inF, int outF) {
    final b = _block;
    if (b == null || id == null || _delta == 0) return null;
    if (_kind == SpanDragKind.bar && b.memberIds.contains(id)) {
      return (inF: inF + _delta, outF: outF + _delta);
    }
    if (id == b.leadId &&
        (_kind == SpanDragKind.head || _kind == SpanDragKind.tail)) {
      return targetLeadSpan;
    }
    if (b.peerSpans.containsKey(id)) {
      return peerTrimSpan(id);
    }
    if (isTrimmingChildren) {
      return childTrimSpan(id);
    }
    return null;
  }

  /// Live preview frame for a keyframe at `(layerId, origFrame)` (optionally scoped to [property]).
  /// Works identically for bar-block shifts, keyframe slides, stagger, and stretches.
  int previewKeyFrame(int? layerId, int origFrame, {String? property}) {
    if (layerId == null) return origFrame;
    if (_kind == SpanDragKind.bar) {
      final b = _block;
      if (b != null && b.memberIds.contains(layerId)) {
        return math.max(0, origFrame + _delta);
      }
      return origFrame;
    }
    if (_kind == SpanDragKind.keySlide || _kind == SpanDragKind.keyStretch) {
      if (property != null) {
        return _keyTargets[(
              layer: layerId,
              frame: origFrame,
              property: property,
            )] ??
            _keyTargets[(layer: layerId, frame: origFrame, property: null)] ??
            origFrame;
      }
      if (_keyTargets[(layer: layerId, frame: origFrame, property: null)]
          case final f?) {
        return f;
      }
      for (final e in _keyTargets.entries) {
        if (e.key.layer == layerId && e.key.frame == origFrame) {
          return e.value;
        }
      }
    }
    return origFrame;
  }

  /// Furthest right frame reached by the active drag, or null when idle.
  int? get liveMaxFrame {
    if (!active) return null;
    if (_kind == SpanDragKind.bar && _block != null) {
      return _block!.maxOut + _delta;
    }
    if (_kind == SpanDragKind.tail && _block != null) {
      return _block!.leadOut + _delta;
    }
    if ((_kind == SpanDragKind.head || _kind == SpanDragKind.slip) &&
        _block != null) {
      return _block!.maxOut;
    }
    if (_kind == SpanDragKind.keySlide || _kind == SpanDragKind.keyStretch) {
      var hi = 0;
      for (final f in _keyTargets.values) {
        if (f > hi) hi = f;
      }
      return hi;
    }
    return null;
  }

  /// Target frame for a dragged keyframe when committing to the engine on release.
  int targetFrameFor(int layer, int origFrame, [String? property]) =>
      _keyTargets[(layer: layer, frame: origFrame, property: property)] ??
      _keyTargets[(layer: layer, frame: origFrame, property: null)] ??
      origFrame;

  /// Clears all drag state back to idle.
  void clear() {
    _kind = SpanDragKind.none;
    _block = null;
    _grabFrame = 0;
    _delta = 0;
    _lastDelta = null;
    _moved = false;
    _trimChildren = false;
    _limitEdge = null;
    _snappedAt = null;
    _keys = const [];
    _keyTargets = const {};
    _keyGrab = 0;
    _keySnapAnchor = 0;
    _stagger = false;
    _stretchAnchor = 0;
    _stretchFrom = 0;
    _stretchTo = 0;
    _stretchEdge = 0;
  }
}
