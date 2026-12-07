// Calls that change the document or the preview.
import 'dart:ffi';

import 'package:flutter/foundation.dart' show setEquals;

import 'package:ffi/ffi.dart';

import 'package:motolii/bridge/motolii.dart';

extension MotoliiWrites on Motolii {
  /// Renders the preview pane. [w] of 0 turns it off.
  int desk(int w, int h, double x, double y, double scale, double point) =>
      later('desk', word: '$w $h $x $y $scale $point');

  /// Tells the engine which layer is selected and hovered (0 = none).
  void pick(int layer, int hover) =>
      later('pick', layer: layer, number: hover.toDouble());

  /// Subscribes to the animated values of [layers]. Only re-sent when the set changes.
  void subscribe(Set<int> layers) {
    if (setEquals(layers, watched)) return;
    watched = layers;
    later('watch', word: layers.join(' '));
  }

  /// Writes the current preview as a PNG.
  bool still(String png) =>
      !isClosed &&
      withStrings([png], (s) => bindings.motolii_still(handle, s[0])) != 0;

  /// Stores a poster frame in the project and writes it to [png].
  bool poster(String png) =>
      !isClosed &&
      withStrings([png], (s) => bindings.motolii_poster(handle, s[0])) != 0;

  /// Copies the project and its media into [folder]. Returns file count, or -1 on failure.
  int pack(String folder, String name) => isClosed
      ? -1
      : withStrings([
          folder,
          name,
        ], (s) => bindings.motolii_pack(handle, s[0], s[1]));

  bool play(bool on) =>
      !isClosed && bindings.motolii_play(handle, on ? 1 : 0) != 0;

  bool at(double seconds) =>
      !isClosed && bindings.motolii_at(handle, seconds) != 0;

  /// Evaluates an arithmetic expression. Returns null if invalid.
  double? workOut(String sum) => isClosed
      ? null
      : withStrings([sum], (s) {
          final out = malloc<Double>();
          try {
            return bindings.motolii_work_out(handle, s[0], out) != 0
                ? out.value
                : null;
          } finally {
            malloc.free(out);
          }
        });

  /// Adds a layer. Returns its number, or 0 on failure.
  int add(String kind, String file) => isClosed
      ? 0
      : tookSnapshots(
          withStrings([
            kind,
            file,
          ], (s) => bindings.motolii_add(handle, s[0], s[1])),
        );

  bool remove(int layer) =>
      !isClosed && tookSnapshots(bindings.motolii_remove(handle, layer) != 0);

  bool set(int layer, String name, double number) =>
      !isClosed &&
      tookSnapshots(
        withStrings([
              name,
            ], (s) => bindings.motolii_set(handle, layer, s[0], number)) !=
            0,
      );

  bool say(int layer, String name, String word) =>
      !isClosed &&
      tookSnapshots(
        withStrings([
              name,
              word,
            ], (s) => bindings.motolii_say(handle, layer, s[0], s[1])) !=
            0,
      );

  bool key(int layer, String name, double at, double number) =>
      !isClosed &&
      tookSnapshots(
        withStrings([
              name,
            ], (s) => bindings.motolii_key(handle, layer, s[0], at, number)) !=
            0,
      );

  bool keyWord(
    int layer,
    String name,
    double at,
    String word, {
    String easing = '',
  }) =>
      !isClosed &&
      tookSnapshots(
        withStrings(
              [name, word, easing],
              (s) => bindings.motolii_key_word(
                handle,
                layer,
                s[0],
                at,
                s[1],
                easing.isEmpty ? nullptr : s[2],
              ),
            ) !=
            0,
      );

  String wordAt(int layer, String name, double at) => isClosed
      ? ''
      : withStrings([name], (s) {
          final p = bindings.motolii_word_at(handle, layer, s[0], at);
          return p == nullptr ? '' : p.toDartString();
        });

  String sample(int layer, String name, double at) => isClosed
      ? ''
      : withStrings([name], (s) {
          final p = bindings.motolii_sample(handle, layer, s[0], at);
          return p == nullptr ? '' : p.toDartString();
        });

  /// While on, every changed value gets a keyframe at the current time.
  void keying(bool on) {
    if (!isClosed) bindings.motolii_keying(handle, on ? 1 : 0);
  }

  bool get keyingNow => !isClosed && bindings.motolii_keying(handle, -1) != 0;

  /// Starts a drag on [layer] (and any companion [peers] moving together in real time).
  /// All held changes commit as one undo step on [dragEnd].
  int dragStart(int layer, {Iterable<int> peers = const []}) {
    final others = [
      for (final id in peers)
        if (id != layer && id > 0) id,
    ];
    return later(
      'drag_start',
      layer: layer,
      word: others.isEmpty ? '' : others.join(' '),
    );
  }

  /// Starts a drag on [layer] (and any companion [peers] moving together in real time).
  void take(int layer, {Iterable<int> peers = const []}) {
    dragStart(layer, peers: peers);
  }

  /// Starts a multi-layer bar time-shift drag in memory (single undo step on [dragEnd]).
  int dragStartBars(Iterable<int> layers) =>
      later('drag_start', word: layers.join(' '));

  /// Starts a multi-layer bar time-shift drag in memory.
  void takeBars(Iterable<int> layers) {
    dragStartBars(layers);
  }

