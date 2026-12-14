// The engine's side of moving, removing and copying keyframes on the timeline. Each is one undo step.
import 'dart:math' as math;

import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_watch.dart';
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
  String? property,
  List<({String name, double at, double value, String easing})> props,
});

/// Single source of truth for resolving composition FPS from [fps], document `frame_rate`, or engine `rate`.
int frameRateOf(Motolii m, int? fps) {
  if (fps != null && fps > 0) return fps;
  final docFps = (m.value(0, 'frame_rate', 0) ?? 0).round();
  if (docFps > 0) return docFps;
  return m.rate > 0 ? m.rate : CompositionSettings.defaultFrameRate;
}

double? _nearestKeyTime(
  Motolii m,
  int layer,
  String prop,
  double at,
  double halfFrame,
) {
  double? exactAt;
  var bestDist = halfFrame * 1.0002;
  for (final s in m.keyTimes(layer, prop)) {
    final d = (s - at).abs();
    if (d <= bestDist && (exactAt == null || d < bestDist)) {
      bestDist = d;
      exactAt = s;
    }
  }
  return exactAt;
}

/// Snapshots which properties each selected keyframe carries, their exact stored
/// timestamps, values and easings. Called once at drag start.
/// Each key's own `property` scopes it to that lane; [property] acts as a fallback override.
List<SlideEntry> cacheSlide(
  Motolii m,
  Iterable<SelectedKeyframe> keys, {
  String? property,
  int? fps,
}) {
  final out = <SlideEntry>[];
  final frameRate = frameRateOf(m, fps);
  final halfFrame = 0.5 / frameRate;
  for (final k in keys) {
    final t = k.layer;
    final at = k.frame / frameRate;
    final scoped = k.property ?? property;
    final props = <({String name, double at, double value, String easing})>[];
    final names = scoped != null ? [scoped] : m.moving(t);
    for (final n in names) {
      final exactAt = _nearestKeyTime(m, t, n, at, halfFrame);
      if (exactAt == null) continue;
      props.add((
        name: n,
        at: exactAt,
        value: m.value(t, n, exactAt) ?? 0,
        easing: m.easingOf(t, n, exactAt),
      ));
    }
    if (props.isNotEmpty) {
      out.add((layer: t, frame: k.frame, property: scoped, props: props));
    }
  }
  return out;
}

/// Time-reverses a Bezier easing (`Bezier x1 y1 x2 y2` -> `Bezier (1-x2) (1-y2) (1-x1) (1-y1)`),
/// preserving any optional leading transition operator prefix.
String reverseEasingCurve(String easing) {
  final trimmed = easing.trim();
  if (trimmed.isEmpty) return easing;
  final parts = trimmed.split(RegExp(r'\s+'));
  final bezIdx = parts.indexOf('Bezier');
  if (bezIdx < 0 || bezIdx + 4 >= parts.length) return easing;
  final x1 = double.tryParse(parts[bezIdx + 1]);
  final y1 = double.tryParse(parts[bezIdx + 2]);
  final x2 = double.tryParse(parts[bezIdx + 3]);
  final y2 = double.tryParse(parts[bezIdx + 4]);
  if (x1 == null || y1 == null || x2 == null || y2 == null) return easing;
  String fmt(double v) {
    final r = (v * 10000).round() / 10000;
    return r == r.roundToDouble() ? '${r.round()}' : '$r';
  }

  final out = List<String>.of(parts);
  out[bezIdx + 1] = fmt(1.0 - x2);
  out[bezIdx + 2] = fmt(1.0 - y2);
  out[bezIdx + 3] = fmt(1.0 - x1);
  out[bezIdx + 4] = fmt(1.0 - y1);
  return out.join(' ');
}

