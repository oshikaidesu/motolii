// Engine calls the timeline makes: switches, keys, markers, work area, tempo, drags and media reads.
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueNotifier;

import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/project/window_settings.dart';
import 'package:motolii/workspace/state/layers/keyframe_moves.dart'
    show
        SlideEntry,
        cacheSlide,
        commitCachedKeyMoves,
        duplicateCachedKeyMoves,
        frameRateOf;
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart'
    show drawnTime;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/live_edit.dart' show LiveEdit;
import 'package:motolii/workspace/state/workspace_controller.dart';

bool isLooping(WorkspaceController ws) =>
    ws.inside?.looping ?? ws.playhead.looping.value;

/// Applies the persisted `PlaybackLoop` setting once when a workspace attaches.
void syncLoopPreference(WorkspaceController ws) {
  final m = ws.inside;
  final saved = WindowFile.get('PlaybackLoop');
  final on = saved != null ? saved == 'true' : (m?.looping ?? true);
  if (m != null) m.looping = on;
  ws.playhead.looping.value = on;
}

void setLooping(WorkspaceController ws, bool on) {
  final m = ws.inside;
  if (m != null && m.looping != on) {
    m.looping = on;
  }
  if (ws.playhead.looping.value != on) {
    ws.playhead.looping.value = on;
  }
  WindowFile.set('PlaybackLoop', '$on');
}

void toggleLooping(WorkspaceController ws) => setLooping(ws, !isLooping(ws));

/// Timeline magnetic grid/frame snap toggle (default OFF; hold ⌘ while dragging
/// to snap temporarily, or toggle this button ON).
final ValueNotifier<bool> timelineSnapNotifier = ValueNotifier<bool>(
  (WindowFile.get('SnapTimeline') ?? 'false') == 'true',
);

bool isTimelineSnapOn() => timelineSnapNotifier.value;

void syncTimelineSnapPreference() {
  final on = (WindowFile.get('SnapTimeline') ?? 'false') == 'true';
  if (timelineSnapNotifier.value != on) timelineSnapNotifier.value = on;
}

void setTimelineSnap(bool on) {
  if (timelineSnapNotifier.value != on) timelineSnapNotifier.value = on;
  WindowFile.set('SnapTimeline', '$on');
}

void toggleTimelineSnap() => setTimelineSnap(!isTimelineSnapOn());

/// True when the independent LoopRange differs from the default [0, auto-end].
bool isWorkClamped(WorkspaceController ws) {
  final fps = ws.composition.frameRate;
  final total = ws.composition.duration / fps;
  if (total <= 0) return false;
  final (wFrom, wTo) = ws.work;
  final eps = 0.5 / fps;
  return wTo > wFrom + eps && (wFrom > eps || (wTo - total).abs() > eps);
}

/// Clamps the work area to [target] (or selected layers) and enables looping;
/// calling again on the same range (or with nothing selected while clamped) resets to auto-end.
bool toggleWorkClamp(WorkspaceController ws, {Layer? target}) {
  if (ws.inside == null) return false;
  final fps = ws.composition.frameRate;
  final eps = 0.5 / fps;
  final (wFrom, wTo) = ws.work;
  final bars = target != null
      ? [target]
      : [
          for (final l in ws.layers)
            if (ws.many.contains(l.id) || ws.selected == l.id) l,
        ];
  if (bars.isEmpty) {
    if (!isWorkClamped(ws)) return false;
    ws.after(resetWorkArea(ws));
    return false;
  }
  final inF = bars.map((l) => l.inF).reduce(math.min);
  final outF = bars.map((l) => l.outF).reduce(math.max);
  final from = math.max(0.0, inF / fps);
  final to = math.max(from + 1 / fps, outF / fps);
  final sameSpan = (wFrom - from).abs() <= eps && (wTo - to).abs() <= eps;
  if (sameSpan) {
    ws.after(resetWorkArea(ws));
    return false;
  }
  setLooping(ws, true);
  ws.after(setWorkArea(ws, from, to));
  if (ws.frame < inF || ws.frame > outF) ws.frame = inF;
  return true;
}

