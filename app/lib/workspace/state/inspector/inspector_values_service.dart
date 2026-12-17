// Layer 3 (Engine Write Service): translates InspectorKey values between engine units and Inspector display numbers, reading at the drawn frame and writing back edits.
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_watch.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_state.dart' show MultiEditOp;
import 'package:motolii/inspector/signal_pipes.dart'
    show SignalSchema, parseSignalLines;
import 'package:motolii/skin/hex_color.dart' show colorOfHex, hexOfRgbFloats;
import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentNow;
import 'package:motolii/workspace/state/inspector/inspector_reads.dart';
import 'package:motolii/workspace/state/inspector/inspector_selection.dart';
import 'package:motolii/workspace/state/live_edit.dart' show LiveEdit;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart' show RowFlags;

/// Syncs UI Signal schema (sources, audio bands, easings) from the engine's canonical schema JSON.
void syncSignalSchemaFromEngine() =>
    SignalSchema.syncFromSchemaJson(Motolii.liveSchemaJson);

/// View key storing the explicit multi-select numeric edit mode (`delta` or `set`).
const multiEditOpViewKey = 'inspector.multiOp';

/// Reads the active multi-select numeric edit mode from [ws.view] (defaults to [MultiEditOp.delta]).
MultiEditOp multiEditOpOf(WorkspaceController ws) =>
    ws.viewOf<String>(multiEditOpViewKey, 'delta') == 'set'
    ? MultiEditOp.set
    : MultiEditOp.delta;

/// Computes a peer layer's target value under [MultiEditOp.delta] or [MultiEditOp.set],
/// clamping relative offsets to [range] when the property is bounded and not open-ended.
double multiEditPeerValue({
  required MultiEditOp op,
  required double peerCurrent,
  required double oldLead,
  required double newLead,
  (double, double)? range,
  bool open = false,
}) {
  if (op == MultiEditOp.set) return newLead;
  final next = peerCurrent + (newLead - oldLead);
  if (!open && range != null) {
    final lo = math.min(range.$1, range.$2);
    final hi = math.max(range.$1, range.$2);
    return next.clamp(lo, hi).toDouble();
  }
  return next;
}

/// The time of the frame on the canvas (available without waiting for the playhead to sync).
double drawnTime(WorkspaceController ws) =>
    documentNow(ws) ?? ws.frame / ws.composition.frameRate;

/// Engine `(scale, offset)` mapping document value `v` to display `v * scale + offset`.
(double, double) unitReadingOf(WorkspaceController ws, int t, String n) =>
    ws.inside?.reading(t, n) ?? (1.0, 0.0);

/// Live-previews a candidate `signals` string on [layer] without touching SQLite; null ends preview.
void previewSignalsOnLayer(WorkspaceController ws, int layer, String? preview) {
  if (preview == null) {
    ws.live.endHover();
  } else {
    ws.live.holdHover(layer);
    ws.live.updateHover('say:signals', word: preview);
  }
}

/// Document value → inspector display number (see Motolii.reading).
double shownNumber(WorkspaceController ws, int t, String n, double v) {
  final (k, f) = ws.inside?.reading(t, n) ?? (1.0, 0.0);
  return v * k + f;
}

/// Engine-reported default (usual) document number for [n] on layer [t].
double? layerUsual(WorkspaceController ws, int t, String n) =>
    ws.inside?.usual(t, n);

/// Inspector display number → document value.
double documentNumber(WorkspaceController ws, int t, String n, double x) =>
    _unshown(ws, t, n, x);

double _unshown(WorkspaceController ws, int t, String n, double x) {
  final (k, f) = ws.inside!.reading(t, n);
  return (x - f) / k;
}

/// Inspector id + shown number → document (name, value), or null.
(String, double)? _asDocument(
  WorkspaceController ws,
  int t,
  String id,
  double x,
) {
  final prop = InspectorKey.stripValue(id);
  if (prop == null) return null;
  if (ws.inside!.shown(prop)?.look == 'thing') {
    final others = otherLayers(ws, t).values.toList(), i = x.round();
    if (isEndImageParam(prop)) {
      if (i <= 0) return (prop, 0);
      if (i == 1) return (prop, -1);
      return (prop, i - 2 < others.length ? others[i - 2].toDouble() : 0);
    }
    // Another layer: None first, then the others by position.
    return (prop, i >= 1 && i <= others.length ? others[i - 1].toDouble() : 0);
  }
  final m = ws.inside;
  if (m == null) return null;
  final n = prop;
  final seen = (n == 'x' || n == 'y') ? m.shows(t, n, drawnTime(ws)) : null;
  if (seen != null && seen.$2) {
    // The value is displayed somewhere other than where it is stored, so the stored value moves by as much as the user moved the display.
    return (
      n,
      _unshown(ws, t, n, x) -
          (seen.$1 - (m.value(t, n, drawnTime(ws)) ?? seen.$1)),
    );
  }
  // A value on the engine's own cards: the value of that name in the document's units.
  return (n, _unshown(ws, t, n, x));
}

