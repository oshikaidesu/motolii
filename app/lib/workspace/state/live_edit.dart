// The one gesture gateway. Every continuous drag — carry, keyframe overlay, or live writes — goes through here,
// so the undo step has one owner and Escape / pointer loss / dispose all share one cancel path.
// 詳細: docs/design/live_updates.md
// Carry: the engine holds values in memory, updates are coalesced and cheap, one commit at release. Used by the stage
// (move, resize, rotate, crop, camera), inspector/color scrubs, bar drag/trim/slip, and depth.
// Key overlay: coalesced in-memory keyframe time remap preview, committed atomically with overlay clear in one undo
// step. Used by timeline keyframe slide and stretch.
// Live writes: each step writes to SQLite and `show`s the result. Used by Ease curves and the transform pad.
import 'package:flutter/foundation.dart' show ValueNotifier, VoidCallback;
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_writes.dart';

import 'package:motolii/workspace/state/workspace_controller.dart';

/// Writes into the document with [Motolii.later] and returns the layers it changed, to be shown at once.
typedef LiveWrites = Iterable<int> Function(Motolii m);

/// The gesture in progress (one at a time): [WorkspaceController.live].
class LiveEdit {
  LiveEdit(this.ws);
  final WorkspaceController ws;

  bool _open = false,
      _going = false,
      _carry = false,
      _hover = false,
      _keyOverlay = false,
      _keysOnly = false;
  int? _carriedLayer;
  List<int> _carriedPeers = const [];
  int _carryToken = 0;
  int _moveGen = 0;
  LiveWrites? _waiting;
  VoidCallback? _onCancel;

  /// Starting values recorded at the beginning of a carry drag (for multi-select deltas).
  final carryStart = <String, double>{};

  /// True while a live-writes or inspector scrub (slider, dial, colour, ease) is
  /// active, so the stage hides gizmos and selection chrome to keep the picture clear.
  final scrubbing = ValueNotifier<bool>(false);

  /// Whether a gesture's undo step or preview is open.
  bool get isOpen => _open;

  /// Whether the open gesture is an in-memory carry drag.
  bool get isCarry => _carry;

  /// Whether an in-memory hover preview is open (never commits to the document).
  bool get isHover => _hover;

  /// Whether the open gesture is a timeline keyframe overlay drag.
  bool get isKeyOverlay => _keyOverlay;

  /// The layer currently held by a carry drag, or null when no carry is active.
  int? get carriedLayer => _carry ? _carriedLayer : null;

  /// Companion multi-selected layers held alongside [carriedLayer] during a carry drag.
  List<int> get carriedPeers => _carry ? _carriedPeers : const [];

  /// Monotonic token for the active carry drag, so delayed timers only close their own carry.
  int get carryToken => _carryToken;

  void _defaultRefusal(bool done, String why) {
    if (!done && why.isNotEmpty) {
      ws.notice = 'Not taken: ${why.split(':').first}';
    }
  }

  void _clearKeyOverlayIfOpen() {
    if (!_keyOverlay) return;
    _open = false;
    _keyOverlay = false;
    _onCancel = null;
    scrubbing.value = false;
    ws.inside?.dragKeys('');
  }

  /// Settles any active gesture (hover, carry, key overlay, or open live edit)
  /// cleanly before starting an unrelated interaction.
  void settle() => _settleActiveBeforeNewGesture();

  void _settleActiveBeforeNewGesture() {
    if (_hover) endHover();
    if (_carry) letGo(keep: true);
    _clearKeyOverlayIfOpen();
    if (_open) done();
  }

  // ---- carry ------------------------------------------------