/// Returns the ticket of the change.
int addKeyframe(
  WorkspaceController ws,
  int layer,
  String name,
  double seconds,
) => ws.inside?.keyHereLater(layer, name, seconds) ?? 0;

/// Sets visible to 0 (hidden) or 1.
int setLayerVisible(WorkspaceController ws, int layer, bool visible) =>
    ws.inside?.setLater(layer, 'visible', visible ? 1 : 0) ?? 0;

/// Sets an audio layer's `volume` (used for audio mute toggle without altering `visible`).
int setLayerVolume(WorkspaceController ws, int layer, double volume) =>
    ws.inside?.setLater(layer, 'volume', volume) ?? 0;

int setLayerClipped(WorkspaceController ws, int layer, bool clipped) =>
    ws.inside?.setLater(layer, 'clip', clipped ? 1 : 0) ?? 0;

/// Turns the switch [name] (`solo` or `lock`) on or off.
int setLayerSwitch(WorkspaceController ws, int layer, String name, bool on) =>
    ws.inside?.setLater(layer, name, on ? 1 : 0) ?? 0;

int reorderLayer(
  WorkspaceController ws,
  int layer,
  double places, {
  int? newParent,
}) {
  final m = ws.inside;
  if (m == null) return 0;
  if (newParent == null) {
    return m.raiseLater(layer, places);
  }
  m.beginUndoGroup();
  if (places != 0) m.raiseLater(layer, places);
  m.setLater(layer, 'parent', newParent.toDouble());
  return m.endUndoGroup();
}

int renameLayer(WorkspaceController ws, int layer, String name) =>
    ws.inside?.sayLater(layer, 'name', name) ?? 0;

int setTempo(WorkspaceController ws, double bpm) =>
    ws.inside?.setLater(0, 'bpm', bpm) ?? 0;

int setBeatGridStart(WorkspaceController ws, double seconds) =>
    ws.inside?.setLater(0, 'bpm_from', seconds) ?? 0;

int addMarker(WorkspaceController ws, double seconds, String name) =>
    ws.inside?.markLater(seconds, name: name) ?? 0;

int removeMarker(WorkspaceController ws, double seconds) =>
    ws.inside?.markLater(seconds) ?? 0;

/// [colour] is counted from 1.
int recolourMarker(WorkspaceController ws, double seconds, int colour) =>
    ws.inside?.markColourLater(seconds, colour) ?? 0;

/// Moves the marker from [from] to [to] as one undo step.
int moveMarker(WorkspaceController ws, double from, double to, String name) {
  final m = ws.inside;
  if (m == null) return 0;
  m.beginUndoGroup();
  m.markLater(from);
  m.markLater(to, name: name);
  if (ws.markColors[from] case final k?) {
    m.markColourLater(to, k);
  }
  return m.endUndoGroup();
}

int setWorkArea(WorkspaceController ws, double from, double to) =>
    ws.inside?.later('work', number: from, word: '$to') ?? 0;

/// Clears explicit work_in/work_out so the Loop Brace automatically tracks [0, auto-end].
int resetWorkArea(WorkspaceController ws) =>
    ws.inside?.later('work', number: 0.0, word: 'auto') ?? 0;

/// Expands [seeds] with all unlocked descendant layers (so moving a group moves its children together).
List<int> expandWithDescendants(
  WorkspaceController ws,
  Iterable<int> seeds, {
  bool excludeLocked = true,
}) {
  final seedSet = seeds.toSet();
  if (seedSet.isEmpty) return const [];
  final byId = {for (final l in ws.layers) l.id: l};
  bool locked(Layer l) => l.locked || l.ancestors(byId).any((p) => p.locked);
  final out = <int>[];
  for (final l in ws.layers) {
    final inGroup =
        seedSet.contains(l.id) ||
        l.ancestors(byId).any((p) => seedSet.contains(p.id));
    if (inGroup && (!excludeLocked || !locked(l))) {
      out.add(l.id);
    }
  }
  return out;
}