/// Position, scale and rotation only. [layerTransform] reads all cards.
Map<String, double> layerPlacement(WorkspaceController ws, int id) {
  final m = ws.inside, t = id;
  if (m == null) return const {};
  final at = drawnTime(ws);
  double r1(double x) => (x * 10).roundToDouble() / 10 + 0;
  return {
    for (final n in const ['x', 'y', 'scale_x', 'scale_y', 'rotate'])
      n: r1(
        shownNumber(
          ws,
          t,
          n,
          m.shows(t, n, at)?.$1 ??
              m.value(t, n, at) ??
              (n == 'scale_x' || n == 'scale_y' ? 1 : 0),
        ),
      ),
  };
}

String _cachedSignalsRaw = '';
List<String> _cachedSignalModProps = const [];

List<String> _signalModPropsOf(String raw) {
  if (raw.isEmpty) return const [];
  if (identical(raw, _cachedSignalsRaw) || raw == _cachedSignalsRaw) {
    return _cachedSignalModProps;
  }
  final out = <String>[];
  for (final line in parseSignalLines(raw)) {
    final p = line.pipe;
    if (p == null) continue;
    if (p.minProp case final m?) out.add(m);
    if (p.amtProp case final a?) out.add(a);
    if (p.phaseProp case final ph?) out.add(ph);
  }
  _cachedSignalsRaw = raw;
  _cachedSignalModProps = out;
  return out;
}

/// All card values for the selected layer, in the inspector's ids.
Map<String, double> layerTransform(WorkspaceController ws, int? id) {
  if (ws.inside case final m?) {
    if (id == null) {
      // No selection → stage values (layer 0).
      final at = drawnTime(ws);
      return {
        for (final (_, names) in m.cards(0))
          for (final n in names) InspectorKey.value(n): _onCard(ws, 0, n, at),
      };
    }
    final t = id, at = drawnTime(ws);
    // Adding 0 turns -0.0 into 0.0.
    double r1(double x) => (x * 10).roundToDouble() / 10 + 0;
    final rawSignals = m.word(t, 'signals');
    final modProps = <String>{
      for (final n in m.values(t))
        if (n.endsWith('_mod_amount') ||
            n.endsWith('_mod_min') ||
            n.endsWith('_mod_phase'))
          n,
      ..._signalModPropsOf(rawSignals),
    };
    return {
      // The depth in canvas points. A flat layer shows Flat.
      'depth': r1(m.bounds(t)?[7] ?? 0),
      for (final (_, names) in m.cards(t))
        for (final n in names) InspectorKey.value(n): _onCard(ws, t, n, at),
      for (final n in modProps) InspectorKey.value(n): _onCard(ws, t, n, at),
    };
  }
  return const {};
}

void _applySpeedStretch(
  WorkspaceController ws,
  Motolii m,
  int lead,
  List<int> peers,
  double speed,
) {
  if (ws.playing) ws.playing = false;
  final at = ws.frame / ws.composition.frameRate;
  m.beginUndoGroup();
  for (final id in [lead, ...peers]) {
    final hold = m.word(id, 'speed_hold');
    m.timeStretchLater(id, speed, hold.isEmpty ? 'start' : hold, at);
  }
  ws.after(
    m.endUndoGroup(),
    (done, why) => done ? ws.reread() : tellRefusal(ws, why),
  );
}

