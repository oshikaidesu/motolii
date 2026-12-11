// What is applied to the canvas: effects on a layer, a canvas-sized shape or adjustment layer,
// and the presets and motions the shelf previews, applies and removes.
import 'dart:async';

import 'package:motolii/bridge/engine_paths.dart' show motoliiDir;
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/io/unique_name.dart' show firstFree;
import 'package:motolii/workspace/state/extensions/tiles/tile_review.dart';
import 'package:motolii/workspace/state/inspector/inspector_selection.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart' show RowFlags;

class _TryOnScrub {
  String? file;
  (String knob, double from, double to)? sweep;
  int lastMs = 0;
}

extension WorkspaceEffects on WorkspaceController {
  // Forwarders to the statics on WorkspaceController, so the extension can use the same names.
  static List<String> fxFiles(String fx) => WorkspaceController.fxFiles(fx);

  /// The effects on the selected layer effects on a layer, in the order the engine applies them.
  /// Effects always belong to a layer. A whole-canvas effect is an adjustment layer showing what is behind it.
  List<String> get screenFx {
    final t = selected;
    if (t == null) return const [];
    return fxFiles(inside?.word(t, 'fx') ?? '');
  }

  /// Every effect and motion file used by any layer in the document, so the shelf can mark them.
  /// The document carries its own files, as Suitcase's Font Sense keeps the fonts a document uses.
  Set<String> get fxUsed {
    final m = inside;
    if (m == null) return const {};
    return {
      for (final t in m.layers) ...[
        ...fxFiles(m.word(t, 'fx')),
        ...fxOf(t),
        if (m.word(t, 'script') case final s when s.isNotEmpty && s != 'none')
          s,
      ],
    };
  }

  /// Adds a shape as large as the canvas, selects it, and applies [also] to it, all as one undo step.
  void whole(String kind, [void Function(Motolii m)? also]) {
    final m = inside;
    if (m == null) return;
    m.beginUndoGroup();
    var made = 0;
    after(m.addLater(name: 'shape', word: kind), null, (t) => made = t);
    final comp = composition.size;
    m
      ..setLater(-1, 'size', comp.height / m.point)
      ..setLater(-1, 'wide', comp.width / comp.height);
    applyChosenInks(this, 'shape', kind);
    also?.call(m);
    after(m.endUndoGroup(), (done, _) {
      if (done && made > 0) select(made);
    });
  }

  /// Adds a canvas-sized layer filled with whatever is behind it, so its effects apply to everything below
  ///. [file] is an effect to put on it.
  void adjustment([String? file]) => whole('rect', (m) {
    m
      ..sayLater(-1, 'fill', 'behind')
      ..sayLater(-1, 'name', 'Copy Background');
    if (file != null) m.later('fx_file', layer: -1, word: file);
  });

  /// Adds effect [file] after the others on the selected layer(s), as one undo step.
  /// With no layer selected it creates a new adjustment layer carrying the effect, as Photoshop's Adjustments panel does.
  bool _screenAdd(String file) {
    _cancelTry();
    final m = inside, t = selected;
    if (m == null) return false;
    if (t == null) {
      adjustment(file);
      return true;
    }
    final targets = activeUnlockedTargets(this, t);
    if (targets.isEmpty) return false;
    if (targets.length == 1) {
      after(m.later('fx_file', layer: targets.first, word: file), _refused);
    } else {
      m.beginUndoGroup();
      for (final target in targets) {
        m.later('fx_file', layer: target, word: file);
      }
      after(m.endUndoGroup(), _refused);
    }
    return true;
  }

  /// Takes effect [file] off the selected layer(s), as one undo step, as the bin on its card does (doc_fx_out).
  bool screenOff(String file) {
    _cancelTry();
    final m = inside, t = selected;
    if (m == null || t == null) return false;
    final targets = activeUnlockedTargets(this, t);
    if (targets.isEmpty) return false;
    if (targets.length == 1) {
      after(m.later('fx_out', layer: targets.first, word: file), _refused);
    } else {
      m.beginUndoGroup();
      for (final target in targets) {
        m.later('fx_out', layer: target, word: file);
      }
      after(m.endUndoGroup(), _refused);
    }
    return true;
  }

