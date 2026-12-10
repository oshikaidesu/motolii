// Which rows of the timeline are open (RowFolds): the keyframe lanes under a layer, and the members of a group.
import 'package:flutter/foundation.dart' show VoidCallback;

import 'package:motolii/workspace/state/layer.dart';

/// Which rows the user has opened in the timeline: the lanes of keyframed properties under a layer, and the members of a group.
/// Only the rows fold. The document does not know of it and the file does not save it.
class RowFolds {
  /// Creates it with every row closed. [onChanged] is called after every change.
  RowFolds({required this._layers, required this._onChanged});

  final List<Layer> Function() _layers;
  final VoidCallback _onChanged;

  // Which layers show their keyframed properties in lanes under their rows (After Effects' twirl,
  // Ableton's unfolded track).
  final _lanesOpen = <int>{};
  final _seenLanes = <int, Set<String>>{};
  final _seenLinks = <int, Set<int>>{};
  bool _hasSeen = false;

  /// Whether layer [id] shows its keyframed properties in lanes under its row.
  /// Animate all (Shift+A) preserves the user's current row expansion so the
  /// timeline scroll position does not jump away from the layer being edited.
  bool lanesOpen(int id) => _lanesOpen.contains(id);

  /// Opens the lanes of the layers [ids] when none of them is open, else shuts them all.
  /// For Group layers, keeps `_groupsOpen` in sync when closing so the disclosure triangle never drifts.
  void twirl(Iterable<int> ids) {
    final targetIds = ids.toList();
    final open = targetIds.any(lanesOpen);
    if (open) {
      _lanesOpen.removeAll(targetIds);
    } else {
      _lanesOpen.addAll(targetIds);
    }
    _onChanged();
  }

  /// Auto-opens a layer's keyframe lanes when a new animated property appears on an already-known layer.
  /// Initial project reads only seed the baseline so opening an animated project never expands every row.
  void syncWithLayers() {
    final layers = _layers();
    if (!_hasSeen) {
      _hasSeen = true;
      for (final l in layers) {
        _seenLanes[l.id] = {for (final lane in l.lanes) lane.name};
        _seenLinks[l.id] = {
          for (final a in l.links)
            if (a.$1 == 'Linked') a.$2,
        };
      }
      return;
    }
    final liveIds = <int>{};
    var changed = false;
    for (final l in layers) {
      liveIds.add(l.id);
      final now = {for (final lane in l.lanes) lane.name};
      final prev = _seenLanes[l.id];
      final nowLinks = {
        for (final a in l.links)
          if (a.$1 == 'Linked') a.$2,
      };
      final prevLinks = _seenLinks[l.id];
      if (prev != null && now.any((name) => !prev.contains(name))) {
        if (_lanesOpen.add(l.id)) changed = true;
        if (l.kind == LayerKind.group && _groupsOpen.add(l.id)) changed = true;
      } else if (prev != null &&
          prev.isNotEmpty &&
          now.isEmpty &&
          l.kind != LayerKind.group &&
          l.links.isEmpty) {
        if (_lanesOpen.remove(l.id)) changed = true;
      }
      if (l.kind == LayerKind.group &&
          prevLinks != null &&
          nowLinks.any((id) => !prevLinks.contains(id))) {
        if (_groupsOpen.add(l.id)) changed = true;
      }
      _seenLanes[l.id] = now;
      _seenLinks[l.id] = nowLinks;
    }
    _seenLanes.removeWhere((id, _) => !liveIds.contains(id));
    _seenLinks.removeWhere((id, _) => !liveIds.contains(id));
    if (_lanesOpen.any((id) => !liveIds.contains(id))) {
      _lanesOpen.removeWhere((id) => !liveIds.contains(id));
      changed = true;
    }
    if (_groupsOpen.any((id) => !liveIds.contains(id))) {
      _groupsOpen.removeWhere((id) => !liveIds.contains(id));
      changed = true;
    }
    if (changed) _onChanged();
  }

  /// Closes all unfolded lanes and groups when switching projects.
  void reset() {
    final had = _lanesOpen.isNotEmpty || _groupsOpen.isNotEmpty;
    _lanesOpen.clear();
    _groupsOpen.clear();
    _seenLanes.clear();
    _seenLinks.clear();
    _hasSeen = false;
    if (had) _onChanged();
  }

  // The open groups. A closed group is one row, like a precomposed layer or Alight Motion's group (the triangle is
  // Apple Motion's and Cavalry's). Only the rows fold; the document does not know and the file does not save it.
  final _groupsOpen = <int>{};

  /// Whether the group [id] shows its members as rows.
  bool groupOpen(int id) => _groupsOpen.contains(id);

  /// Opens the group [id] (both its members and its own keyframe lanes), or closes both when either is open.
  void turnGroup(int id) {
    final wasOpen = _groupsOpen.contains(id) || _lanesOpen.contains(id);
    if (wasOpen) {
      _groupsOpen.remove(id);
      _lanesOpen.remove(id);
    } else {
      _groupsOpen.add(id);
      _lanesOpen.add(id);
    }
    _onChanged();
  }

  /// Each layer hidden by a closed group, mapped to the row standing for it: the outermost closed group above it.
  Map<int, int> get foldedAway {
    final layers = _layers();
    final of = <int, Layer>{for (final l in layers) l.id: l};
    final away = <int, int>{};
    for (final l in layers) {
      for (final p in l.ancestors(of)) {
        if (p.kind == LayerKind.group && !groupOpen(p.id)) away[l.id] = p.id;
      }
    }
    return away;
  }
}