/// Filters [ids] down to top-level roots within [ids] (dropping any layer whose
/// ancestor is also in [ids]) so bar moves and subtree duplicates never apply
/// twice to descendants.
List<int> topLevelIds(WorkspaceController ws, Iterable<int> ids) {
  final idSet = ids.toSet();
  if (idSet.length <= 1) return idSet.toList();
  final byId = {for (final l in ws.layers) l.id: l};
  return [
    for (final id in idSet)
      if (!(byId[id]?.ancestors(byId).any((p) => idSet.contains(p.id)) ??
          false))
        id,
  ];
}

/// Moves [layers] in time by [deltaSeconds] (including keyframes) in one undo step.
/// Strips descendants whose ancestor is also in [layers] because engine `bar` carry
/// moves descendants automatically.
int shiftLayersBy(
  WorkspaceController ws,
  List<int> layers,
  double deltaSeconds,
) {
  final roots = topLevelIds(ws, layers);
  if (roots.isEmpty) return 0;
  return ws.live.commitAtomicBatch((m) {
    for (final id in roots) {
      LiveEdit.queueAtomicDrag(m, id, {'bar': deltaSeconds});
    }
  });
}

/// Reorders all layers in [movingIds] as one contiguous block before [insertBeforeLayerId]
/// (or at the bottom when [insertBeforeLayerId] is null), preserving their relative order in one undo step.
int reorderLayers(
  WorkspaceController ws,
  Set<int> movingIds,
  int? insertBeforeLayerId, {
  Map<int, int> reparent = const {},
}) {
  final m = ws.inside;
  if (m == null) return 0;
  final cur = [for (final l in ws.layers) l.id];
  final moving = [
    for (final id in cur)
      if (movingIds.contains(id)) id,
  ];
  m.beginUndoGroup();
  for (final id in moving) {
    final from = cur.indexOf(id);
    if (from < 0) continue;
    int to;
    if (insertBeforeLayerId == null) {
      to = cur.length - 1;
    } else {
      final anchor = cur.indexOf(insertBeforeLayerId);
      if (anchor < 0) continue;
      to = from < anchor ? anchor - 1 : anchor;
    }
    if (from == to) continue;
    cur.removeAt(from);
    cur.insert(to, id);
    m.raiseLater(id, (from - to).toDouble());
  }
  for (final MapEntry(:key, :value) in reparent.entries) {
    m.setLater(key, 'parent', value.toDouble());
  }
  return m.endUndoGroup();
}

/// Trims or extends each layer's start to [seconds]; when [seconds] is past a layer's end, moves its start there.
int trimOrExtendStartToPlayhead(
  WorkspaceController ws,
  List<Layer> layers,
  double seconds,
) {
  final m = ws.inside;
  if (m == null) return 0;
  final fps = ws.composition.frameRate;
  m.beginUndoGroup();
  for (final l in layers) {
    final endSec = l.outF / fps;
    final how = seconds < endSec - 1e-3 ? 'extend' : 'playhead';
    m.timeAlignLater('$how ${l.id}', number: seconds);
  }
  return m.endUndoGroup();
}

/// Trims or extends each layer's end to [seconds]; when [seconds] is before a layer's start, moves its end there.
int trimOrExtendEndToPlayhead(
  WorkspaceController ws,
  List<Layer> layers,
  double seconds,
) {
  final m = ws.inside;
  if (m == null) return 0;
  final fps = ws.composition.frameRate;
  m.beginUndoGroup();
  for (final l in layers) {
    final startSec = l.inF / fps;
    final endSec = l.outF / fps;
    if (seconds > startSec + 1e-3 && seconds < endSec - 1e-3) {
      m.timeAlignLater('trim_end ${l.id}', number: seconds);
    } else if (seconds > startSec + 1e-3) {
      m.setLater(l.id, 'duration', math.max(1e-3, seconds - startSec));
    } else {
      m.timeAlignLater('playhead_end ${l.id}', number: seconds);
    }
  }
  return m.endUndoGroup();
}