  void _refused(bool done, String why) {
    if (!done && why.isNotEmpty) notice = 'Not taken: ${why.split(':').first}';
  }

  /// Adds effect [file] after the others on the selected layer. If it is already there, adds another copy
  /// ("Glow~2.fs", see doc_fx_duplicate).
  bool screenPut(String file) {
    final had = screenFx, dot = file.lastIndexOf('.');
    if (!had.contains(file)) return _screenAdd(file);
    if (dot <= 0) {
      notice = 'Not taken: this effect cannot be duplicated';
      return false;
    }
    return _screenAdd(
      firstFree(
        file,
        had.contains,
        (n) => '${file.substring(0, dot)}~$n${file.substring(dot)}',
      ),
    );
  }

  static final _tryTimers = Expando<Timer>('tryOnDebounce');
  static final _tryScrubs = Expando<_TryOnScrub>('tryOnScrub');

  _TryOnScrub get _scrub => _tryScrubs[this] ??= _TryOnScrub();

  void _cancelTryTimer() {
    _tryTimers[this]?.cancel();
    _tryTimers[this] = null;
    _scrub
      ..file = null
      ..sweep = null;
  }

  /// Cancels any pending hover-preview debounce timer and ends an active hover preview.
  void cancelTryOn() {
    _cancelTryTimer();
    live.endHover();
    trying = false;
  }

  void _cancelTry() => cancelTryOn();

  /// Previews effect [file] on the selected layer without changing the document.
  /// Debounced so sweeping across the shelf does not trigger shader compiles per tile.
  /// Also opens any Layer-2 discovered gate toggles ([TileReview.held]) and
  /// arms live horizontal scrubbing of the effect's primary PV knob via [tryOnScrub].
  void tryOn(String? file) {
    final m = inside, t = selected;
    if (m == null || file == null || t == null) {
      cancelTryOn();
      return;
    }
    // Keep any current hover preview alive during the 100ms debounce to avoid flicker between tiles.
    _cancelTryTimer();
    _tryTimers[this] = Timer(const Duration(milliseconds: 100), () {
      _tryTimers[this] = null;
      if (!identical(inside, m) || selected != t) {
        cancelTryOn();
        return;
      }
      final held = live.holdHover(
        t,
        onCancel: () {
          trying = false;
          _scrub
            ..file = null
            ..sweep = null;
        },
      );
      if (!held) return;
      trying = true;
      live.updateHover('effect', word: file);
      // Hold any empirically discovered gate switches active so gated effects
      // (e.g. JPEGCrush binary glitch) visibly preview on hover.
      for (final MapEntry(key: gateKnob, value: gateVal) in TileReview.held(
        motoliiDir,
        file,
      ).entries) {
        live.updateHover(gateKnob, number: gateVal);
      }
      _scrub
        ..file = file
        ..sweep = _resolvePreviewSweep(m, t, file)
        ..lastMs = 0;
    });
  }

