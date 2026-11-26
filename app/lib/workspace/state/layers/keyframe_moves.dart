// The engine's side of moving, removing and copying keyframes on the timeline. Each is one undo step.
import 'dart:math' as math;

import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd;
import 'package:motolii/workspace/state/live_edit.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Keyframe data cached at drag start so each step only issues writes.
/// Each prop keeps its exact stored timestamp [at] so unkey never misses due to frame rounding.
typedef SlideEntry = ({
  int layer,
  int frame,
  List<({String name, double at, double value, String easing})> props,
});

/// Snapshots which properties each selected keyframe carries, their exact stored
/// timestamps, values and easings. Called once at drag start.
/// With [property], only that property is cached (lane stretch drag).
List<SlideEntry> cacheSlide(
  Motolii m,
  Iterable<SelectedKeyframe> keys, {
  String? property,
}) {
  final out = <SlideEntry>[];
  final halfFrame = 0.5 / WorkspaceController.fps;
  for (final k in keys) {
    final t = k.layer;
    final at = k.frame / WorkspaceController.fps;
    final props = <({String name, double at, double value, String easing})>[];
    final names = property != null ? [property] : m.moving(t);
    for (final n in names) {
      double? exactAt;
      var bestDist = halfFrame;
      for (final s in m.keyTimes(t, n)) {
        final d = (s - at).abs();
        if (d < bestDist) {
          bestDist = d;
          exactAt = s;
        }
      }
      if (exactAt == null) continue;
      props.add((
        name: n,
        at: exactAt,
        value: m.value(t, n, exactAt) ?? 0,
        easing: m.easingOf(t, n, exactAt),
      ));
    }
    if (props.isNotEmpty) out.add((layer: t, frame: k.frame, props: props));
  }
  return out;
}

/// Packs a list of (from, to) moves into the tab-delimited format that the
/// engine's "slide_keys" call reads, and sends it in one FFI call.
/// When [useExactFrom] is true, each prop sends its exact stored timestamp [p.at].
Iterable<int> _slideKeysPacked(
  Motolii m,
  List<SlideEntry> cache,
  List<double> fromTimes,
  List<double> toTimes, {
  bool useExactFrom = false,
}) {
  final buf = StringBuffer();
  var i = 0;
  for (final e in cache) {
    for (final p in e.props) {
      final from = useExactFrom ? p.at : fromTimes[i];
      buf.write('${e.layer}\t${p.name}\t$from\t${toTimes[i]}\t${p.value}');
      if (p.easing.isNotEmpty) buf.write('\t${p.easing}');
      buf.writeln();
    }
    i++;
  }
  m.later('slide_keys', word: buf.toString());
  return {for (final e in cache) e.layer};
}

/// Writes the cached keyframes at their new positions. [slid] is how far they
/// have been moved so far; [by] is the new total offset from their original
/// positions. Returns the layers that changed.
Iterable<int> cachedSlideWrites(
  Motolii m,
  List<SlideEntry> cache,
  int slid,
  int by,
) {
  if (by == slid) return const [];
  final fps = WorkspaceController.fps;
  return _slideKeysPacked(
    m,
    cache,
    [for (final e in cache) math.max(0, e.frame + slid) / fps],
    [for (final e in cache) math.max(0, e.frame + by) / fps],
  );
}

/// Writes a staggered slide: each keyframe's offset is spread proportionally to
/// its position among the selected set. The first keyframe moves least, the last
/// moves [by] frames. [slid] is a per-entry list of how far each has been moved
/// so far (null on first call, in which case all zeros are assumed).
Iterable<int> staggerSlideWrites(
  Motolii m,
  List<SlideEntry> cache,
  List<int>? slid,
  int by,
) {
  if (cache.length < 2) {
    return cachedSlideWrites(m, cache, slid?.firstOrNull ?? 0, by);
  }
  final fps = WorkspaceController.fps;
  final n = cache.length - 1;
  return _slideKeysPacked(
    m,
    cache,
    [
      for (var i = 0; i < cache.length; i++)
        math.max(0, cache[i].frame + (slid?[i] ?? 0)) / fps,
    ],
    [
      for (var i = 0; i < cache.length; i++)
        math.max(0, cache[i].frame + (by * i / n).round()) / fps,
    ],
  );
}

/// Writes a stretch (proportional scale) of cached keyframes about [anchor].
/// [scale] is the ratio newSpan / originalSpan. [slid] is how far a uniform
/// slide has moved the keyframes so far (0 when only stretching).
Iterable<int> stretchSlideWrites(
  Motolii m,
  List<SlideEntry> cache,
  int anchor,
  double scale,
  int slid,
) {
  final fps = WorkspaceController.fps;
  return _slideKeysPacked(
    m,
    cache,
    [for (final e in cache) math.max(0, e.frame + slid) / fps],
    [
      for (final e in cache)
        math.max(0, anchor + ((e.frame - anchor) * scale).round()) / fps,
    ],
  );
}

