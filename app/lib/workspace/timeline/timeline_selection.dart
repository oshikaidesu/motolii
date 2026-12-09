// Single source of truth for every timeline selection gesture (layers, bar/lane keyframes, stretches,
// lane labels, Shift+Arrow, and marquee boxes). Every new selectable timeline entity plugs into
// [applyClickSelection] and [applyMarqueeSelection] so plain/Cmd/Shift/Cmd+Shift/marquee rules never drift.
import 'package:motolii/widgets/primitives/picks.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Pure click-selection transition shared by every timeline item type (plain / Cmd toggle / Shift range / Cmd+Shift add-range).
({Set<T> picked, T? lead}) applyClickSelection<T>({
  required Set<T> now,
  required T? lead,
  required T id,
  required List<T> order,
  bool? add,
  bool? span,
}) {
  final mods = clickKeys();
  return pickOnClick<T>(
    now: now,
    lead: lead,
    id: id,
    order: order,
    add: add ?? mods.add,
    span: span ?? mods.span,
  );
}

/// Pure marquee-selection transition shared by every timeline item type:
/// - Plain box: replaces with [hits].
/// - Shift (or Cmd+Shift) box: unions [hits] into [now].
/// - Cmd box: toggles each item in [hits] against [now].
({Set<T> picked, T? lead}) applyMarqueeSelection<T>({
  required Set<T> now,
  required List<T> hits,
  bool? add,
  bool? span,
}) {
  final mods = clickKeys();
  final isAdd = add ?? mods.add;
  final isSpan = span ?? mods.span;
  final next = isAdd || isSpan ? {...now} : <T>{};
  if (isAdd && !isSpan) {
    for (final item in hits) {
      if (!next.remove(item)) next.add(item);
    }
  } else {
    next.addAll(hits);
  }
  final lastHit = hits.isNotEmpty && next.contains(hits.last)
      ? hits.last
      : null;
  return (picked: next, lead: next.isEmpty ? null : (lastHit ?? next.last));
}

/// Visible layer ids in timeline reading order (excluding children inside collapsed groups).
List<int> visibleLayerOrder(WorkspaceController ws) {
  final away = ws.foldedAway;
  return [
    for (final l in ws.layers)
      if (!away.containsKey(l.id)) l.id,
  ];
}

/// Applies a normalized layer selection set to [ws] so `selected`, `many`, `lead`, `keys`, and `stretches` never drift.
void applyLayerSelection(
  WorkspaceController ws,
  Iterable<int> picked, {
  int? lead,
  int? primary,
  bool inOrder = true,
}) {
  ws.requests.selectedMarker.value = null;
  final ids = picked.toSet();
  if (ids.isEmpty) {
    ws.select(null);
    return;
  }
  if (ids.length == 1) {
    final only = ids.first;
    ws.select(only);
    ws.selection.lead = only;
    return;
  }
  final active = (primary != null && ids.contains(primary))
      ? primary
      : (lead != null && ids.contains(lead))
      ? lead
      : ids.last;
  ws.select(active);
  ws.pickMany(ids, inOrder: inOrder, lead: lead ?? active);
}

/// Applies plain / Cmd-toggle / Shift-range layer click selection to [ws].
void clickLayer(WorkspaceController ws, int id, {List<int> order = const []}) {
  final (:add, :span) = clickKeys();
  if (!add && !span) {
    applyLayerSelection(ws, [id], lead: id);
    return;
  }
  final alone = ws.selected;
  final now = ws.many.isNotEmpty ? {...ws.many} : <int>{?alone};
  final r = pickOnClick<int>(
    now: now,
    lead: ws.selection.lead ?? (ws.many.isNotEmpty ? ws.many.last : alone),
    id: id,
    order: order,
    add: add,
    span: span,
  );
  applyLayerSelection(ws, r.picked, lead: r.lead, inOrder: true);
}

/// Current layer selection as a set (combining `many` and single `selected`).
Set<int> currentLayerSelection(WorkspaceController ws) =>
    ws.many.isNotEmpty ? {...ws.many} : {?ws.selected};

/// Unified layer click on label or track bar.
void selectTimelineLayer(
  WorkspaceController ws,
  int id, {
  List<int>? order,
  bool? add,
  bool? span,
}) {
  final r = applyClickSelection<int>(
    now: currentLayerSelection(ws),
    lead:
        ws.selection.lead ?? (ws.many.isNotEmpty ? ws.many.last : ws.selected),
    id: id,
    order: order ?? visibleLayerOrder(ws),
    add: add,
    span: span,
  );
  applyLayerSelection(ws, r.picked, lead: r.lead, inOrder: true);
}