/// Writes values changed in the inspector. The engine has one form of change, a drag: drag_start, then drag_update with the numbers.
/// While the user is dragging ([live]) the value is only displayed. On release it becomes the document's, by the document's rules.
void writeNumbers(
  WorkspaceController ws,
  int? id,
  Map<String, double> changed, {
  required bool live,
  bool singleTarget = false,
}) {
  final m = ws.inside;
  if (m == null) return;
  final lead = id ?? 0;
  var t = lead;
  final flags = RowFlags(ws);
  final leadLocked = t > 0 && flags.isEffectivelyLocked(t);
  if (leadLocked) {
    if (singleTarget) return;
    final unlocked = activeInspectorPeers(ws, t);
    if (unlocked.isEmpty) return;
    t = unlocked.first;
  }
  final peers = singleTarget ? const <int>[] : activeInspectorPeers(ws, t);
  // A word chosen on one of the engine's own cards is written as that word.
  final said = {
    for (final e in changed.entries)
      if (InspectorKey.stripValue(e.key) case final prop?
          when m.words(lead, prop).isNotEmpty || m.words(t, prop).isNotEmpty)
        e.key: e.value,
  };
  if (said.isNotEmpty) {
    if (live) return;
    // One undo step, without waiting.
    m.beginUndoGroup();
    for (final e in said.entries) {
      final prop = InspectorKey.stripValue(e.key)!;
      final leadWays = m.words(lead, prop);
      final ways = leadWays.isNotEmpty ? leadWays : m.words(t, prop);
      for (final o in [t, ...peers]) {
        m.sayLater(o, prop, ways[e.value.round().clamp(0, ways.length - 1)]);
      }
    }
    ws.after(
      m.endUndoGroup(),
      (done, why) => tellRefusal(ws, done ? null : why),
    );
    changed = {
      for (final e in changed.entries)
        if (!said.containsKey(e.key)) e.key: e.value,
    };
    if (changed.isEmpty) return;
  }
  final speedKey = InspectorKey.value('speed');
  if (changed[speedKey] case final speed? when t > 0) {
    // Speed stretches every selected layer in time around its hold point. Applies on release only.
    changed = {...changed}..remove(speedKey);
    if (!live) _applySpeedStretch(ws, m, t, peers, speed);
    if (changed.isEmpty) return;
  }
  final now = ws.frame / ws.composition.frameRate,
      also = peers,
      op = multiEditOpOf(ws);
  ws.live.scrubbing.value = live;
  if ((also.isNotEmpty || leadLocked) && op == MultiEditOp.set) {
    String? why;
    var hasAny = false;
    final targets = [t, ...also];
    final perTarget = <int, Map<String, double>>{};
    for (final e in changed.entries) {
      final prop = InspectorKey.stripValue(e.key);
      if (prop == null) {
        why ??= 'the document has no ${e.key}: ';
        continue;
      }
      final isThing = m.shown(prop)?.look == 'thing';
      final leadThing = isThing ? _asDocument(ws, lead, e.key, e.value) : null;
      for (final target in targets) {
        final to = isThing
            ? leadThing
            : _asDocument(ws, target, e.key, e.value);
        if (to == null) continue;
        if (isThing && to.$2.round() == target) continue;
        if ((!leadLocked && target == t) ||
            m.value(target, to.$1, now) != null) {
          (perTarget[target] ??= <String, double>{})[to.$1] = to.$2;
          hasAny = true;
        }
      }
    }
    Iterable<int> writeAll(Motolii m) {
      for (final target in targets) {
        final values = perTarget[target];
        if (values != null && values.isNotEmpty) {
          LiveEdit.queueAtomicDrag(m, target, values);
        }
      }
      return targets;
    }

    if (live) {
      if (ws.playing) ws.playing = false;
      if (hasAny) ws.live.move(writeAll);
      if (why != null) tellRefusal(ws, why);
    } else {
      ws.live.done(
        hasAny ? writeAll : null,
        (no) => tellRefusal(ws, why ?? no),
      );
    }
    return;
  }
  final dragged =
      ws.live.carriedLayer == t &&
      (!live || listEquals(ws.live.carriedPeers, also));
  if (!dragged) {
    // The drag starts once through LiveEdit so Esc/cancel/project-switch all share one owner.
    if (ws.live.isCarry) ws.live.letGo(keep: true);
    if (ws.live.isOpen) ws.live.done();
    // Under MultiEditOp.delta, live drags hold all multi-selected peers in engine memory so
    // every selected layer moves by the same relative delta; settled typed edits apply the
    // same relative delta below.
    ws.live.hold(t, scrub: live, peers: live ? also : const []);
  } else {
    ws.live.scrubbing.value = live;
  }
  String? why;
  final carried = <String, double>{};
  final leadStart = <String, double>{};
  for (final e in changed.entries) {
    final prop = InspectorKey.stripValue(e.key);
    final fact = prop == null ? null : shownFactOf(ws, prop);
    var skipLockedProp = false;
    (String, double)? to;
    if (leadLocked && prop != null) {
      final curT = m.value(t, prop, now);
      if (curT == null) {
        skipLockedProp = true;
      } else if (fact?.look == 'thing') {
        final resolved = _asDocument(ws, lead, e.key, e.value);
        if (resolved != null && resolved.$2.round() != t) {
          to = resolved;
        } else {
          skipLockedProp = true;
        }
      } else if (fact?.look == 'onoff') {
        to = _asDocument(ws, t, e.key, e.value);
      } else {
        // Compute relative delta from the locked lead so unlocked peers shift rather than warp.
        final leadTarget = _asDocument(ws, lead, e.key, e.value);
        if (leadTarget != null) {
          final leadBase = m.value(lead, prop, now) ?? leadTarget.$2;
          final (kl, _) = m.reading(lead, prop);
          final (kt, _) = m.reading(t, prop);
          final ratio = (kt.isFinite && kt.abs() > 1e-9 && kl.isFinite)
              ? (kl / kt)
              : 1.0;
          final deltaDoc = (leadTarget.$2 - leadBase) * ratio;
          final tBase = ws.live.carryStart[prop] ??= curT;
          to = (
            prop,
            multiEditPeerValue(
              op: MultiEditOp.delta,
              peerCurrent: tBase,
              oldLead: 0,
              newLead: deltaDoc,
              range: m.range(t, prop),
              open: fact?.open ?? false,
            ),
          );
        }
      }
    } else {
      to = _asDocument(ws, t, e.key, e.value);
    }
    if (to != null) {
      final base = ws.live.carryStart[to.$1] ??=
          m.value(t, to.$1, now) ?? to.$2;
      leadStart[to.$1] = base;
      carried[to.$1] = to.$2;
      if (live) {
        if (!ws.live.update(to.$1, to.$2)) why ??= m.error;
      } else {
        // Keep settled commits on the FIFO later queue so drag_start / drag_update / drag_end stay ordered.
        ws.live.updateLater(to.$1, to.$2);
      }
    } else if (!skipLockedProp) {
      // A property the document has no value for reports that, instead of silently keeping the number.
      why ??= 'the document has no ${e.key}: ';
    }
  }
  if (live) {
    // Changing a value stops playback, so the change applies at one time.
    if (ws.playing) ws.playing = false;
    if (why != null) tellRefusal(ws, why);
  } else {
    // A live drag already held all peers in engine memory; letGo commits every member as one undo step.
    if (dragged || also.isEmpty) {
      ws.live.letGo(
        keep: true,
        then: (done, no) => tellRefusal(ws, why ?? (done ? null : no)),
      );
      return;
    }
    ws.live.commitCarryBatch((m) {
      for (final o in also) {
        final peerValues = <String, double>{};
        for (final MapEntry(:key, :value) in carried.entries) {
          final peerCur = m.value(o, key, now);
          if (peerCur == null) continue;
          final fact = shownFactOf(ws, key);
          if (fact?.look == 'thing') {
            if (value.round() != o) peerValues[key] = value;
          } else if (fact?.look == 'onoff') {
            peerValues[key] = value;
          } else {
            peerValues[key] = multiEditPeerValue(
              op: MultiEditOp.delta,
              peerCurrent: peerCur,
              oldLead: leadStart[key] ?? value,
              newLead: value,
              range: m.range(o, key),
              open: fact?.open ?? false,
            );
          }
        }
        if (peerValues.isNotEmpty) {
          LiveEdit.queueAtomicDrag(m, o, peerValues);
        }
      }
    }, then: (done, no) => tellRefusal(ws, why ?? (done ? null : no)));
  }
}