/// Packs a list of (from, to) moves into the tab-delimited format that the
/// engine's "slide_keys" call reads, and sends it in one FFI call.
/// When [useExactFrom] is true, each prop sends its exact stored timestamp [p.at].
/// When a property's moved keyframes invert their chronological order (e.g. stretch
/// dragged across its anchor), segment easings shift onto the new start keys and
/// Bezier curves mirror symmetrically.
Iterable<int> _slideKeysPacked(
  Motolii m,
  List<SlideEntry> cache,
  List<double> fromTimes,
  List<double> toTimes, {
  bool useExactFrom = false,
}) {
  final records =
      <
        ({
          int layer,
          String name,
          double from,
          double to,
          double value,
          String easing,
        })
      >[];
  var i = 0;
  for (final e in cache) {
    for (final p in e.props) {
      records.add((
        layer: e.layer,
        name: p.name,
        from: useExactFrom ? p.at : fromTimes[i],
        to: toTimes[i],
        value: p.value,
        easing: p.easing,
      ));
    }
    i++;
  }

  // Group records by (layer, prop) to detect reversed order and shift/mirror segment easings.
  final byProp = <(int, String), List<int>>{};
  for (var idx = 0; idx < records.length; idx++) {
    final r = records[idx];
    (byProp[(r.layer, r.name)] ??= <int>[]).add(idx);
  }
  final resolvedEasings = [for (final r in records) r.easing];
  for (final idxs in byProp.values) {
    if (idxs.length < 2) continue;
    final origOrder = List<int>.of(idxs)
      ..sort((a, b) => records[a].from.compareTo(records[b].from));
    var reversed = true;
    for (var k = 0; k + 1 < origOrder.length; k++) {
      if (records[origOrder[k]].to <= records[origOrder[k + 1]].to) {
        reversed = false;
        break;
      }
    }
    if (!reversed) continue;
    // Original segment [k -> k+1] carried origOrder[k].easing; after reversal the
    // same segment starts at origOrder[k+1] and ends at origOrder[k].
    final lastOrigEasing = records[origOrder.last].easing;
    for (var k = 0; k + 1 < origOrder.length; k++) {
      resolvedEasings[origOrder[k + 1]] = reverseEasingCurve(
        records[origOrder[k]].easing,
      );
    }
    resolvedEasings[origOrder.first] = lastOrigEasing;
  }

  final buf = StringBuffer();
  final touchedLayers = <int>{};
  for (var idx = 0; idx < records.length; idx++) {
    final r = records[idx];
    final ease = resolvedEasings[idx];
    if ((r.to - r.from).abs() < 1e-9 && ease == r.easing) continue;
    buf.write('${r.layer}\t${r.name}\t${r.from}\t${r.to}\t${r.value}');
    if (ease.isNotEmpty) buf.write('\t$ease');
    buf.writeln();
    touchedLayers.add(r.layer);
  }
  if (touchedLayers.isEmpty) return const [];
  m.later('slide_keys', word: buf.toString());
  return touchedLayers;
}

/// Commits all cached keyframes in one `slide_keys` batch from their original frames to [targetFrameOf].
/// Avoids intermediate SQLite writes during drag and prevents cumulative drift on stretch drags.
Iterable<int> commitCachedKeyMoves(
  Motolii m,
  List<SlideEntry> cache,
  int Function(int layer, int origFrame, String? property) targetFrameOf, {
  int? fps,
}) {
  final frameRate = frameRateOf(m, fps);
  final fromTimes = <double>[];
  final toTimes = <double>[];
  var anyMoved = false;
  for (final e in cache) {
    final target = targetFrameOf(e.layer, e.frame, e.property);
    if (target != e.frame) anyMoved = true;
    fromTimes.add(math.max(0, e.frame) / frameRate);
    toTimes.add(math.max(0, target) / frameRate);
  }
  if (!anyMoved) return const [];
  // Pass all cached entries (including an unmoved stretch anchor) so segment
  // easings shift and mirror cleanly when keys reverse across the anchor.
  return _slideKeysPacked(m, cache, fromTimes, toTimes, useExactFrom: true);
}

/// The writes that slide [keys] by [by] frames, for [WorkspaceController.live] to apply at each step of a drag.
LiveWrites slideWritesOf(Iterable<SelectedKeyframe> keys, int by, {int? fps}) =>
    (m) => slideWrites(m, keys, by, fps: fps);