/// Snapshots which properties each selected keyframe carries. Called once at drag start.
/// With [property], only that property is cached (lane stretch drag).
List<SlideEntry> cacheSelectedSlide(
  WorkspaceController ws,
  List<SelectedKeyframe> keys, {
  String? property,
}) {
  final m = ws.inside;
  return m == null
      ? const []
      : cacheSlide(m, keys, property: property, fps: ws.composition.frameRate);
}

/// The PNG path of the video frame at [seconds], or null.
Future<String?> videoFrame(
  WorkspaceController ws,
  String file,
  double seconds,
) => ws.inside?.videoFrame(file, seconds) ?? Future.value(null);

/// Beat times in seconds at [rise] threshold.
Future<List<double>> strikesOf(
  WorkspaceController ws,
  int layer,
  double rise,
) => ws.inside?.strikes(layer, rise) ?? Future.value(const []);

/// Loudness of [layer] from [from] to [to] in [n] steps, or null if not yet computed.
Future<List<double>?> loudnessOver(
  WorkspaceController ws,
  int layer,
  double from,
  double to,
  int n,
) => ws.inside?.loudnessOver(layer, from, to, n) ?? Future.value(null);

/// Loudness of every frame of [layer].
Future<List<double>> loudnessOf(WorkspaceController ws, int layer) =>
    ws.inside?.loudness(layer) ?? Future.value(const []);

/// Current playback speed of [layer] at the drawn playhead (1.0 when unset).
double layerSpeed(WorkspaceController ws, int layer) =>
    layerValue(ws, layer, 'speed', drawnTime(ws)) ?? 1.0;

/// Current time-stretch hold anchor of [layer] (`start`, `now`, or `end`).
String layerSpeedHold(WorkspaceController ws, int layer) {
  final w = ws.inside?.word(layer, 'speed_hold') ?? '';
  return w.isEmpty ? 'start' : w;
}

/// Persists the time-stretch hold anchor (`start`, `now`, or `end`) of [layer].
int setSpeedHold(WorkspaceController ws, int layer, String hold) =>
    ws.inside?.sayLater(layer, 'speed_hold', hold) ?? 0;

/// Stretches [layer] to [speed] about [hold] (`start`, `now`, or `end`) at [now] seconds.
int stretchLayerSpeed(
  WorkspaceController ws,
  int layer,
  double speed,
  String hold,
  double now,
) => ws.inside?.timeStretchLater(layer, speed, hold, now) ?? 0;

/// Moves the work-area start to [at] seconds (open-ended rightward) and activates Loop.
int setWorkAreaStartAt(WorkspaceController ws, double at) {
  final minSpan = math.max(1 / ws.composition.frameRate, 0.1);
  final (_, wTo) = ws.work;
  final start = math.max(0.0, at);
  final end = wTo > start + minSpan ? wTo : start + minSpan;
  setLooping(ws, true);
  return setWorkArea(ws, start, end);
}

/// Moves the work-area end to [at] seconds (open-ended rightward) and activates Loop.
int setWorkAreaEndAt(WorkspaceController ws, double at) {
  final minSpan = math.max(1 / ws.composition.frameRate, 0.1);
  final (wFrom, _) = ws.work;
  final end = math.max(minSpan, at);
  final start = wFrom < end - minSpan ? wFrom : math.max(0.0, end - minSpan);
  setLooping(ws, true);
  return setWorkArea(ws, start, end);
}

/// Active Ableton-style time range `(fromFrame, toFrame)`: explicit Time Selection first,
/// else the narrowed Loop Brace when clamped, else null.
(int, int)? activeTimeRange(WorkspaceController ws) {
  if (ws.timeSelection case (final a, final b)? when b > a) return (a, b);
  if (isWorkClamped(ws)) {
    final fps = ws.composition.frameRate;
    final (wFrom, wTo) = ws.work;
    final a = math.max(0, (wFrom * fps).round());
    final b = math.max(0, (wTo * fps).round());
    if (b > a) return (a, b);
  }
  return null;
}