/// Applies only the per-property changes between [oldLead] and [newLead] onto
/// [peerExisting] so unrelated signal pipes on other selected layers survive.
String mergeSignalsDiff(String oldLead, String newLead, String peerExisting) {
  Map<String, List<String>> groupByProp(String raw) {
    final map = <String, List<String>>{};
    for (final line in raw.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final sp = trimmed.indexOf(' ');
      final prop = sp < 0 ? trimmed : trimmed.substring(0, sp);
      (map[prop] ??= <String>[]).add(trimmed);
    }
    return map;
  }

  final oldMap = groupByProp(oldLead);
  final newMap = groupByProp(newLead);
  final touched = <String>{};
  for (final prop in {...oldMap.keys, ...newMap.keys}) {
    final a = oldMap[prop] ?? const <String>[];
    final b = newMap[prop] ?? const <String>[];
    var same = a.length == b.length;
    for (var i = 0; same && i < a.length; i++) {
      same = a[i] == b[i];
    }
    if (!same) touched.add(prop);
  }
  if (touched.isEmpty) return peerExisting;

  final out = <String>[];
  for (final line in peerExisting.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final sp = trimmed.indexOf(' ');
    final prop = sp < 0 ? trimmed : trimmed.substring(0, sp);
    if (!touched.contains(prop)) out.add(trimmed);
  }
  for (final prop in touched) {
    if (newMap[prop] case final lines?) out.addAll(lines);
  }
  return out.join('\n');
}

