// Linked-group membership queries and one-step link/unlink edits shared by timeline, menus, and Inspector.
import 'dart:math' as math;

import 'package:motolii/inspector/group/group_body.dart'
    show formatGroupLinks, parseGroupLinks;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd, sayWord, setNumber;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue, layerWord;
import 'package:motolii/workspace/state/media/create_service.dart'
    show addLayer;
import 'package:motolii/workspace/state/stage/stage_service.dart'
    show stageLasts, stageLayers;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    show reorderLayer;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Ordered member layer IDs linked from [group] via `group_links`.
List<int> linkedMembersOf(Layer group) {
  if (group.kind != LayerKind.group) return const [];
  final out = <int>[];
  for (final (tag, id) in group.links) {
    if (tag == 'Linked' && id > 0 && id != group.id && !out.contains(id)) {
      out.add(id);
    }
  }
  return out;
}

/// Groups in [layers] that link to [memberId] via `group_links`, in timeline order.
List<Layer> linkingGroupsOf(List<Layer> layers, int memberId) => [
  for (final g in layers)
    if (g.kind == LayerKind.group &&
        g.id != memberId &&
        g.links.any((e) => e.$1 == 'Linked' && e.$2 == memberId))
      g,
];

/// Reverse index mapping each linked member layer ID to the groups linking to it.
Map<int, List<Layer>> groupsByLinkedMember(List<Layer> layers) {
  final out = <int, List<Layer>>{};
  for (final g in layers) {
    if (g.kind != LayerKind.group) continue;
    for (final id in linkedMembersOf(g)) {
      (out[id] ??= <Layer>[]).add(g);
    }
  }
  return out;
}

/// Maps each unselected counterpart layer ID connected by `group_links` to any layer in [selectedIds]
/// to the tone color of its linking group.
Map<int, Layer> linkHighlightGroups(List<Layer> layers, Set<int> selectedIds) {
  if (selectedIds.isEmpty) return const {};
  final out = <int, Layer>{};
  for (final g in layers) {
    if (g.kind != LayerKind.group) continue;
    final members = linkedMembersOf(g);
    if (members.isEmpty) continue;
    if (selectedIds.contains(g.id)) {
      for (final m in members) {
        if (!selectedIds.contains(m)) out.putIfAbsent(m, () => g);
      }
    } else if (members.any(selectedIds.contains)) {
      out.putIfAbsent(g.id, () => g);
    }
  }
  return out;
}

/// Creates a new `Each`-mode group linked to [memberIds] without changing hierarchy or Z-order.
void createLinkedGroup(WorkspaceController ws, List<int> memberIds) {
  final unique = {
    for (final id in memberIds)
      if (id > 0) id,
  }.toList();
  if (!projectOpen(ws) || unique.isEmpty) return;
  final order = stageLayers(ws);
  final top = order.lastIndexWhere(unique.contains);
  if (top < 0) return;
  groupBegin(ws);
  ws.after(addLayer(ws, 'shape', 'null'), null, (g) => ws.select(g));
  if (top + 1 < order.length) {
    reorderLayer(ws, -1, (top + 1 - order.length).toDouble());
  }
  sayWord(ws, -1, 'name', 'Linked Group');
  sayWord(ws, -1, 'group_apply', 'each');
  sayWord(ws, -1, 'group_links', formatGroupLinks(unique));
  final from = unique
      .map((t) => layerValue(ws, t, 'start', 0) ?? 0)
      .reduce(math.min);
  final ends = [
    for (final t in unique)
      stageLasts(ws, t) < 0
          ? double.infinity
          : (layerValue(ws, t, 'start', 0) ?? 0) + stageLasts(ws, t),
  ];
  setNumber(ws, -1, 'start', from);
  if (ends.reduce(math.max).isFinite) {
    setNumber(ws, -1, 'duration', ends.reduce(math.max) - from);
  }
  ws.after(groupEnd(ws), (_, _) {
    ws.reread();
    ws.notice =
        'Linked ${unique.length} layer${unique.length == 1 ? '' : 's'} to group';
  });
}

/// Links or unlinks [memberIds] on [groupId] in one undo step, switching [groupId] to `each` when adding links.
void setLayersLinkedToGroup(
  WorkspaceController ws, {
  required int groupId,
  required Iterable<int> memberIds,
  required bool linked,
  String? groupName,
}) {
  if (!projectOpen(ws)) return;
  final targets = [
    for (final id in memberIds)
      if (id > 0 && id != groupId) id,
  ];
  if (targets.isEmpty) return;
  final existing = parseGroupLinks(layerWord(ws, groupId, 'group_links'));
  final next = linked
      ? [
          ...existing,
          for (final id in targets)
            if (!existing.contains(id)) id,
        ]
      : [
          for (final id in existing)
            if (!targets.contains(id)) id,
        ];
  groupBegin(ws);
  if (linked) sayWord(ws, groupId, 'group_apply', 'each');
  sayWord(ws, groupId, 'group_links', formatGroupLinks(next));
  ws.after(groupEnd(ws), (_, _) {
    ws.reread();
    if (groupName != null && groupName.isNotEmpty) {
      ws.notice = linked ? 'Linked to $groupName' : 'Unlinked from $groupName';
    }
  });
}