  /// Live-scrubs the currently hover-previewed effect's primary PV showcase knob
  /// as the pointer glides horizontally across its shelf tile (`normX` in `0..1`).
  /// All edits stay inside the engine's in-memory drag hold and revert cleanly
  /// when the pointer leaves the tile (`tryOn(null)`).
  void tryOnScrub(String file, double normX) {
    final m = inside;
    final st = _scrub;
    if (!live.isHover || !trying || m == null || st.file != file) return;
    final sweep = st.sweep ??= _resolvePreviewSweep(m, selected ?? 0, file);
    if (sweep == null) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - st.lastMs < 32) return;
    st.lastMs = nowMs;
    final t = normX.clamp(0.0, 1.0);
    final value = sweep.$2 + (sweep.$3 - sweep.$2) * t;
    live.updateHover(sweep.$1, number: value);
  }

  static (String, double, double)? _resolvePreviewSweep(
    Motolii m,
    int layer,
    String file,
  ) {
    final best = TileReview.best(motoliiDir, file);
    if (best != null && best.$1 != '_time') return best;
    if (layer <= 0) return null;
    final weights = TileReview.weighed(motoliiDir, file);
    if (weights.isEmpty) return null;
    final ranked = [
      for (final MapEntry(:key, :value) in weights.entries)
        if (key != '_time' && value >= 4.0) (key, value),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    for (final (knob, _) in ranked) {
      final range = m.range(layer, knob);
      if (range == null) continue;
      final sh = m.shown(knob);
      if (sh?.look == 'onoff' || sh?.look == 'thing' || sh?.look == 'words') {
        continue;
      }
      final (lo, hi) = sh != null && sh.high > sh.low
          ? (sh.low, sh.high)
          : range;
      if ((hi - lo).abs() < 1e-6) continue;
      final def = m.value(layer, knob, 0) ?? lo;
      final isAngle = sh?.look == 'angle' || (lo <= -360 && hi >= 360);
      final to = isAngle
          ? (def + 180.0).clamp(lo, hi)
          : def +
                (((hi - def).abs() >= (def - lo).abs() ? hi : lo) - def) * 0.72;
      return (knob, def, to);
    }
    return null;
  }

  /// The motion of the selected layer: its script file, or '' for none.
  String get motion {
    final t = selected;
    final w = t == null ? '' : (inside?.word(t, 'script') ?? '');
    return w == 'none' ? '' : w;
  }

  /// Adds the shelf effect [name] to the selected layer with its default values, or removes it. Either is one undo step.
  /// With no layer selected it creates a canvas-sized layer carrying the effect
  /// puts a preset on a new solid when no layer is selected (scripting guide, Layer.applyPreset).
  void fxToggle(String name) {
    _cancelTry();
    final m = inside, t = selected;
    if (m == null) return;
    final fps = composition.frameRate;
    if (t == null) {
      return whole(
        'rect',
        (m) => m.later('effect', layer: -1, name: name, number: frame / fps),
      );
    }
    final flags = RowFlags(this);
    final rawTargets = many.length > 1 && many.contains(t)
        ? many.toList()
        : [t];
    final targets = [
      for (final id in rawTargets)
        if (!flags.isEffectivelyLocked(id)) id,
    ];
    if (targets.isEmpty) return;
    if (targets.length == 1) {
      after(
        m.later(
          'effect',
          layer: targets.first,
          name: name,
          number: frame / fps,
        ),
        _refused,
      );
    } else {
      m.beginUndoGroup();
      for (final target in targets) {
        m.later('effect', layer: target, name: name, number: frame / fps);
      }
      after(m.endUndoGroup(), _refused);
    }
  }

  /// Applies the saved preset [file] to the selected layer(s), or to a new canvas-sized layer when [newLayer] or none is selected.
  void lookPut(String file, {bool newLayer = false}) {
    _cancelTry();
    final m = inside, t = newLayer ? null : selected;
    if (m == null) return;
    if (t == null) {
      return whole(
        'rect',
        (m) => m.later('paste_style', layer: -1, word: file),
      );
    }
    final flags = RowFlags(this);
    final rawTargets = many.length > 1 && many.contains(t)
        ? many.toList()
        : [t];
    final targets = [
      for (final id in rawTargets)
        if (!flags.isEffectivelyLocked(id)) id,
    ];
    if (targets.isEmpty) return;
    if (targets.length == 1) {
      after(m.later('paste_style', layer: targets.first, word: file), _refused);
    } else {
      m.beginUndoGroup();
      for (final target in targets) {
        m.later('paste_style', layer: target, word: file);
      }
      after(m.endUndoGroup(), _refused);
    }
  }
}
