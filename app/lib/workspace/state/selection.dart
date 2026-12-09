// What the user has selected (Selection): a layer, several layers together, keyframes, stretches between keyframes,
// and the property a picked colour is written to.
import 'package:flutter/foundation.dart' show VoidCallback;

import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/workspace/state/project_reader.dart'
    show CompositionSettings;
import 'package:motolii/workspace/state/layer.dart';

/// What is selected in the window: one layer, the layers selected together, keyframes and stretches between keyframes.
class Selection {
  /// Creates an empty selection.
  /// [onChanged] is called after every change. [onLayerSelected] is called when a call selects a layer (alone, or
  /// through its keyframe or its stretch), before [onChanged]. [onStretchSelected] is called after [onChanged] when a
  /// stretch was found and selected.
  Selection({
    required this._engine,
    required this._layers,
    required this._composition,
    required this._onChanged,
    required this._onLayerSelected,
    required this._onStretchSelected,
  });

  final Motolii? Function() _engine;
  final List<Layer> Function() _layers;
  final CompositionSettings _composition;
  final VoidCallback _onChanged, _onLayerSelected, _onStretchSelected;

  int? _selected; // Nothing is selected when a document opens.

  /// The id of the selected layer, or null when none is.
  int? get selected => _selected;

  /// The selected layer, or null when none is.
  Layer? get layer => _layers().where((l) => l.id == _selected).firstOrNull;

  /// The layers selected together, outlined in the preview. A relation is made of them. Selecting one layer clears them.
  final many = <int>{};

  /// The layer the last click picked, which a Shift-click's range starts from (see pickOnClick). Null after a plain selection.
  int? lead;

  /// Whether [many] were picked one by one, so that the first leads. A box selection has no order.
  bool manyInOrder = false;
  final _keys = <SelectedKeyframe>{};

  /// The selected keyframes.
  Set<SelectedKeyframe> get keys => _keys;

  /// The keyframe a Shift-click range starts from (see pickOnClick).
  SelectedKeyframe? keyLead;

  final _stretches = <StretchPicked>{};

  /// The selected stretches between keyframes.
  Set<StretchPicked> get stretches => _stretches;

  /// The stretch a Shift-click range starts from (see pickOnClick).
  StretchPicked? stretchLead;

  /// The first selected stretch, for single-stretch consumers.
  StretchPicked? get stretch => _stretches.firstOrNull;

  void _clearTimeItems() {
    _keys.clear();
    keyLead = null;
    _stretches.clear();
    stretchLead = null;
  }

  /// Replaces the exclusive time-item selection (either keyframes or stretches, never both at once).
  void _setTimeItems({
    Iterable<SelectedKeyframe>? keys,
    SelectedKeyframe? keyLead,
    Iterable<StretchPicked>? stretches,
    StretchPicked? stretchLead,
  }) {
    _clearTimeItems();
    if (keys != null) {
      _keys.addAll(keys);
      this.keyLead = keyLead ?? (_keys.isEmpty ? null : _keys.last);
    } else if (stretches != null) {
      _stretches.addAll(stretches);
      this.stretchLead =
          stretchLead ?? (_stretches.isEmpty ? null : _stretches.last);
    }
  }

  /// Monotonic counter bumped on every selection mutation so observers detect
  /// peer swaps even when lead id and selection count stay unchanged.
  int revision = 0;

  void _notifyChanged() {
    revision++;
    _onChanged();
  }

  /// Selects the layer [id], or clears the selection when null.
  void select(int? id) {
    if (id == _selected &&
        many.isEmpty &&
        _keys.isEmpty &&
        _stretches.isEmpty) {
      return;
    }
    _selected = id;
    many.clear();
    lead = null;
    _aim = null;
    _clearTimeItems();
    _onLayerSelected();
    _notifyChanged();
  }

  /// Selects several layers. With [inOrder] the first one leads.
  void pickMany(Iterable<int> ids, {bool inOrder = false, int? lead}) {
    many
      ..clear()
      ..addAll(ids);
    manyInOrder = many.isNotEmpty && inOrder;
    this.lead = many.isEmpty ? null : lead;
    _clearTimeItems();
    if (many.isEmpty) {
      _selected = null;
      _aim = null;
    } else if (_selected == null || !many.contains(_selected)) {
      _selected = many.last;
    }
    _notifyChanged();
  }

  /// Selects one keyframe, or adds it to the selection when [add] is true.
  void pickKey(SelectedKeyframe k, {bool add = false}) {
    final next = add ? {..._keys, k} : {k};
    many.clear();
    manyInOrder = false;
    lead = null;
    _setTimeItems(keys: next, keyLead: k);
    _selected = k.layer;
    _onLayerSelected();
    _notifyChanged();
  }

  /// Selects exactly these keyframes, for example after a box selection.
  void pickKeys(Iterable<SelectedKeyframe> ks, {SelectedKeyframe? lead}) {
    many.clear();
    manyInOrder = false;
    this.lead = null;
    _setTimeItems(keys: ks, keyLead: lead);
    if (_keys.isNotEmpty) _selected = _keys.first.layer;
    _onLayerSelected();
    _notifyChanged();
  }