  /// Updates the drag asynchronously on the render thread via `posted()` (coalesced on the same FIFO queue as `later`).
  /// Supports 2D `(a, b)` coordinates and live snapshot updates; use [dragUpdateLater] when a ticketed batch step is needed.
  bool dragUpdate(String by, double a, [double b = 0]) =>
      !isClosed &&
      withStrings([
            by,
          ], (s) => bindings.motolii_drag_update(handle, s[0], a, b)) !=
          0;

  /// Queues a non-coalesced ticketed `drag_update` step (e.g. `effect`, `keys`, `say:<prop>`, or batched `bar`).
  int dragUpdateLater(String name, {String word = '', double number = 0}) =>
      later('drag_update', name: name, word: word, number: number);

  /// Updates the coalesced in-memory keyframe time remap overlay (empty clears it).
  bool dragKeys(String spec) => dragUpdate('keys:$spec', 0);

  /// Queues a ticketed FIFO keyframe time remap overlay update (empty clears it inside an undo batch).
  int dragUpdateKeys(String spec) => dragUpdateLater('keys', word: spec);

  /// Updates a word/color property in memory on the held layer (coalesced via `posted`, zero SQLite writes until [dragEnd]).
  bool dragUpdateWord(String prop, String word) =>
      dragUpdate('say:$prop=$word', 0);

  /// Finishes the active drag, committing it when [keep] is true or discarding it when false.
  int dragEnd({bool keep = true}) => later('drag_end', number: keep ? 1 : 0);

  /// Opens a queued undo transaction; every `later` write until [endUndoGroup] commits as one undo step.
  int beginUndoGroup() => later('together', number: 1);

  /// Commits the open queued undo transaction opened by [beginUndoGroup].
  int endUndoGroup() => later('together', number: 0);

  /// Rolls back the open queued undo transaction opened by [beginUndoGroup].
  int cancelUndoGroup() => later('together', number: -1);

  /// Queues a numeric property write on [layer] (`-1` targets the layer just added, `0` is the stage).
  int setLater(int layer, String name, double number, {String word = ''}) =>
      later('set', layer: layer, name: name, word: word, number: number);

  /// Queues a word/string property write on [layer] (`-1` targets the layer just added, `0` is the stage).
  int sayLater(int layer, String name, String word) =>
      later('say', layer: layer, name: name, word: word);

  /// Queues adding a layer of [name] (optional kind) and [word] (file/shape/script).
  int addLater({String name = '', String word = ''}) =>
      later('add', name: name, word: word);

  /// Queues a keyframe value write on [layer] for [name].
  int keyLater(int layer, String name, {String word = '', double number = 0}) =>
      later('key', layer: layer, name: name, word: word, number: number);

  /// Queues adding a keyframe at [seconds] on [layer] for [name].
  int keyHereLater(int layer, String name, double seconds) =>
      later('key_here', layer: layer, name: name, number: seconds);

  /// Queues a `time_align` operation (e.g. `stagger`, `extend`, `playhead`, `playhead_end`).
  int timeAlignLater(String word, {double number = 0}) =>
      later('time_align', word: word, number: number);

  /// Queues a `time_stretch` operation on [layer] to [speed] about [hold] at [at] seconds.
  int timeStretchLater(int layer, double speed, String hold, double at) =>
      later('time_stretch', layer: layer, number: speed, word: '$hold $at');

  /// Queues reordering [layer] by [places] in the layer stack.
  int raiseLater(int layer, double places) =>
      later('raise', layer: layer, number: places);

  /// Queues adding, renaming, or removing (empty [name]) a timeline marker at [seconds].
  int markLater(double seconds, {String name = ''}) =>
      later('mark', number: seconds, word: name);

  /// Queues recolouring the timeline marker at [seconds] to [colour] (1-based).
  int markColourLater(double seconds, int colour) =>
      later('mark_colour', number: seconds, word: '$colour');

  /// Queues a live preview refresh for one [layer] (or full scene when `0`).
  int showLater({int layer = 0, bool keysOnly = false}) =>
      later(keysOnly ? 'show_keys' : 'show', layer: layer);

  /// Queues a live preview refresh for multiple [layers].
  int showLayersLater(Iterable<int> layers, {bool keysOnly = false}) => later(
    keysOnly ? 'show_keys_layers' : 'show_layers',
    word: layers.join(' '),
  );

  bool get looping => !isClosed && bindings.motolii_loop(handle, -1) != 0;

  set looping(bool on) {
    if (!isClosed) bindings.motolii_loop(handle, on ? 1 : 0);
  }

  /// Runs a recipe script as one undo step. Returns the new layer, or 0.
  int create(String script) => isClosed
      ? 0
      : tookSnapshots(
          withStrings([script], (s) => bindings.motolii_create(handle, s[0])),
        );

  /// Groups [changes] into one undo step.
  T together<T>(T Function() changes) {
    if (isClosed) return changes();
    bindings.motolii_together(handle, 1);
    try {
      return changes();
    } finally {
      if (!isClosed) bindings.motolii_together(handle, 0);
    }
  }

  /// Queues a change for the render thread. Returns a ticket; calls run in order.
  int later(
    String call, {
    int layer = 0,
    String name = '',
    String word = '',
    double number = 0,
  }) => isClosed
      ? 0
      : withStrings(
          [call, name, word],
          (s) =>
              bindings.motolii_later(handle, s[0], layer, s[1], s[2], number),
        );
}
