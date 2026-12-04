// Engine calls the timeline makes: switches, keys, markers, work area, tempo, drags and media reads.
import 'dart:math' as math;

import 'package:motolii/bridge/motolii.dart' show Motolii, mediaSecondsOf;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/window_settings.dart';
import 'package:motolii/workspace/edits/keyframe_edits.dart' show slideWrites;
import 'package:motolii/workspace/state/layers/keyframe_moves.dart'
    show SlideEntry, cacheSlide;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerKeyTimes, layerValue;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/audio_fade.dart'
    show buildAudioFadeKeys;

export 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue;

/// Whether the window is connected to the engine's document.
bool isConnected(WorkspaceController ws) => ws.inside != null;

/// The engine's clock in seconds.
double clockSeconds(WorkspaceController ws) => ws.inside?.now ?? 0.0;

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
  final total = WorkspaceController.duration / WorkspaceController.fps;
  if (total <= 0) return false;
  final (wFrom, wTo) = ws.work;
  final eps = 0.5 / WorkspaceController.fps;
  return wTo > wFrom + eps && (wFrom > eps || wTo < total - eps);
}

/// Clamps the work area to [target] (or selected layers) and enables looping;
/// calling again on the same range (or with nothing selected while clamped) resets to the full composition.
bool toggleWorkClamp(WorkspaceController ws, {Layer? target}) {
  if (!isConnected(ws)) return false;
  final fps = WorkspaceController.fps;
  final total = WorkspaceController.duration / fps;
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

List<double> keyframeTimes(WorkspaceController ws, int layer, String name) =>
    layerKeyTimes(ws, layer, name);

/// Returns the ticket of the change.
int addKeyframe(
  WorkspaceController ws,
  int layer,
  String name,
  double seconds,
) =>
    ws.inside?.later('key_here', layer: layer, name: name, number: seconds) ??
    0;

/// Returns the ticket of the change.
int removeKeyframe(
  WorkspaceController ws,
  int layer,
  String name,
  double seconds,
) => ws.inside?.later('unkey', layer: layer, name: name, number: seconds) ?? 0;

/// Sets visible to 0 (hidden) or 1.
int setLayerVisible(WorkspaceController ws, int layer, bool visible) =>
    ws.inside?.later(
      'set',
      layer: layer,
      name: 'visible',
      number: visible ? 1 : 0,
    ) ??
    0;

/// Sets an audio layer's `volume` (used for audio mute toggle without altering `visible`).
int setLayerVolume(WorkspaceController ws, int layer, double volume) =>
    ws.inside?.later('set', layer: layer, name: 'volume', number: volume) ?? 0;

int setLayerClipped(WorkspaceController ws, int layer, bool clipped) =>
    ws.inside?.later(
      'set',
      layer: layer,
      name: 'clip',
      number: clipped ? 1 : 0,
    ) ??
    0;

/// Turns the switch [name] (`solo` or `lock`) on or off.
int setLayerSwitch(WorkspaceController ws, int layer, String name, bool on) =>
    ws.inside?.later('set', layer: layer, name: name, number: on ? 1 : 0) ?? 0;

int reorderLayer(
  WorkspaceController ws,
  int layer,
  double places, {
  int? newParent,
}) {
  final m = ws.inside;
  if (m == null) return 0;
  if (newParent == null) {
    return m.later('raise', layer: layer, number: places);
  }
  m.later('together', number: 1);
  if (places != 0) m.later('raise', layer: layer, number: places);
  m.later('set', layer: layer, name: 'parent', number: newParent.toDouble());
  return m.later('together');
}

int renameLayer(WorkspaceController ws, int layer, String name) =>
    ws.inside?.later('say', layer: layer, name: 'name', word: name) ?? 0;

int setTempo(WorkspaceController ws, double bpm) =>
    ws.inside?.later('set', layer: 0, name: 'bpm', number: bpm) ?? 0;

int setBeatGridStart(WorkspaceController ws, double seconds) =>
    ws.inside?.later('set', layer: 0, name: 'bpm_from', number: seconds) ?? 0;

int addMarker(WorkspaceController ws, double seconds, String name) =>
    ws.inside?.later('mark', number: seconds, word: name) ?? 0;

int renameMarker(WorkspaceController ws, double seconds, String name) =>
    ws.inside?.later('mark', number: seconds, word: name) ?? 0;

int removeMarker(WorkspaceController ws, double seconds) =>
    ws.inside?.later('mark', number: seconds) ?? 0;

/// [colour] is counted from 1.
int recolourMarker(WorkspaceController ws, double seconds, int colour) =>
    ws.inside?.later('mark_colour', number: seconds, word: '$colour') ?? 0;

/// Moves the marker from [from] to [to] as one undo step.
int moveMarker(WorkspaceController ws, double from, double to, String name) {
  final m = ws.inside;
  if (m == null) return 0;
  m.later('together', number: 1);
  m.later('mark', number: from);
  m.later('mark', number: to, word: name);
  if (ws.markColors[from] case final k?) {
    m.later('mark_colour', number: to, word: '$k');
  }
  return m.later('together');
}

int setWorkArea(WorkspaceController ws, double from, double to) =>
    ws.inside?.later('work', number: from, word: '$to') ?? 0;

/// Drags part [part] of a bar (`head`, `tail`, `bar`, `begin`) by [seconds].
void dragBarPart(WorkspaceController ws, String part, double seconds) {
  ws.inside?.dragUpdate(part, seconds);
}

/// Sets the held bar's absolute `(start, duration)` in seconds during head/tail trims.
void dragBarSpan(
  WorkspaceController ws,
  double startSeconds,
  double durationSeconds,
) {
  ws.inside?.dragUpdate('span', startSeconds, durationSeconds);
}

/// Updates the coalesced in-memory keyframe remap overlay (empty clears it).
void dragKeyOverlay(WorkspaceController ws, String spec) {
  ws.inside?.dragKeys(spec);
}

/// Clears the in-memory keyframe remap overlay inside an open render-thread batch.
void clearKeyOverlayInBatch(Motolii m) {
  m.later('drag_update', name: 'keys', word: '');
}

/// Ends a bar drag. [kept] = false reverts.
int endBarDrag(WorkspaceController ws, bool kept) =>
    ws.inside?.later('drag_end', number: kept ? 1 : 0) ?? 0;

/// Commits an Option+drag group bulk trim in one undo step: keeps the held lead group trim,
/// updates `element_length` on affected groups so extended children play instead of freezing,
/// and applies head/tail trims to every affected descendant layer.
int commitGroupBulkTrim(
  WorkspaceController ws, {
  required int leadId,
  required ({int inF, int outF}) leadSpan,
  required bool isHead,
  required Map<int, ({int inF, int outF})> origChildSpans,
  required Map<int, ({int inF, int outF})> nextChildSpans,
  required Set<int> groupIds,
  Map<int, ({int inF, int outF})> origPeerSpans = const {},
  Map<int, ({int inF, int outF})> nextPeerSpans = const {},
}) {
  final m = ws.inside;
  if (m == null) return 0;
  final fps = WorkspaceController.fps;
  m.later('together', number: 1);
  m.later('drag_end', number: 1);
  m.later(
    'set',
    layer: leadId,
    name: 'element_length',
    number: math.max(1e-3, (leadSpan.outF - leadSpan.inF) / fps),
  );
  void applyTrim(
    int id,
    ({int inF, int outF}) orig,
    ({int inF, int outF}) next,
  ) {
    final deltaF = isHead ? next.inF - orig.inF : next.outF - orig.outF;
    if (deltaF == 0) return;
    m.later('drag_start', layer: id);
    m.later(
      'drag_update',
      name: isHead ? 'head' : 'tail',
      number: deltaF / fps,
    );
    m.later('drag_end', number: 1);
    if (groupIds.contains(id)) {
      m.later(
        'set',
        layer: id,
        name: 'element_length',
        number: math.max(1e-3, (next.outF - next.inF) / fps),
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
  return m.later('together');
}

/// Commits a multi-selected bar head/tail trim in one undo step: keeps the held lead trim
/// and applies head/tail trims to every other selected peer bar.
int commitMultiBarTrim(
  WorkspaceController ws, {
  required bool isHead,
  required Map<int, ({int inF, int outF})> origPeerSpans,
  required Map<int, ({int inF, int outF})> nextPeerSpans,
}) {
  final m = ws.inside;
  if (m == null) return 0;
  final fps = WorkspaceController.fps;
  m.later('together', number: 1);
  m.later('drag_end', number: 1);
  for (final MapEntry(key: peerId, value: next) in nextPeerSpans.entries) {
    final orig = origPeerSpans[peerId];
    if (orig == null) continue;
    final deltaF = isHead ? next.inF - orig.inF : next.outF - orig.outF;
    if (deltaF == 0) continue;
    m.later('drag_start', layer: peerId);
    m.later(
      'drag_update',
      name: isHead ? 'head' : 'tail',
      number: deltaF / fps,
    );
    m.later('drag_end', number: 1);
  }
  return m.later('together');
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
) {
  final m = ws.inside;
  if (m == null) return 0;
  m.later('together', number: 1);
  for (final id in layers) {
    m.later('drag_start', layer: id);
    m.later('drag_update', name: 'bar', number: deltaSeconds);
    m.later('drag_end', number: 1);
  }
  return m.later('together');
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
  m.later('together', number: 1);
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
    m.later('raise', layer: id, number: (from - to).toDouble());
  }
  for (final MapEntry(:key, :value) in reparent.entries) {
    m.later('set', layer: key, name: 'parent', number: value.toDouble());
  }
  return m.later('together');
}

/// Trims or extends each layer's start to [seconds]; when [seconds] is past a layer's end, moves its start there.
int trimOrExtendStartToPlayhead(
  WorkspaceController ws,
  List<Layer> layers,
  double seconds,
) {
  final m = ws.inside;
  if (m == null) return 0;
  final fps = WorkspaceController.fps;
  m.later('together', number: 1);
  for (final l in layers) {
    final endSec = l.outF / fps;
    final how = seconds < endSec - 1e-3 ? 'extend' : 'playhead';
    m.later('time_align', word: '$how $seconds ${l.id}');
  }
  return m.later('together');
}

/// Trims or extends each layer's end to [seconds]; when [seconds] is before a layer's start, moves its end there.
int trimOrExtendEndToPlayhead(
  WorkspaceController ws,
  List<Layer> layers,
  double seconds,
) {
  final m = ws.inside;
  if (m == null) return 0;
  final fps = WorkspaceController.fps;
  m.later('together', number: 1);
  for (final l in layers) {
    final startSec = l.inF / fps;
    if (seconds > startSec + 1e-3) {
      m.later(
        'set',
        layer: l.id,
        name: 'duration',
        number: math.max(1e-3, seconds - startSec),
      );
    } else {
      m.later('time_align', word: 'playhead_end $seconds ${l.id}');
    }
  }
  return m.later('together');
}

void grabLayer(WorkspaceController ws, int layer) => ws.inside?.take(layer);

/// The writes that slide [keys] by [by] frames.
Iterable<int> slideKeyframeWrites(
  WorkspaceController ws,
  Iterable<SelectedKeyframe> keys,
  int by,
) {
  final m = ws.inside;
  return m == null ? const [] : slideWrites(m, keys, by);
}

/// Snapshots which properties each selected keyframe carries. Called once at drag start.
/// With [property], only that property is cached (lane stretch drag).
List<SlideEntry> cacheSelectedSlide(
  WorkspaceController ws,
  List<SelectedKeyframe> keys, {
  String? property,
}) {
  final m = ws.inside;
  return m == null ? const [] : cacheSlide(m, keys, property: property);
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
    ws.inside?.later('say', layer: layer, name: 'speed_hold', word: hold) ?? 0;

/// Stretches [layer] to [speed] about [hold] (`start`, `now`, or `end`) at [now] seconds.
int stretchLayerSpeed(
  WorkspaceController ws,
  int layer,
  double speed,
  String hold,
  double now,
) =>
    ws.inside?.later(
      'time_stretch',
      layer: layer,
      number: speed,
      word: '$hold $now',
    ) ??
    0;

/// Writes fade-in and fade-out durations onto [layer]'s `volume` keyframes in one undo step,
/// preserving any interior volume automation keyframes outside the fade ramps.
int applyAudioFade(
  WorkspaceController ws,
  int layer, {
  required int inF,
  required int outF,
  required int fadeInF,
  required int fadeOutF,
  required double peak,
}) {
  final m = ws.inside;
  if (m == null) return 0;
  final fps = WorkspaceController.fps;
  final level = peak > 0.01 ? peak : 1.0;
  final fadeInEnd = (inF + fadeInF) / fps;
  final fadeOutStart = (outF - fadeOutF) / fps;
  const eps = 1e-4;
  // Preserve existing interior volume keyframes between the fade-in end and fade-out start.
  final interior = <(double, double)>[];
  for (final sec in m.keyTimes(layer, 'volume')) {
    if (sec > fadeInEnd + eps && sec < fadeOutStart - eps) {
      final v = m.value(layer, 'volume', sec);
      if (v != null) interior.add((sec, v));
    }
  }
  final keys = buildAudioFadeKeys(
    inF: inF,
    outF: outF,
    fadeInF: fadeInF,
    fadeOutF: fadeOutF,
    peak: level,
    fps: fps,
  );
  m.later('together', number: 1);
  m.later('stay', layer: layer, name: 'volume', number: inF / fps);
  m.later('set', layer: layer, name: 'volume', number: level);
  for (final (sec, val) in keys) {
    m.later('key', layer: layer, name: 'volume', word: '$sec', number: val);
  }
  for (final (sec, val) in interior) {
    m.later('key', layer: layer, name: 'volume', word: '$sec', number: val);
  }
  return m.later('together');
}