/// Moves or Shift-extends layer selection along visible timeline rows (`Up` / `Down` / `Shift+Up` / `Shift+Down`).
void stepTimelineLayer(
  WorkspaceController ws,
  int delta, {
  bool extend = false,
}) {
  final rows = visibleLayerOrder(ws);
  if (rows.isEmpty) return;
  if (!extend) {
    final cur = ws.selected ?? ws.selection.lead;
    final i = cur == null ? -1 : rows.indexOf(cur);
    final next = rows[(i < 0 ? 0 : i + delta).clamp(0, rows.length - 1)];
    applyLayerSelection(ws, [next], lead: next);
    return;
  }
  final anchor = ws.selection.lead ?? ws.selected ?? rows.first;
  final focus = ws.selected != null && rows.contains(ws.selected)
      ? ws.selected!
      : anchor;
  final fi = rows.indexOf(focus);
  final nextId = rows[(fi < 0 ? 0 : fi + delta).clamp(0, rows.length - 1)];
  final r = applyClickSelection<int>(
    now: currentLayerSelection(ws),
    lead: anchor,
    id: nextId,
    order: rows,
    add: false,
    span: true,
  );
  applyLayerSelection(
    ws,
    r.picked,
    lead: r.lead,
    primary: nextId,
    inOrder: true,
  );
}

/// Builds reading-order keyframes (visible row order × frame order) for Shift-click range selection across bar or lanes.
List<SelectedKeyframe> orderedKeyframesFor(
  WorkspaceController ws, {
  int? laneLayer,
  String? laneProperty,
}) {
  if (laneLayer != null && laneProperty != null) {
    final l = ws.layers.where((x) => x.id == laneLayer).firstOrNull;
    final lane = l?.lanes.where((a) => a.name == laneProperty).firstOrNull;
    if (lane != null) {
      final frames = [
        for (final s in lane.at) (s * ws.composition.frameRate).round(),
      ]..sort();
      return [
        for (final f in frames)
          (layer: laneLayer, frame: f, property: laneProperty),
      ];
    }
  }
  final visible = visibleLayerOrder(ws);
  final byId = {for (final l in ws.layers) l.id: l};
  final out = <SelectedKeyframe>[];
  for (final id in visible) {
    final l = byId[id];
    if (l == null) continue;
    final frames = [...l.keys]..sort();
    for (final f in frames) {
      out.add((layer: id, frame: f, property: null));
    }
  }
  return out;
}

/// Reading-order list of all keyframes across open property lanes (visible row order × lane order × frame order),
/// so Shift-click range selection works across multiple lanes or layers, matching [orderedStretchesFor].
List<SelectedKeyframe> orderedLaneKeyframesFor(
  WorkspaceController ws, {
  int? includeLayer,
  String? includeProperty,
}) {
  final visible = visibleLayerOrder(ws);
  final byId = {for (final l in ws.layers) l.id: l};
  final fps = ws.composition.frameRate;
  final out = <SelectedKeyframe>[];
  for (final id in visible) {
    final l = byId[id];
    if (l == null) continue;
    final open = ws.lanesOpen(id);
    if (!open && id != includeLayer) continue;
    for (final lane in l.lanes) {
      if (!open && lane.name != includeProperty) continue;
      final frames = [for (final s in lane.at) (s * fps).round()]..sort();
      for (final f in frames) {
        out.add((layer: id, frame: f, property: lane.name));
      }
    }
  }
  return out;
}

/// Unified keyframe click on both layer bars and property lanes.
void selectTimelineKeyframe(
  WorkspaceController ws,
  SelectedKeyframe key, {
  List<SelectedKeyframe>? order,
  bool? add,
  bool? span,
}) {
  final r = applyClickSelection<SelectedKeyframe>(
    now: ws.keys,
    lead: ws.selection.keyLead ?? ws.keys.lastOrNull,
    id: key,
    order: order ?? orderedKeyframesFor(ws),
    add: add,
    span: span,
  );
  ws.pickKeys(r.picked, lead: r.lead);
}

/// Clicking a property lane label selects all keyframes on that lane (Cmd toggles, Shift adds).
void selectTimelineLaneKeys(
  WorkspaceController ws,
  int layerId,
  String propName, {
  bool? add,
  bool? span,
}) {
  final laneKeys = orderedKeyframesFor(
    ws,
    laneLayer: layerId,
    laneProperty: propName,
  );
  if (laneKeys.isEmpty) {
    ws.select(layerId);
    return;
  }
  final mods = clickKeys();
  final isAdd = add ?? mods.add;
  final isSpan = span ?? mods.span;
  if (!isAdd && !isSpan) {
    ws.pickKeys(laneKeys, lead: laneKeys.first);
    return;
  }
  final next = {...ws.keys};
  if (isAdd && !isSpan && laneKeys.every(next.contains)) {
    next.removeAll(laneKeys);
    ws.pickKeys(next, lead: next.lastOrNull);
  } else {
    next.addAll(laneKeys);
    ws.pickKeys(next, lead: laneKeys.last);
  }
}