/// Writes the move of [slideWritesOf] and returns the layers it changed.
/// Uses the engine's slide_keys batch call: one FFI crossing for all entries.
Iterable<int> slideWrites(
  Motolii m,
  Iterable<SelectedKeyframe> keys,
  int by, {
  int? fps,
}) {
  if (by == 0 || keys.isEmpty) return const [];
  final list = keys.toList();
  final minFrame = list.map((k) => k.frame).reduce(math.min);
  final clampedBy = math.max(by, -minFrame);
  if (clampedBy == 0) return const [];
  final buf = StringBuffer();
  final layers = <int>{};
  final frameRate = frameRateOf(m, fps);
  final halfFrame = 0.5 / frameRate;
  for (final k in list) {
    final t = k.layer;
    final at = k.frame / frameRate;
    final to = math.max(0, k.frame + clampedBy) / frameRate;
    final names = k.property != null ? [k.property!] : m.moving(t);
    for (final n in names) {
      final exactAt = _nearestKeyTime(m, t, n, at, halfFrame);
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

/// Duplicates [cache] keyframes to the frames given by [targetFrameOf] without removing
/// the original keyframes (Option+drag keyframe duplicate), in one FFI call.
Iterable<int> duplicateCachedKeyMoves(
  Motolii m,
  List<SlideEntry> cache,
  int Function(int layer, int frame, String? property) targetFrameOf, {
  int? fps,
}) {
  final buf = StringBuffer();
  final layers = <int>{};
  final frameRate = frameRateOf(m, fps);
  for (final e in cache) {
    final targetFrame = targetFrameOf(e.layer, e.frame, e.property);
    if (targetFrame == e.frame) continue;
    final to = math.max(0, targetFrame) / frameRate;
    for (final p in e.props) {
      buf.writeln(
        '${e.layer}\t${p.name}\t$to\t${p.value}\t${p.easing}\t${e.layer}:${p.at}',
      );
    }
    layers.add(e.layer);
  }
  if (layers.isEmpty) return const [];
  m.later('paste_keys', word: buf.toString());
  return layers;
}

/// Queues the removal of the keyframes [keys], and of the other properties'
/// keyframes at the same times, in one FFI call. The undo step is begun and
/// ended by the caller (see [groupBegin] and [groupEnd]).
void unkeyAtKeyframes(WorkspaceController ws, Iterable<SelectedKeyframe> keys) {
  final m = ws.inside;
  if (m == null) return;
  final buf = StringBuffer();
  final fps = ws.composition.frameRate;
  final halfFrame = 0.5 / fps;
  for (final k in keys) {
    final t = k.layer;
    final at = k.frame / fps;
    final names = k.property != null ? [k.property!] : m.moving(t);
    for (final n in names) {
      final exactAt = _nearestKeyTime(m, t, n, at, halfFrame);
      if (exactAt != null) {
        buf.writeln('$t\t$n\t$exactAt');
      }
    }
  }
  if (buf.isNotEmpty) m.later('unkey_batch', word: buf.toString());
}

typedef CopiedKeyframe = ({
  int layer,
  String name,
  int after,
  double value,
  String easing,
  double exactAt,
  String? word,
});

String _escapeTabWord(String s) => s
    .replaceAll('\\', '\\\\')
    .replaceAll('\t', '\\t')
    .replaceAll('\n', '\\n')
    .replaceAll('\r', '\\r');

/// The keyframes [keys] as a copy, preserving each key's source layer, timestamp,
/// and word value (so multi-layer copies and Cut->Paste word keyframes stay lossless).
List<CopiedKeyframe> keyframeCopies(
  WorkspaceController ws,
  Iterable<SelectedKeyframe> keys,
) {
  final m = ws.inside;
  if (m == null || keys.isEmpty) return const [];
  final fps = ws.composition.frameRate;
  final halfFrame = 0.5 / fps;
  final first = keys.map((k) => k.frame).reduce((a, b) => a < b ? a : b);
  final out = <CopiedKeyframe>[];
  for (final k in keys) {
    final at = k.frame / fps;
    final names = k.property != null ? [k.property!] : m.moving(k.layer);
    for (final n in names) {
      final exactAt = _nearestKeyTime(m, k.layer, n, at, halfFrame);
      if (exactAt == null) continue;
      final numVal = m.value(k.layer, n, exactAt);
      out.add((
        layer: k.layer,
        name: n,
        after: k.frame - first,
        value: numVal ?? 0,
        easing: m.easingOf(k.layer, n, exactAt),
        exactAt: exactAt,
        word: numVal == null ? m.wordAt(k.layer, n, exactAt) : null,
      ));
    }
  }
  return out;
}

/// Queues [copies] at the playhead in one FFI call.
/// Single-layer copies target [t]; multi-layer copies restore onto their original layers.
int pasteKeyframeCopies(
  WorkspaceController ws,
  int t,
  List<CopiedKeyframe> copies,
) {
  final m = ws.inside;
  if (m == null) return 0;
  final multiLayer = {for (final c in copies) c.layer}.length > 1;
  groupBegin(ws);
  final buf = StringBuffer();
  final fps = ws.composition.frameRate;
  for (final c in copies) {
    final targetLayer = multiLayer ? c.layer : t;
    final at = (ws.frame + c.after) / fps;
    final payload = c.word != null ? _escapeTabWord(c.word!) : '${c.value}';
    buf.writeln(
      '$targetLayer\t${c.name}\t$at\t$payload\t${c.easing}\t${c.layer}:${c.exactAt}',
    );
  }
  if (buf.isNotEmpty) m.later('paste_keys', word: buf.toString());
  return groupEnd(ws);
}