/// Writes words to the document. While [live], held in engine memory (zero SQLite writes);
/// on release, committed as one undo step via drag_end.
bool writeWords(
  WorkspaceController ws,
  int? id,
  Map<String, String> changed, {
  bool live = false,
  bool singleTarget = false,
}) {
  final m = ws.inside;
  if (m == null) return false;
  var t = id ?? 0;
  final flags = RowFlags(ws);
  final also = singleTarget ? const <int>[] : activeInspectorPeers(ws, t);
  if (t > 0 && flags.isEffectivelyLocked(t)) {
    if (also.isEmpty) return false;
    t = also.first;
  }
  final peers = singleTarget ? const <int>[] : activeInspectorPeers(ws, t);
  final hasSignals = changed.keys.any(
    (k) => InspectorKey.stripValue(k) == 'signals',
  );
  final wasDragging = ws.live.carriedLayer == t;
  if (live) {
    if (!wasDragging) {
      if (ws.live.isCarry) ws.live.letGo(keep: true);
      if (ws.live.isOpen) ws.live.done();
      // Live previewing `signals` stays on the lead layer so peer pipes are not overwritten.
      ws.live.hold(t, scrub: true, peers: hasSignals ? const [] : peers);
    }
    for (final e in changed.entries) {
      if (InspectorKey.stripValue(e.key) case final prop?) {
        ws.live.updateWord(prop, e.value);
      }
    }
    return true;
  }
  if (wasDragging && !hasSignals) {
    for (final e in changed.entries) {
      if (InspectorKey.stripValue(e.key) case final prop?) {
        ws.live.updateWord(prop, e.value);
      }
    }
    ws.live.letGo(
      keep: true,
      then: (done, why) => tellRefusal(ws, done ? null : why),
    );
    return true;
  }
  if (wasDragging && hasSignals) {
    // Discard lead-only hover preview before writing merged per-layer signals.
    ws.live.cancel();
  }
  if (ws.playing) ws.playing = false;
  final targets = [t, ...peers];
  final oldLeadSignals = hasSignals ? m.word(t, 'signals') : '';
  Iterable<int> say(Motolii m) {
    for (final target in targets) {
      for (final e in changed.entries) {
        if (InspectorKey.stripValue(e.key) case final prop?) {
          final value = (prop == 'signals' && target != t)
              ? mergeSignalsDiff(
                  oldLeadSignals,
                  e.value,
                  m.word(target, 'signals'),
                )
              : e.value;
          m.sayLater(target, prop, value);
        }
      }
    }
    return targets;
  }

  ws.live.done(say, (why) => tellRefusal(ws, why));
  return true;
}

/// Shows a refusal in the top bar. Must be read immediately: each engine call forgets the last error.
void tellRefusal(WorkspaceController ws, String? why) {
  if (why != null && why.isNotEmpty) {
    ws.notice = 'Not taken: ${why.split(':').first}';
  } else if (why == null && (ws.notice?.startsWith('Not taken') ?? false)) {
    ws.notice = null;
  }
}

/// Pre-signal Base(t) value in inspector display units for a property modulated by active numeric `signals` pipes, or null.
double? signalBaseOf(WorkspaceController ws, int layer, String prop) {
  final m = ws.inside;
  if (m == null) return null;
  final raw = m.baseValue(layer, prop, drawnTime(ws));
  return raw == null ? null : shownNumber(ws, layer, prop, raw);
}

