// Engine calls the timeline makes: switches, keys, markers, work area, tempo, drags and media reads.
import 'dart:math' as math;

import 'package:motolii/bridge/motolii.dart' show Motolii;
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

/// True when the work area is narrower than the full composition.
bool isWorkClamped(WorkspaceController ws) {
  final fps = ws.composition.frameRate;
  final total = ws.composition.duration / fps;
  if (total <= 0) return false;
  final (wFrom, wTo) = ws.work;
  final eps = 0.5 / fps;
  return wTo > wFrom + eps && (wFrom > eps || wTo < total - eps);
}

/// Clamps the work area to [target] (or selected layers) and enables looping;
/// calling again on the same range (or with nothing selected while clamped) resets to the full composition.
bool toggleWorkClamp(WorkspaceController ws, {Layer? target}) {
  if (ws.inside == null) return false;
  final fps = ws.composition.frameRate;
  final total = ws.composition.duration / fps;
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
    ws.after(setWorkArea(ws, 0.0, total));
    return false;
  }
  final inF = bars.map((l) => l.inF).reduce(math.min);
  final outF = bars.map((l) => l.outF).reduce(math.max);
  final from = (inF / fps).clamp(0.0, total).toDouble();
  final to = (outF / fps).clamp(from + 1 / fps, total).toDouble();
  final sameSpan = (wFrom - from).abs() <= eps && (wTo - to).abs() <= eps;
  if (sameSpan) {
    ws.after(setWorkArea(ws, 0.0, total));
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

/// Appends the companion writes of an Option+drag group bulk trim inside an open
/// [LiveEdit.commitCarryBatch] transaction: updates `element_length` on affected
/// groups so extended children play instead of freezing, and applies head/tail
/// trims to every affected descendant and peer layer.
void appendGroupBulkTrimWrites(
  Motolii m, {
  required int leadId,
  required ({int inF, int outF}) leadSpan,
  required bool isHead,
  required Map<int, ({int inF, int outF})> origChildSpans,
  required Map<int, ({int inF, int outF})> nextChildSpans,
  required Set<int> groupIds,
  Map<int, ({int inF, int outF})> origPeerSpans = const {},
  Map<int, ({int inF, int outF})> nextPeerSpans = const {},
  int? fps,
}) {
  final frameRate = frameRateOf(m, fps);
  m.setLater(
    leadId,
    'element_length',
    math.max(1e-3, (leadSpan.outF - leadSpan.inF) / frameRate),
  );
  void applyTrim(
    int id,
    ({int inF, int outF}) orig,
    ({int inF, int outF}) next,
  ) {
    final deltaF = isHead ? next.inF - orig.inF : next.outF - orig.outF;
    if (deltaF == 0) return;
    LiveEdit.queueAtomicDrag(m, id, {
      isHead ? 'head' : 'tail': deltaF / frameRate,
    });
    if (groupIds.contains(id)) {
      m.setLater(
        id,
        'element_length',
        math.max(1e-3, (next.outF - next.inF) / frameRate),
      );
    }
  }

  for (final MapEntry(key: childId, value: next) in nextChildSpans.entries) {
    final orig = origChildSpans[childId];
    if (orig != null) applyTrim(childId, orig, next);
  }
  for (final MapEntry(key: peerId, value: next) in nextPeerSpans.entries) {
    if (nextChildSpans.containsKey(peerId)) continue;
    final orig = origPeerSpans[peerId];
    if (orig != null) applyTrim(peerId, orig, next);
  }
}

/// Appends the companion writes of a multi-selected bar head/tail trim inside an
/// open [LiveEdit.commitCarryBatch] transaction.
void appendMultiBarTrimWrites(
  Motolii m, {
  required bool isHead,
  required Map<int, ({int inF, int outF})> origPeerSpans,
  required Map<int, ({int inF, int outF})> nextPeerSpans,
  int? fps,
}) {
  final frameRate = frameRateOf(m, fps);
  for (final MapEntry(key: peerId, value: next) in nextPeerSpans.entries) {
    final orig = origPeerSpans[peerId];
    if (orig == null) continue;
    final deltaF = isHead ? next.inF - orig.inF : next.outF - orig.outF;
    if (deltaF == 0) continue;
    LiveEdit.queueAtomicDrag(m, peerId, {
      isHead ? 'head' : 'tail': deltaF / frameRate,
    });
  }
}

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

/// Moves [layers] in time by [deltaSeconds] (including keyframes) in one undo step.
int shiftLayersBy(
  WorkspaceController ws,
  List<int> layers,
  double deltaSeconds,
) => ws.live.commitAtomicBatch((m) {
  for (final id in layers) {
    LiveEdit.queueAtomicDrag(m, id, {'bar': deltaSeconds});
  }
});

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
    m.timeAlignLater('$how $seconds ${l.id}');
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
    if (seconds > startSec + 1e-3) {
      m.setLater(l.id, 'duration', math.max(1e-3, seconds - startSec));
    } else {
      m.timeAlignLater('playhead_end $seconds ${l.id}');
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

/// Current playback speed of [layer] (1.0 when unset).
double layerSpeed(WorkspaceController ws, int layer) =>
    layerValue(ws, layer, 'speed', 0) ?? 1.0;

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

/// Moves the work-area start to [at] seconds, clamping to keep at least one frame / 0.1s span,
/// and activates Loop so pressing Space immediately loops the framed range.
int setWorkAreaStartAt(WorkspaceController ws, double at) {
  final total = ws.composition.duration / ws.composition.frameRate;
  final minSpan = math.max(1 / ws.composition.frameRate, 0.1);
  final (_, wTo) = ws.work;
  final start = at.clamp(0.0, math.max(0.0, total - minSpan)).toDouble();
  final end = wTo > start + minSpan ? wTo : math.min(total, start + minSpan);
  if (start > 0.0 || end < total) setLooping(ws, true);
  return setWorkArea(ws, start, end);
}

/// Moves the work-area end to [at] seconds, clamping to keep at least one frame / 0.1s span,
/// and activates Loop so pressing Space immediately loops the framed range.
int setWorkAreaEndAt(WorkspaceController ws, double at) {
  final total = ws.composition.duration / ws.composition.frameRate;
  final minSpan = math.max(1 / ws.composition.frameRate, 0.1);
  final (wFrom, _) = ws.work;
  final end = at.clamp(math.min(total, minSpan), total).toDouble();
  final start = wFrom < end - minSpan ? wFrom : math.max(0.0, end - minSpan);
  if (start > 0.0 || end < total) setLooping(ws, true);
  return setWorkArea(ws, start, end);
}

/// Active Ableton-style time range `(fromFrame, toFrame)`: explicit Time Selection first,
/// else the narrowed Loop Brace when clamped, else null.
(int, int)? activeTimeRange(WorkspaceController ws) {
  if (ws.timeSelection case (final a, final b)? when b > a) return (a, b);
  if (isWorkClamped(ws)) {
    final fps = ws.composition.frameRate;
    final dur = ws.composition.duration;
    final (wFrom, wTo) = ws.work;
    final a = (wFrom * fps).round().clamp(0, dur);
    final b = (wTo * fps).round().clamp(0, dur);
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

  m.beginUndoGroup();
  for (final l in ws.layers) {
    if (locked(l)) continue;
    if (l.inF >= fromF) {
      LiveEdit.queueAtomicDrag(m, l.id, {'bar': spanSec});
    } else if (l.outF > fromF) {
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
  final (wFrom, wTo) = ws.work;
  final sameWork =
      (wFrom - fromSec).abs() <= 0.5 / fps && (wTo - toSec).abs() <= 0.5 / fps;
  m.beginUndoGroup();
  if (!sameWork) m.later('work', number: fromSec, word: '$toSec');
  m.later('extract');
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

  m.beginUndoGroup();
  for (final l in ws.layers) {
    if (locked(l)) continue;
    if (l.inF >= toF) {
      LiveEdit.queueAtomicDrag(m, l.id, {'bar': spanSec});
    } else if (l.inF < toF &&
        l.outF > fromF &&
        !(l.inF >= fromF && l.outF <= toF)) {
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
  ws.after(m.endUndoGroup(), (done, _) {
    if (!done || containedLayers.isEmpty) return;
    // Duplicate layers wholly inside [fromF, toF] and shift each copy forward by +spanSec.
    final shiftIds = <int>[];
    m.beginUndoGroup();
    for (final l in containedLayers) {
      ws.after(m.later('duplicate', layer: l.id), null, (made) {
        if (made > 0) shiftIds.add(made);
        if (shiftIds.length == containedLayers.length) {
          ws.after(shiftLayersBy(ws, shiftIds, spanSec));
        }
      });
    }
    ws.after(m.endUndoGroup());
  });
}