/// Ableton Insert Silence (`Cmd+I`): inserts `[fromF, toF]` empty frames at `fromF` across all
/// unlocked layers (shifting downstream bars/keys right and extending spanning layers) in one undo step,
/// without stopping playback.
void insertSilence(WorkspaceController ws, int fromF, int toF) {
  final m = ws.inside;
  final spanF = toF - fromF;
  if (m == null || spanF <= 0) return;
  final fps = frameRateOf(m, ws.composition.frameRate);
  final spanSec = spanF / fps;
  final byId = {for (final l in ws.layers) l.id: l};
  bool locked(Layer l) => l.locked || l.ancestors(byId).any((p) => p.locked);

  final spanningKeys = <SelectedKeyframe>[
    for (final l in ws.layers)
      if (!locked(l) && l.inF < fromF && l.outF > fromF)
        for (final k in l.keys)
          if (k >= fromF) (layer: l.id, frame: k, property: null),
  ];
  final cachedSpanKeys = spanningKeys.isEmpty
      ? const <SlideEntry>[]
      : cacheSlide(m, spanningKeys, fps: fps);

  final shiftRoots = topLevelIds(ws, [
    for (final l in ws.layers)
      if (!locked(l) && l.inF >= fromF) l.id,
  ]);
  m.beginUndoGroup();
  for (final id in shiftRoots) {
    LiveEdit.queueAtomicDrag(m, id, {'bar': spanSec});
  }
  for (final l in ws.layers) {
    if (locked(l)) continue;
    if (l.inF < fromF && l.outF > fromF) {
      m.setLater(
        l.id,
        'duration',
        math.max(1e-3, (l.outF - l.inF + spanF) / fps),
      );
    }
  }
  if (cachedSpanKeys.isNotEmpty) {
    commitCachedKeyMoves(
      m,
      cachedSpanKeys,
      (_, frame, _) => frame + spanF,
      fps: fps,
    );
  }
  final fromSec = fromF / fps;
  final toShiftMarks = [
    for (final mk in ws.marks)
      if (mk.$1 >= fromSec - 0.5 / fps) mk,
  ]..sort((a, b) => b.$1.compareTo(a.$1));
  for (final (at, name) in toShiftMarks) {
    m.markLater(at);
    m.markLater(at + spanSec, name: name);
    if (ws.markColors[at] case final k?) m.markColourLater(at + spanSec, k);
  }
  ws.after(m.endUndoGroup());
}

/// Ableton Delete Time (`Cmd+Shift+Backspace`): ripple-deletes `[fromF, toF]` across all tracks
/// and closes the gap in one undo step using the engine's `extract` command, without stopping playback.
void deleteTime(WorkspaceController ws, int fromF, int toF) {
  final m = ws.inside;
  if (m == null || toF <= fromF) return;
  final fps = frameRateOf(m, ws.composition.frameRate);
  final fromSec = fromF / fps;
  final toSec = toF / fps;
  final wasClamped = isWorkClamped(ws);
  final (wFrom, wTo) = ws.work;
  final sameWork =
      wasClamped &&
      (wFrom - fromSec).abs() <= 0.5 / fps &&
      (wTo - toSec).abs() <= 0.5 / fps;
  m.beginUndoGroup();
  if (!sameWork) m.later('work', number: fromSec, word: '$toSec');
  m.later('extract');
  if (!sameWork) {
    if (wasClamped) {
      m.later('work', number: wFrom, word: '$wTo');
    } else {
      m.later('work', word: 'auto');
    }
  }
  ws.after(m.endUndoGroup(), (done, why) {
    if (!done && why.isNotEmpty) {
      ws.notice = 'Not taken: ${why.split(':').first}';
    } else {
      ws.setTimeSelection(null, null);
    }
  });
}