  /// Deselects all keyframes and stretches.
  void clearKeys() {
    if (_keys.isEmpty && _stretches.isEmpty) return;
    _clearTimeItems();
    _notifyChanged();
  }

  /// Deselects the selected stretch without touching keyframes.
  void clearStretch() {
    if (_stretches.isEmpty) return;
    _stretches.clear();
    stretchLead = null;
    _notifyChanged();
  }

  /// Resolves the stretch on [layer].[name] starting at frame [from], or null.
  StretchPicked? stretchAt(int layer, String name, int from) {
    final at = _engine()?.keyTimes(layer, name) ?? const <double>[];
    final i = at.indexWhere(
      (s) => (s * _composition.frameRate).round() == from,
    );
    return i < 0 || i + 1 >= at.length
        ? null
        : (
            layer: layer,
            name: name,
            at: at[i],
            from: from,
            to: (at[i + 1] * _composition.frameRate).round(),
          );
  }

  /// Selects a stretch, or adds it to the selection when [add] is true. Shows the Ease panel.
  void pickStretch(int layer, String name, int from, {bool add = false}) {
    final s = stretchAt(layer, name, from);
    final next = <StretchPicked>[if (add) ..._stretches, ?s];
    many.clear();
    manyInOrder = false;
    lead = null;
    _setTimeItems(
      stretches: next,
      stretchLead: s ?? (add ? stretchLead : null),
    );
    _selected = layer;
    _onLayerSelected();
    _notifyChanged();
    if (s != null) _onStretchSelected();
  }

  /// Replaces the selected stretches with [items] (used by unified Cmd/Shift range selection).
  void pickStretches(Iterable<StretchPicked> items, {StretchPicked? lead}) {
    many.clear();
    manyInOrder = false;
    this.lead = null;
    _setTimeItems(stretches: items, stretchLead: lead);
    if (_stretches.isNotEmpty) {
      _selected = (lead ?? _stretches.last).layer;
      _onLayerSelected();
    }
    _notifyChanged();
    if (_stretches.isNotEmpty) _onStretchSelected();
  }

  String? _aim;

  /// The property that a colour picked on the Colors shelf is written to, on the selected layer or the canvas.
  /// A card's colour link or the tool strip's ink or edge sets it; null means the fill. It notifies as a selection.
  String? get aim => _aim;
  set aim(String? to) {
    if (to == _aim) return;
    _aim = to;
    _notifyChanged();
  }

  /// Clears all selection state when switching projects.
  void reset() {
    final had =
        _selected != null ||
        many.isNotEmpty ||
        lead != null ||
        manyInOrder ||
        _keys.isNotEmpty ||
        keyLead != null ||
        _stretches.isNotEmpty ||
        stretchLead != null ||
        _aim != null;
    _selected = null;
    many.clear();
    manyInOrder = false;
    lead = null;
    _keys.clear();
    keyLead = null;
    _stretches.clear();
    stretchLead = null;
    _aim = null;
    if (had) _notifyChanged();
  }

  /// Brings the selection in line with the layers after they were read again. It tells no one: the reader does.
  void syncWithLayers() {
    final prevSelected = _selected;
    final prevManyLen = many.length;
    final layers = _layers();
    final alive = {for (final l in layers) l.id};
    many.removeWhere((id) => !alive.contains(id));
    if (many.isEmpty) manyInOrder = false;
    if (lead != null && !alive.contains(lead)) {
      lead = many.isNotEmpty ? many.last : null;
    }
    if (_selected != null && !alive.contains(_selected)) {
      // The selected layer is gone: prefer a surviving multi-selected layer, else the first.
      // With nothing selected, the selection stays empty.
      _selected = many.isNotEmpty ? many.last : layers.firstOrNull?.id;
    }
    if (_selected != prevSelected || many.length != prevManyLen) {
      revision++;
    }
    // A selected keyframe stays selected while it exists; a selected stretch moves to that property's next keyframe.
    _keys.removeWhere((k) {
      final l = layers.where((x) => x.id == k.layer).firstOrNull;
      if (l == null) return true;
      if (k.property case final prop?) {
        final lane = l.lanes.where((a) => a.name == prop).firstOrNull;
        if (lane == null) return true;
        return !lane.at.any(
          (s) => (s * _composition.frameRate).round() == k.frame,
        );
      }
      return !l.keys.contains(k.frame);
    });
    if (keyLead != null && !_keys.contains(keyLead)) {
      keyLead = _keys.lastOrNull;
    }
    final updated = <StretchPicked>{};
    for (final s in _stretches) {
      final rebuilt = stretchAt(s.layer, s.name, s.from);
      if (rebuilt != null) updated.add(rebuilt);
    }
    _stretches
      ..clear()
      ..addAll(updated);
    if (stretchLead != null && !_stretches.contains(stretchLead)) {
      stretchLead = _stretches.lastOrNull;
    }
  }
}
