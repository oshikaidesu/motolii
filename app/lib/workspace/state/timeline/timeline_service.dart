// Engine calls the timeline makes: switches, keys, markers, work area, tempo, drags and media reads.
import 'dart:math' as math;

import 'package:motolii/bridge/motolii.dart' show Motolii, mediaSecondsOf;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/project/window_settings.dart';
import 'package:motolii/workspace/state/layers/keyframe_moves.dart'
    show SlideEntry, cacheSlide;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/live_edit.dart' show LiveEdit;
import 'package:motolii/workspace/state/workspace_controller.dart';

bool isLooping(WorkspaceController ws) => ws.inside?.looping ?? true;

/// Applies the persisted `PlaybackLoop` setting once when a workspace attaches.
void syncLoopPreference(WorkspaceController ws) {
  final m = ws.inside;
  final saved = WindowFile.get('PlaybackLoop');
  if (m == null || saved == null) return;
  m.looping = saved == 'true';
}

void setLooping(WorkspaceController ws, bool on) {
  final m = ws.inside;
  if (m == null || m.looping == on) return;
  m.looping = on;
  WindowFile.set('PlaybackLoop', '${m.looping}');
}

void toggleLooping(WorkspaceController ws) {
  final m = ws.inside;
  if (m == null) return;
  m.looping = !m.looping;
  WindowFile.set('PlaybackLoop', '${m.looping}');
}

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

int _frameRateOf(Motolii m, int? fps) {
  if (fps != null && fps > 0) return fps;
  final docFps = (m.value(0, 'frame_rate', 0) ?? 0).round();
  return docFps > 0 ? docFps : CompositionSettings.defaultFrameRate;
}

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
  final frameRate = _frameRateOf(m, fps);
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
  final frameRate = _frameRateOf(m, fps);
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

/// Length of [file] in seconds (0 for images or unreadable files).
Future<double> filmSeconds(WorkspaceController ws, String file) {
  final m = ws.inside;
  return m == null ? Future.value(0.0) : mediaSecondsOf(m.libPath, file);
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

/// Moves the work-area start to [at] seconds, clamping to keep at least one frame / 0.1s span.
int setWorkAreaStartAt(WorkspaceController ws, double at) {
  final total = ws.composition.duration / ws.composition.frameRate;
  final minSpan = math.max(1 / ws.composition.frameRate, 0.1);
  final (_, wTo) = ws.work;
  final start = at.clamp(0.0, math.max(0.0, total - minSpan)).toDouble();
  final end = wTo > start + minSpan ? wTo : math.min(total, start + minSpan);
  return setWorkArea(ws, start, end);
}

/// Moves the work-area end to [at] seconds, clamping to keep at least one frame / 0.1s span.
int setWorkAreaEndAt(WorkspaceController ws, double at) {
  final total = ws.composition.duration / ws.composition.frameRate;
  final minSpan = math.max(1 / ws.composition.frameRate, 0.1);
  final (wFrom, _) = ws.work;
  final end = at.clamp(math.min(total, minSpan), total).toDouble();
  final start = wFrom < end - minSpan ? wFrom : math.max(0.0, end - minSpan);
  return setWorkArea(ws, start, end);
}