/// The selected layer's word values in the inspector's ids.
Map<String, String> inspectorWords(WorkspaceController ws, int? id) {
  final m = ws.inside, t = id ?? 0;
  if (m == null) return const {};
  return {
    ..._cardColors(ws, t, drawnTime(ws)),
    // Which light it is (sun, point, spot). The Light card draws it that way.
    if (m.word(t, 'kind') == 'light') 'light': m.word(t, 'file'),
    // Letters the font lacks, which are drawn in another font. Shown under the text.
    if (m.word(t, 'kind') == 'text') 'lacks': _lacks(ws, t),
    // The shape type (rect, polygon, star, …) so the Paths preview matches the engine's rendering.
    'shape': m.word(t, 'shape'),
    // Universal per-property signal pipes for every layer including Stage (0).
    InspectorKey.value('signals'): m.word(t, 'signals'),
  };
}

/// Missing-glyph message for a text layer, or ''.
String _lacks(WorkspaceController ws, int t) {
  final m = ws.inside!;
  final file = m.whole(m.word(t, 'file')), words = m.word(t, 'text');
  // With no text, the font's own name is checked, as the engine sets it.
  final (lacks, instead) = m.fontLacks(
    file,
    words.isEmpty
        ? file.split('/').last.replaceFirst(RegExp(r'\.[^.]*$'), '')
        : words,
  );
  if (lacks.isEmpty) return '';
  return instead.isEmpty
      ? 'Not in this font: $lacks. No font here has them all: they are left out'
      : 'Not in this font: $lacks. Shown in ${instead.split('/').last.replaceFirst(RegExp(r'\.[^.]*$'), '')}';
}

/// Card values formatted for display. A value with no text shows a dash.
Map<String, String> _cardColors(
  WorkspaceController ws,
  int t, [
  double at = 0,
]) {
  final m = ws.inside!;
  return {
    // Effect colour: three separate xyz numbers shown as one #RRGGBB.
    for (final (_, names) in layerCardsOf(ws, t))
      for (final n in names)
        if (colourBaseOf(ws, n, names) case final base?)
          InspectorKey.value(base): hexOfRgbFloats(
            m.value(t, '${base}_x', at) ?? 0,
            m.value(t, '${base}_y', at) ?? 0,
            m.value(t, '${base}_z', at) ?? 0,
          ),
    for (final (_, names) in layerCardsOf(ws, t))
      for (final n in names)
        if (m.words(t, n).isEmpty && m.range(t, n) == null)
          // Gradient stops shown by colour only (without position).
          InspectorKey.value(n): shownFactOf(ws, n)?.look == 'words'
              ? (m.keyTimes(t, n).isNotEmpty
                    ? m.wordAt(t, n, at)
                    : m.word(t, n))
              : m.word(t, n).isEmpty || m.word(t, n) == 'none'
              ? '—'
              : shownFactOf(ws, n)?.look == 'file'
              ? m.word(t, n).split('/').last
              : shownFactOf(ws, n)?.look == 'numbers'
              ? m.word(t, n)
              : m
                    .word(t, n)
                    .split(' ')
                    .map((w) => w.split('@').first)
                    .where((c) => c.isNotEmpty)
                    .map(
                      (c) => colorOfHex(c) != null
                          ? '#${(c.startsWith('#') ? c.substring(1) : c).toUpperCase()}'
                          : c.replaceRange(0, 1, c[0].toUpperCase()),
                    )
                    .join(' '),
  };
}

/// A card value in inspector units: layer refs → list position, words → index, numbers → display scale.
double _onCard(WorkspaceController ws, int t, String n, double at) {
  final m = ws.inside!;
  // Read from the stage snapshot so a drag-in-progress is included.
  final seen =
      const {
        'x',
        'y',
        'z',
        'rotate',
        'scale_x',
        'scale_y',
        'opacity',
      }.contains(n)
      ? m.shows(t, n, at)
      : null;
  if (seen != null) {
    // Use the displayed value (includes drags and relations).
    return shownNumber(ws, t, n, seen.$1);
  }
  if (shownFactOf(ws, n)?.look == 'thing') {
    final stored = (m.value(t, n, at) ?? 0).round();
    final others = otherLayers(ws, t).values.toList();
    if (isEndImageParam(n)) {
      if (stored < 0) return 1.0;
      if (stored == 0) return 0.0;
      final pos = others.indexOf(stored);
      return (pos >= 0 ? pos + 2 : 0).toDouble();
    }
    if (stored > 0 && !others.contains(stored)) return -1.0;
    return (others.indexOf(stored) + 1).toDouble();
  }
  return m.words(t, n).isEmpty
      ? shownNumber(ws, t, n, m.value(t, n, at) ?? 0)
      : math.max(0, m.words(t, n).indexOf(m.word(t, n))).toDouble();
}