/// Resolves the stretch on [layerId].[propName] starting at [fromFrame], falling back to the layer's cached lane times.
StretchPicked? resolveTimelineStretch(
  WorkspaceController ws,
  int layerId,
  String propName,
  int fromFrame,
) {
  if (ws.stretchAt(layerId, propName, fromFrame) case final found?) {
    return found;
  }
  final l = ws.layers.where((x) => x.id == layerId).firstOrNull;
  final lane = l?.lanes.where((a) => a.name == propName).firstOrNull;
  if (lane == null || lane.at.length < 2) return null;
  final fps = ws.composition.frameRate;
  for (var i = 0; i + 1 < lane.at.length; i++) {
    final f = (lane.at[i] * fps).round();
    if (f == fromFrame) {
      return (
        layer: layerId,
        name: propName,
        at: lane.at[i],
        from: f,
        to: (lane.at[i + 1] * fps).round(),
      );
    }
  }
  return null;
}

/// Reading-order list of all visible stretches across open property lanes (visible row order × lane order × frame order),
/// so Shift-click range selection works both within one lane and across multiple lanes or layers.
List<StretchPicked> orderedStretchesFor(
  WorkspaceController ws, {
  int? includeLayer,
  String? includeProperty,
}) {
  final visible = visibleLayerOrder(ws);
  final byId = {for (final l in ws.layers) l.id: l};
  final fps = ws.composition.frameRate;
  final out = <StretchPicked>[];
  for (final id in visible) {
    final l = byId[id];
    if (l == null) continue;
    final open = ws.lanesOpen(id);
    if (!open && id != includeLayer) continue;
    for (final lane in l.lanes) {
      if (!open && lane.name != includeProperty) continue;
      for (var i = 0; i + 1 < lane.at.length; i++) {
        final fromF = (lane.at[i] * fps).round();
        final s =
            ws.stretchAt(id, lane.name, fromF) ??
            (
              layer: id,
              name: lane.name,
              at: lane.at[i],
              from: fromF,
              to: (lane.at[i + 1] * fps).round(),
            );
        out.add(s);
      }
    }
  }
  return out;
}

/// Unified ease-stretch click on a property lane (plain / Cmd toggle / Shift range / Cmd+Shift add-range).
void selectTimelineStretch(
  WorkspaceController ws,
  int layerId,
  String propName,
  int fromFrame, {
  List<int>? laneFrames,
  List<StretchPicked>? order,
  bool? add,
  bool? span,
}) {
  final target = resolveTimelineStretch(ws, layerId, propName, fromFrame);
  if (target == null) {
    ws.clearStretch();
    return;
  }
  final stretchOrder =
      order ??
      orderedStretchesFor(ws, includeLayer: layerId, includeProperty: propName);
  final fallbackOrder = stretchOrder.isNotEmpty
      ? stretchOrder
      : <StretchPicked>[
          if (laneFrames != null)
            for (var i = 0; i + 1 < laneFrames.length; i++)
              ?resolveTimelineStretch(ws, layerId, propName, laneFrames[i]),
        ];
  final r = applyClickSelection<StretchPicked>(
    now: ws.stretches,
    lead: ws.selection.stretchLead ?? ws.stretches.lastOrNull,
    id: target,
    order: fallbackOrder,
    add: add,
    span: span,
  );
  ws.pickStretches(r.picked, lead: r.lead);
}

/// Unified marquee (box) selection result: keyframes take precedence over stretches and layers;
/// stretches take precedence over layers when dragging across property-lane intervals;
/// an empty plain box clears selection.
void applyTimelineBoxSelection(
  WorkspaceController ws, {
  required List<SelectedKeyframe> hitKeys,
  List<StretchPicked> hitStretches = const [],
  required List<int> hitLayers,
  bool? add,
  bool? span,
}) {
  final mods = clickKeys();
  final isAdd = add ?? mods.add;
  final isSpan = span ?? mods.span;

  if (hitKeys.isNotEmpty) {
    final r = applyMarqueeSelection<SelectedKeyframe>(
      now: ws.keys,
      hits: hitKeys,
      add: isAdd,
      span: isSpan,
    );
    ws.pickKeys(r.picked, lead: r.lead);
    return;
  }

  if (hitStretches.isNotEmpty) {
    final r = applyMarqueeSelection<StretchPicked>(
      now: ws.stretches,
      hits: hitStretches,
      add: isAdd,
      span: isSpan,
    );
    ws.pickStretches(r.picked, lead: r.lead);
    return;
  }

  if (hitLayers.isNotEmpty) {
    final r = applyMarqueeSelection<int>(
      now: currentLayerSelection(ws),
      hits: hitLayers,
      add: isAdd,
      span: isSpan,
    );
    applyLayerSelection(ws, r.picked, lead: r.lead, inOrder: false);
    return;
  }

  if (!isAdd && !isSpan) {
    ws.select(null);
  }
}