/// Ableton Duplicate Time (`Cmd+Shift+D`): duplicates `[fromF, toF]` right after `toF`,
/// pushing downstream material forward by `toF - fromF` in one undo step, without stopping playback.
void duplicateTime(WorkspaceController ws, int fromF, int toF) {
  final m = ws.inside;
  final spanF = toF - fromF;
  if (m == null || spanF <= 0) return;
  final fps = frameRateOf(m, ws.composition.frameRate);
  final spanSec = spanF / fps;
  final byId = {for (final l in ws.layers) l.id: l};
  bool locked(Layer l) => l.locked || l.ancestors(byId).any((p) => p.locked);

  final spanningKeysAfter = <SelectedKeyframe>[];
  final spanningKeysInside = <SelectedKeyframe>[];
  final containedLayers = <Layer>[];
  for (final l in ws.layers) {
    if (locked(l)) continue;
    if (l.inF >= fromF && l.outF <= toF) {
      containedLayers.add(l);
    } else if (l.inF < toF && l.outF > fromF) {
      for (final k in l.keys) {
        if (k >= toF) {
          spanningKeysAfter.add((layer: l.id, frame: k, property: null));
        } else if (k >= fromF && k < toF) {
          spanningKeysInside.add((layer: l.id, frame: k, property: null));
        }
      }
    }
  }
  final cachedAfter = spanningKeysAfter.isEmpty
      ? const <SlideEntry>[]
      : cacheSlide(m, spanningKeysAfter, fps: fps);
  final cachedInside = spanningKeysInside.isEmpty
      ? const <SlideEntry>[]
      : cacheSlide(m, spanningKeysInside, fps: fps);

  final shiftRoots = topLevelIds(ws, [
    for (final l in ws.layers)
      if (!locked(l) && l.inF >= toF) l.id,
  ]);
  final dupRoots = topLevelIds(ws, [for (final l in containedLayers) l.id]);

  m.beginUndoGroup();
  for (final id in shiftRoots) {
    LiveEdit.queueAtomicDrag(m, id, {'bar': spanSec});
  }
  for (final l in ws.layers) {
    if (locked(l)) continue;
    if (l.inF < toF && l.outF > fromF && !(l.inF >= fromF && l.outF <= toF)) {
      m.setLater(
        l.id,
        'duration',
        math.max(1e-3, (l.outF - l.inF + spanF) / fps),
      );
    }
  }
  if (cachedAfter.isNotEmpty) {
    commitCachedKeyMoves(
      m,
      cachedAfter,
      (_, frame, _) => frame + spanF,
      fps: fps,
    );
  }
  if (cachedInside.isNotEmpty) {
    duplicateCachedKeyMoves(
      m,
      cachedInside,
      (_, frame, _) => frame + spanF,
      fps: fps,
    );
  }
  // Duplicate and shift wholly-contained layers in the SAME undo group.
  for (final id in dupRoots) {
    m.later('duplicate', layer: id, number: spanSec);
  }
  ws.after(m.endUndoGroup());
}

/// Commits an opacity fade-in (`isHead=true`) or fade-out (`isHead=false`) ramp
/// on [layerId] using standard `opacity` keyframes in a single undo group.
void commitBarOpacityFade(
  WorkspaceController ws, {
  required int layerId,
  required bool isHead,
  required int inF,
  required int outF,
  required int origFrames,
  required int frames,
}) {
  final m = ws.inside;
  if (m == null || frames == origFrames) return;
  final fps = ws.composition.frameRate;
  m.later('together', number: 1);
  if (origFrames > 0) {
    final oldEndSec = (isHead ? inF + origFrames : outF - origFrames) / fps;
    m.later('unkey_batch', word: '$layerId\topacity\t$oldEndSec\n');
  }
  if (frames > 0) {
    final aSec = isHead ? inF / fps : (outF - frames) / fps;
    final bSec = isHead ? (inF + frames) / fps : outF / fps;
    final aVal = isHead ? 0.0 : 1.0;
    final bVal = isHead ? 1.0 : 0.0;
    m.later(
      'paste_keys',
      word:
          '$layerId\topacity\t$aSec\t$aVal\tBezier 0.42 0 0.58 1\n'
          '$layerId\topacity\t$bSec\t$bVal\n',
    );
  } else {
    final edgeSec = (isHead ? inF : outF) / fps;
    m.later('paste_keys', word: '$layerId\topacity\t$edgeSec\t1.0\n');
  }
  ws.after(m.later('together', number: 0), (_, _) => ws.reread());
}
