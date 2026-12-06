// The one gesture gateway. Every continuous drag — carry or live writes — goes through here, so the undo step has one
// owner and Escape / pointer loss / dispose all have one cancel path.
// 詳細: docs/design/live_updates.md
// Carry: the engine holds values in memory, updates are coalesced and cheap, one commit at release. Used by the stage
// (move, resize, rotate, crop), bar drag/trim/slip and depth.
// Live writes: each step writes to SQLite and `show`s the result. Used by keyframe slide, Ease, colours, inspector
// words and the transform pad.
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_writes.dart';

import 'package:motolii/workspace/state/workspace_controller.dart';

/// Writes into the document with [Motolii.later] and returns the layers it changed, to be shown at once.
typedef LiveWrites = Iterable<int> Function(Motolii m);

/// The gesture in progress (one at a time): [WorkspaceController.live].
class LiveEdit {
  LiveEdit(this.ws);
  final WorkspaceController ws;

  bool _open = false, _going = false, _carry = false, _keysOnly = false;
  int? _carriedLayer;
  List<int> _carriedPeers = const [];
  int _carryToken = 0;
  int _moveGen = 0;
  LiveWrites? _waiting;

  /// Starting values recorded at the beginning of a carry drag (for multi-select deltas).
  final carryStart = <String, double>{};

  /// True while a live-writes scrub (inspector slider, dial, colour, ease) is
  /// active, so the stage hides gizmos and selection chrome to keep the picture clear.
  final scrubbing = ValueNotifier<bool>(false);

  /// Whether a gesture's undo step is open.
  bool get isOpen => _open;

  /// Whether the open gesture is an in-memory carry drag.
  bool get isCarry => _carry;

  /// The layer currently held by a carry drag, or null when no carry is active.
  int? get carriedLayer => _carry ? _carriedLayer : null;

  /// Companion multi-selected layers held alongside [carriedLayer] during a carry drag.
  List<int> get carriedPeers => _carry ? _carriedPeers : const [];

  /// Monotonic token for the active carry drag, so delayed timers only close their own carry.
  int get carryToken => _carryToken;

  // ---- carry ------------------------------------------------

  /// Begins a carry-style drag on [layer] (plus any multi-selected [peers]).
  /// The engine holds every member in memory so all selected layers update live
  /// every frame without writing to SQLite until [letGo] commits one undo step.
  /// Pass [scrub] true for inspector/color scrubs so stage overlays stay quiet.
  void hold(int layer, {bool scrub = false, Iterable<int> peers = const []}) {
    if (ws.playing) ws.playing = false;
    final cleanPeers = [
      for (final id in peers)
        if (id != layer && id > 0) id,
    ];
    bool samePeers = cleanPeers.length == _carriedPeers.length;
    for (var i = 0; samePeers && i < cleanPeers.length; i++) {
      samePeers = cleanPeers[i] == _carriedPeers[i];
    }
    if (_carry && _carriedLayer == layer && samePeers) {
      if (scrub) scrubbing.value = true;
      return;
    }
    if (_carry) letGo(keep: true);
    if (_open) done();
    final m = ws.inside;
    if (m == null) return;
    m.take(layer, peers: cleanPeers);
    _open = true;
    _carry = true;
    _carriedLayer = layer;
    _carriedPeers = cleanPeers;
    _carryToken++;
    carryStart.clear();
    if (scrub) scrubbing.value = true;
  }

  /// Begins a multi-layer carry bar drag in memory; updates go through [Motolii.dragUpdate]('bar', deltaSeconds)
  /// and [letGo] commits every member's start and keyframes in one undo step.
  void holdBars(Iterable<int> layers) {
    if (ws.playing) ws.playing = false;
    if (_carry) letGo(keep: true);
    if (_open) done();
    final m = ws.inside;
    if (m == null) return;
    m.takeBars(layers);
    _open = true;
    _carry = true;
    _carriedLayer = null;
    _carriedPeers = const [];
    _carryToken++;
    carryStart.clear();
  }

  /// Sends a numeric value into the carry drag. [name] is the property name and [a] is its new value.
  /// Returns false when the engine refused the value (see [Motolii.error]).
  bool update(String name, double a, [double b = 0]) {
    assert(_carry, 'update is for carry gestures');
    return ws.inside?.dragUpdate(name, a, b) ?? false;
  }

  /// Queues a numeric carry update in FIFO order on the engine's `later` queue (for settled commits).
  void updateLater(String name, double a) {
    assert(_carry, 'updateLater is for carry gestures');
    ws.inside?.later('drag_update', name: name, number: a);
  }

  /// Sends a word/color value into the carry drag (held in memory; zero SQLite writes until [letGo]).
  void updateWord(String name, String word) {
    assert(_carry, 'updateWord is for carry gestures');
    ws.inside?.dragUpdateWord(name, word);
  }