  /// Begins a carry-style drag on [layer] (plus any multi-selected [peers]).
  /// The engine holds every member in memory so all selected layers update live
  /// every frame without writing to SQLite until [letGo] or [commitCarryBatch] commits one undo step.
  /// Pass [scrub] true for inspector/color scrubs so stage overlays stay quiet.
  void hold(
    int layer, {
    bool scrub = false,
    Iterable<int> peers = const [],
    VoidCallback? onCancel,
  }) {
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
      if (onCancel != null) _onCancel = onCancel;
      return;
    }
    _settleActiveBeforeNewGesture();
    final m = ws.inside;
    if (m == null) return;
    m.dragStart(layer, peers: cleanPeers);
    _open = true;
    _carry = true;
    _carriedLayer = layer;
    _carriedPeers = cleanPeers;
    _carryToken++;
    _onCancel = onCancel;
    carryStart.clear();
    if (scrub) scrubbing.value = true;
  }

  /// Begins a multi-layer carry bar drag in memory; updates go through [updateBarPart] / [update]
  /// and [letGo] or [commitCarryBatch] commits every member's start and keyframes in one undo step.
  void holdBars(Iterable<int> layers, {VoidCallback? onCancel}) {
    _settleActiveBeforeNewGesture();
    final m = ws.inside;
    if (m == null) return;
    m.dragStartBars(layers);
    _open = true;
    _carry = true;
    _carriedLayer = null;
    _carriedPeers = const [];
    _carryToken++;
    _onCancel = onCancel;
    carryStart.clear();
  }

  /// Sends a numeric value into the carry drag. [name] is the property/action name and [a]/[b] are its values.
  /// Returns false when no carry drag is active or the engine refused the value (see [Motolii.error]).
  bool update(String name, double a, [double b = 0]) {
    if (!_carry) return false;
    return ws.inside?.dragUpdate(name, a, b) ?? false;
  }

  /// Sets the held bar's absolute `(startSeconds, durationSeconds)` during head/tail trims.
  bool updateBarSpan(double startSeconds, double durationSeconds) =>
      update('span', startSeconds, durationSeconds);

  /// Updates multiple layers' absolute `(start, duration)` spans in memory (SSOT for
  /// both live stage preview and atomic `letGo` commit during multi-bar or group bulk trims).
  bool updateBarSpans(
    Map<int, ({double start, double duration, bool group})> spans,
  ) {
    if (!_carry) return false;
    final buf = StringBuffer('spans:');
    var first = true;
    for (final MapEntry(key: id, value: sp) in spans.entries) {
      if (!first) buf.write(' ');
      first = false;
      buf
        ..write(id)
        ..write(':')
        ..write(sp.start)
        ..write(':')
        ..write(sp.duration);
      if (sp.group) buf.write(':g');
    }
    return ws.inside?.dragUpdate(buf.toString(), 0, 0) ?? false;
  }

  /// Updates part [part] of a held bar (`head`, `tail`, `bar`, `begin`) by [seconds].
  bool updateBarPart(String part, double seconds) => update(part, seconds);

  /// Queues a numeric carry update in FIFO order on the engine's `later` queue (for settled commits).
  void updateLater(String name, double a) {
    if (!_carry) return;
    ws.inside?.dragUpdateLater(name, number: a);
  }

  /// Sends a word/color value into the carry drag (held in memory; zero SQLite writes until [letGo]).
  void updateWord(String name, String word) {
    if (!_carry) return;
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
    _onCancel = null;
    carryStart.clear();
    scrubbing.value = false;
    final m = ws.inside;
    if (m != null) {
      ws.after(m.dragEnd(keep: keep), then ?? _defaultRefusal);
    }
  }

  /// Ends an active carry drag and commits [extraWrites] (e.g. peer trims or multi-selected typed
  /// edits) atomically inside a single undo group.
  void commitCarryBatch(
    void Function(Motolii m) extraWrites, {
    void Function(bool done, String why)? then,
  }) {
    if (!_carry) return;
    _open = false;
    _carry = false;
    _carriedLayer = null;
    _carriedPeers = const [];
    _carryToken++;
    _onCancel = null;
    carryStart.clear();
    scrubbing.value = false;
    final m = ws.inside;
    if (m == null) return;
    m.beginUndoGroup();
    m.dragEnd(keep: true);
    extraWrites(m);
    ws.after(m.endUndoGroup(), then ?? _defaultRefusal);
  }

  /// One-shot write of numeric [values] on [layer] as a single undo step via carry.
  void put(int layer, Map<String, double> values) {
    if (values.isEmpty || ws.inside == null) return;
    _settleActiveBeforeNewGesture();
    hold(layer);
    for (final MapEntry(:key, :value) in values.entries) {
      updateLater(key, value);
    }
    letGo(keep: true);
  }

  /// Runs a settled multi-layer atomic drag batch inside one undo group, closing any active
  /// hover or carry gesture first. Returns the `endUndoGroup` ticket (or 0 when disconnected).
  int commitAtomicBatch(void Function(Motolii m) writes) {
    _settleActiveBeforeNewGesture();
    final m = ws.inside;
    if (m == null) return 0;
    m.beginUndoGroup();
    writes(m);
    return m.endUndoGroup();
  }

  /// Queues a settled per-layer carry write inside an already-open undo group
  /// (e.g. [commitCarryBatch] or [commitAtomicBatch]).
  static void queueAtomicDrag(
    Motolii m,
    int layer,
    Map<String, double> values,
  ) {
    if (values.isEmpty) return;
    m.dragStart(layer);
    for (final MapEntry(:key, :value) in values.entries) {
      m.dragUpdateLater(key, number: value);
    }
    m.dragEnd(keep: true);
  }

  // ---- hover preview ----------------------------------------

  /// Begins an in-memory hover preview on [layer] that never commits to the document.
  /// Returns false if a non-hover gesture is already active so hover never collides with a drag.
  bool holdHover(int layer, {VoidCallback? onCancel}) {
    if (_open && !_hover) return false;
    if (_hover) endHover();
    final m = ws.inside;
    if (m == null) return false;
    ws.after(m.dragStart(layer));
    _open = true;
    _hover = true;
    _onCancel = onCancel;
    return true;
  }

  /// Sends a ticketed update into the active hover preview (`effect` file or knob scrub).
  void updateHover(String name, {String word = '', double number = 0}) {
    if (!_hover) return;
    final m = ws.inside;
    if (m != null) {
      ws.after(m.dragUpdateLater(name, word: word, number: number));
    }
  }

  /// Discards any active hover preview (`drag_end(keep: false)`), never committing it.
  void endHover() {
    if (!_hover) return;
    final cb = _onCancel;
    _open = false;
    _hover = false;
    _onCancel = null;
    final m = ws.inside;
    if (m != null) ws.after(m.dragEnd(keep: false));
    cb?.call();
  }

  // ---- keyframe overlay -------------------------------------

  /// Begins an in-memory keyframe slide/stretch preview owned by [LiveEdit].
  void holdKeyOverlay({VoidCallback? onCancel}) {
    _settleActiveBeforeNewGesture();
    if (ws.inside == null) return;
    _open = true;
    _keyOverlay = true;
    _onCancel = onCancel;
  }

  /// Updates the coalesced in-memory keyframe remap overlay (`spec` empty clears preview).
  void updateKeyOverlay(String spec) {
    if (!_keyOverlay) return;
    ws.inside?.dragKeys(spec);
  }

  /// Commits keyframe moves/duplicates and clears the in-memory overlay atomically in one undo step.
  void commitKeyOverlay(LiveWrites writes, {void Function(String? why)? then}) {
    final m = ws.inside;
    _keyOverlay = false;
    _open = false;
    _onCancel = null;
    scrubbing.value = false;
    if (m == null) return;
    m.beginUndoGroup();
    writes(m);
    m.dragUpdateKeys('');
    ws.after(m.endUndoGroup(), (done, why) => then?.call(done ? null : why));
  }

  // ---- live writes ------------------------------------------

  /// Writes [writes] into the gesture's undo step, opening it at the first move, and shows the result.
  /// With [keysOnly] the engine skips the full rebuild and only re-evaluates the changed keyframes.
  void move(LiveWrites writes, {bool keysOnly = false}) {
    if (_hover) endHover();
    if (_carry) letGo(keep: true);
    _clearKeyOverlayIfOpen();
    final m = ws.inside;
    if (m == null) return;
    _keysOnly = keysOnly;
    if (_going) {
      _waiting = writes;
      return;
    }
    if (!_open) {
      m.beginUndoGroup();
      _open = true;
      scrubbing.value = true;
    }
    _going = true;
    var shown = 0;
    try {
      final layers = {...writes(m)};
      if (layers.length > 1) {
        shown = m.showLayersLater(layers, keysOnly: keysOnly);
      } else {
        for (final t in layers.ifEmpty(0)) {
          shown = m.showLater(layer: t, keysOnly: keysOnly);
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
    if (_hover) endHover();
    if (_carry) letGo(keep: true);
    _clearKeyOverlayIfOpen();
    final m = ws.inside;
    if (m == null) {
      reset();
      return;
    }
    _moveGen++;
    _going = false;
    final effectiveLast = last ?? _waiting;
    _waiting = null;
    carryStart.clear();
    if (!_open && effectiveLast == null) return;
    if (!_open) m.beginUndoGroup();
    _open = false;
    _onCancel = null;
    scrubbing.value = false;
    effectiveLast?.call(m);
    ws.after(m.endUndoGroup(), (done, why) => then?.call(done ? null : why));
  }

  // ---- common -----------------------------------------------

  /// Resets local gesture state without sending commands to the engine (used on project switch).
  void reset() {
    _moveGen++;
    _open = false;
    _going = false;
    _carry = false;
    _hover = false;
    _keyOverlay = false;
    _carriedLayer = null;
    _carriedPeers = const [];
    _keysOnly = false;
    _waiting = null;
    _onCancel = null;
    carryStart.clear();
    scrubbing.value = false;
  }

  /// Releases the scrubbing notifier when the workspace controller disposes.
  void dispose() => scrubbing.dispose();

  /// Takes the whole gesture back — carry, keyframe overlay, or live writes — and returns whether there was one.
  bool cancel() {
    final m = ws.inside;
    _moveGen++;
    _going = false;
    _waiting = null;
    if (m == null) {
      final was = _open;
      reset();
      return was;
    }
    if (!_open) return false;
    final cb = _onCancel;
    _onCancel = null;
    if (_hover) {
      _open = false;
      _hover = false;
      ws.after(m.dragEnd(keep: false));
      cb?.call();
      return true;
    }
    if (_keyOverlay) {
      _open = false;
      _keyOverlay = false;
      scrubbing.value = false;
      m.dragKeys('');
      cb?.call();
      return true;
    }
    if (_carry) {
      _open = false;
      _carry = false;
      _carriedLayer = null;
      _carriedPeers = const [];
      _carryToken++;
      carryStart.clear();
      scrubbing.value = false;
      ws.after(m.dragEnd(keep: false));
      cb?.call();
      return true;
    }
    _open = false;
    carryStart.clear();
    scrubbing.value = false;
    ws.after(m.cancelUndoGroup());
    cb?.call();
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