/// Commits all cached keyframes in one `slide_keys` batch from their original frames to [targetFrameOf].
/// Avoids intermediate SQLite writes during drag and prevents cumulative drift on stretch drags.
Iterable<int> commitCachedKeyMoves(
  Motolii m,
  List<SlideEntry> cache,
  int Function(int layer, int origFrame) targetFrameOf,
) {
  final fps = WorkspaceController.fps;
  final fromTimes = <double>[];
  final toTimes = <double>[];
  final moved = <SlideEntry>[];
  for (final e in cache) {
    final target = targetFrameOf(e.layer, e.frame);
    if (target == e.frame) continue;
    moved.add(e);
    fromTimes.add(math.max(0, e.frame) / fps);
    toTimes.add(math.max(0, target) / fps);
  }
  if (moved.isEmpty) return const [];
  return _slideKeysPacked(m, moved, fromTimes, toTimes, useExactFrom: true);
}

/// The writes that slide [keys] by [by] frames, for [WorkspaceController.live] to apply at each step of a drag.
LiveWrites slideWritesOf(Iterable<SelectedKeyframe> keys, int by) =>
    (m) => slideWrites(m, keys, by);

/// Writes the move of [slideWritesOf] and returns the layers it changed.
/// Uses the engine's slide_keys batch call: one FFI crossing for all entries.
Iterable<int> slideWrites(Motolii m, Iterable<SelectedKeyframe> keys, int by) {
  if (by == 0) return const [];
  final buf = StringBuffer();
  final layers = <int>{};
  final fps = WorkspaceController.fps;
  final halfFrame = 0.5 / fps;
  for (final k in keys) {
    final t = k.layer;
    final at = k.frame / fps;
    final to = math.max(0, k.frame + by) / fps;
    for (final n in m.moving(t)) {
      double? exactAt;
      var bestDist = halfFrame;
      for (final s in m.keyTimes(t, n)) {
        final d = (s - at).abs();
        if (d < bestDist) {
          bestDist = d;
          exactAt = s;
        }
      }
      if (exactAt == null) continue;
      buf.write('$t\t$n\t$exactAt\t$to\t${m.value(t, n, exactAt) ?? 0}');
      final way = m.easingOf(t, n, exactAt);
      if (way.isNotEmpty) buf.write('\t$way');
      buf.writeln();
      layers.add(t);
    }
  }
  if (layers.isEmpty) return const [];
  m.later('slide_keys', word: buf.toString());
  return layers;
}

/// Queues the removal of the keyframes [keys], and of the other properties'
/// keyframes at the same times, in one FFI call. The undo step is begun and
/// ended by the caller (see [groupBegin] and [groupEnd]).
/// Removes the keyframes at both ends of each stretch, for that property only.
void unkeyStretches(WorkspaceController ws, Iterable<StretchPicked> stretches) {
  final m = ws.inside!;
  final buf = StringBuffer();
  final fps = WorkspaceController.fps;
  for (final s in stretches) {
    buf.writeln('${s.layer}\t${s.name}\t${s.from / fps}');
    buf.writeln('${s.layer}\t${s.name}\t${s.to / fps}');
  }
  if (buf.isNotEmpty) m.later('unkey_batch', word: buf.toString());
}

void unkeyAtKeyframes(WorkspaceController ws, Iterable<SelectedKeyframe> keys) {
  final m = ws.inside!;
  final buf = StringBuffer();
  final fps = WorkspaceController.fps;
  for (final k in keys) {
    final t = k.layer;
    final at = k.frame / fps;
    for (final n in m.moving(t)) {
      if (m.keyTimes(t, n).any((s) => (s - at).abs() < .5 / fps)) {
        buf.writeln('$t\t$n\t$at');
      }
    }
  }
  if (buf.isNotEmpty) m.later('unkey_batch', word: buf.toString());
}

/// The keyframes [keys] as a copy: property, frames after the first one, value, easing.
List<(String, int, double, String)> keyframeCopies(
  WorkspaceController ws,
  Iterable<SelectedKeyframe> keys,
) {
  final m = ws.inside!;
  final first = keys.map((k) => k.frame).reduce((a, b) => a < b ? a : b);
  return [
    for (final k in keys)
      for (final n in m.moving(k.layer))
        if (m
            .keyTimes(k.layer, n)
            .any(
              (s) =>
                  (s - k.frame / WorkspaceController.fps).abs() <
                  .5 / WorkspaceController.fps,
            ))
          (
            n,
            k.frame - first,
            m.value(k.layer, n, k.frame / WorkspaceController.fps) ?? 0,
            m.easingOf(k.layer, n, k.frame / WorkspaceController.fps),
          ),
  ];
}

/// Queues [copies] on layer [t], the first at the playhead, in one FFI call.
/// Returns the ticket that closes the undo step.
int pasteKeyframeCopies(
  WorkspaceController ws,
  int t,
  List<(String, int, double, String)> copies,
) {
  final m = ws.inside!;
  groupBegin(ws);
  final buf = StringBuffer();
  final fps = WorkspaceController.fps;
  for (final (n, after, v, way) in copies) {
    final at = (ws.frame + after) / fps;
    buf.write('$t\t$n\t$at\t$v');
    if (way.isNotEmpty) buf.write('\t$way');
    buf.writeln();
  }
  if (buf.isNotEmpty) m.later('paste_keys', word: buf.toString());
  return groupEnd(ws);
}