  /// Ends the carry, keeping or discarding it. [then] hears the engine's answer.
  /// When [token] is given, only closes if that carry is still the active one.
  void letGo({
    bool keep = true,
    int? token,
    void Function(bool, String)? then,
  }) {
    if (!_carry || (token != null && token != _carryToken)) return;
    _open = false;
    _carry = false;
    _carriedLayer = null;
    _carriedPeers = const [];
    _carryToken++;
    carryStart.clear();
    scrubbing.value = false;
    final m = ws.inside;
    if (m != null) {
      ws.after(
        m.later('drag_end', number: keep ? 1 : 0),
        then ??
            (done, why) {
              if (!done && why.isNotEmpty) {
                ws.notice = 'Not taken: ${why.split(':').first}';
              }
            },
      );
    }
  }

  /// Closes any open carry state locally without sending `drag_end` (when the caller queues `drag_end` inside a group).
  void releaseLocal() {
    _open = false;
    _carry = false;
    _carriedLayer = null;
    _carriedPeers = const [];
    _carryToken++;
    carryStart.clear();
    scrubbing.value = false;
  }

  /// One-shot write of numeric [values] on [layer] as a single undo step via carry.
  void put(int layer, Map<String, double> values) {
    if (values.isEmpty || ws.inside == null) return;
    if (_carry) letGo(keep: true);
    if (_open) done();
    hold(layer);
    for (final MapEntry(:key, :value) in values.entries) {
      updateLater(key, value);
    }
    letGo(keep: true);
  }

  // ---- live writes ------------------------------------------

  /// Writes [writes] into the gesture's undo step, opening it at the first move, and shows the result.
  /// With [keysOnly] the engine skips the full rebuild and only re-evaluates the changed keyframes.
  void move(LiveWrites writes, {bool keysOnly = false}) {
    if (ws.playing) ws.playing = false;
    if (_carry) letGo(keep: true);
    final m = ws.inside;
    if (m == null) return;
    _keysOnly = keysOnly;
    if (_going) {
      _waiting = writes;
      return;
    }
    if (!_open) {
      m.later('together', number: 1);
      _open = true;
      scrubbing.value = true;
    }
    _going = true;
    var shown = 0;
    try {
      final layers = {...writes(m)};
      if (layers.length > 1) {
        final show = keysOnly ? 'show_keys_layers' : 'show_layers';
        shown = m.later(show, word: layers.join(' '));
      } else {
        final show = keysOnly ? 'show_keys' : 'show';
        for (final t in layers.ifEmpty(0)) {
          shown = m.later(show, layer: t);
        }
      }
    } catch (_) {
      _going = false;
      rethrow;
    }
    if (shown <= 0) {
      _going = false;
      return;
    }
    final gen = _moveGen;
    ws.after(shown, (_, _) {
      if (gen != _moveGen) return;
      _going = false;
      final next = _waiting;
      _waiting = null;
      if (next != null && _open) move(next, keysOnly: _keysOnly);
    });
  }

  /// Ends the gesture with [last] written, if given, as one undo step; a change with no gesture before it is a step
  /// of its own. [then] hears why the step was refused, or null when it was kept.
  void done([LiveWrites? last, void Function(String? why)? then]) {
    if (_carry) letGo(keep: true);
    final m = ws.inside;
    if (m == null) return;
    _moveGen++;
    _going = false;
    _waiting = null;
    if (!_open && last == null) return;
    if (!_open) m.later('together', number: 1);
    _open = false;
    scrubbing.value = false;
    last?.call(m);
    ws.after(m.later('together'), (done, why) => then?.call(done ? null : why));
  }

  // ---- common -----------------------------------------------

  /// Resets local gesture state without sending commands to the engine (used on project switch).
  void reset() {
    _moveGen++;
    _open = false;
    _going = false;
    _carry = false;
    _carriedLayer = null;
    _carriedPeers = const [];
    _keysOnly = false;
    _waiting = null;
    carryStart.clear();
    scrubbing.value = false;
  }

  /// Releases the scrubbing notifier when the workspace controller disposes.
  void dispose() => scrubbing.dispose();

  /// Takes the whole gesture back — carry or live writes — and returns whether there was one.
  bool cancel() {
    final m = ws.inside;
    _moveGen++;
    _going = false;
    _waiting = null;
    if (!_open || m == null) return false;
    if (_carry) {
      _open = false;
      _carry = false;
      _carriedLayer = null;
      _carriedPeers = const [];
      _going = false;
      carryStart.clear();
      scrubbing.value = false;
      ws.after(m.later('drag_end', number: 0));
      return true;
    }
    _open = false;
    _going = false;
    scrubbing.value = false;
    ws.after(m.later('together', number: -1));
    return true;
  }
}

extension on Set<int> {
  Iterable<int> ifEmpty(int t) => isEmpty ? [t] : this;
}

/// Monotonic token tracker for an in-flight async engine commit so late callbacks
/// from an older drag never clear or snap back a newer drag.
class PendingCommit {
  bool _pending = false;
  int _token = 0;

  bool get isPending => _pending;

  void reset() {
    _pending = false;
    _token++;
  }

  int start() {
    _pending = true;
    return ++_token;
  }

  bool finish(int token) {
    if (token != _token) return false;
    _pending = false;
    return true;
  }
}
