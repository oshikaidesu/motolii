// Multi-selection target resolution and layer-kind bucket filtering for the Inspector.
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/row_flags.dart' show RowFlags;

/// View key storing the active Inspector multi-select kind filter (`''` = All).
const multiKindFilterViewKey = 'inspector.multiKindFilter';

/// One layer-kind bucket in a mixed multi-selection (e.g. `Text`, `3`).
typedef MultiKindBucket = ({String kind, int count});

/// Canonical human-readable bucket name for [layer] in multi-select filtering.
String layerKindBucketOf(Layer layer, String? docKindWord) {
  final w = docKindWord ?? '';
  return switch (layer.kind) {
    LayerKind.text => 'Text',
    LayerKind.group => 'Group',
    LayerKind.camera => 'Camera',
    LayerKind.environment => 'Environment',
    LayerKind.audio => 'Audio',
    LayerKind.particles => 'Particles',
    LayerKind.image => (w == 'video' || w == 'film') ? 'Video' : 'Image',
    LayerKind.shape => switch (w) {
      'behaviour' => 'Behaviour',
      'light' => 'Light',
      'solid' => 'Solid',
      _ => 'Shape',
    },
  };
}

/// Pure bucket aggregation across [ids]. Returns an empty list when fewer than 2 distinct kinds exist.
List<MultiKindBucket> computeMultiKindBuckets(
  Iterable<int> ids,
  String Function(int id) bucketOf,
) {
  final counts = <String, int>{};
  final order = <String>[];
  for (final id in ids) {
    final kind = bucketOf(id);
    if (!counts.containsKey(kind)) order.add(kind);
    counts[kind] = (counts[kind] ?? 0) + 1;
  }
  if (order.length < 2) return const [];
  return [for (final k in order) (kind: k, count: counts[k]!)];
}

/// Resolves the filtered target list and active kind filter for [ids].
({List<int> targets, String? activeKind, List<MultiKindBucket> buckets})
resolveMultiKindScope({
  required List<int> ids,
  required String? requestedKind,
  required String Function(int id) bucketOf,
}) {
  final buckets = computeMultiKindBuckets(ids, bucketOf);
  if (buckets.isEmpty || requestedKind == null || requestedKind.isEmpty) {
    return (targets: ids, activeKind: null, buckets: buckets);
  }
  final filtered = [
    for (final id in ids)
      if (bucketOf(id) == requestedKind) id,
  ];
  if (filtered.isEmpty) {
    return (targets: ids, activeKind: null, buckets: buckets);
  }
  return (targets: filtered, activeKind: requestedKind, buckets: buckets);
}

/// Reads the requested Inspector kind filter from [ws.view], or null for All.
String? requestedMultiKindFilter(WorkspaceController ws) {
  final raw = ws.viewOf<String>(multiKindFilterViewKey, '');
  return raw.isEmpty ? null : raw;
}

/// Updates the Inspector multi-select kind filter (`null` clears to All).
void setMultiKindFilter(WorkspaceController ws, String? kind) {
  ws.setView(multiKindFilterViewKey, kind ?? '');
}

String _wsBucketOf(WorkspaceController ws, int id) {
  final layer = ws.project.byId[id];
  if (layer == null) return 'Layer';
  return layerKindBucketOf(layer, layerWord(ws, id, 'kind'));
}

/// Resolves the Inspector's active multi-select scope (honoring any mixed-selection kind filter).
/// Single selection returns `[lead]` with empty [buckets].
({
  int? lead,
  List<int> targets,
  int totalPicked,
  String? activeKind,
  List<MultiKindBucket> buckets,
})
activeInspectorScope(WorkspaceController ws, int? leadId) {
  if (leadId == null) {
    return (
      lead: null,
      targets: const [],
      totalPicked: 0,
      activeKind: null,
      buckets: const [],
    );
  }
  final many = ws.many;
  if (many.length <= 1 || !many.contains(leadId)) {
    return (
      lead: leadId,
      targets: [leadId],
      totalPicked: 1,
      activeKind: null,
      buckets: const [],
    );
  }
  final ordered = [
    for (final l in ws.layers)
      if (many.contains(l.id)) l.id,
  ];
  final ids = ordered.isEmpty ? many.toList() : ordered;
  final resolved = resolveMultiKindScope(
    ids: ids,
    requestedKind: requestedMultiKindFilter(ws),
    bucketOf: (id) => _wsBucketOf(ws, id),
  );
  final effectiveLead = resolved.targets.contains(leadId)
      ? leadId
      : resolved.targets.first;
  return (
    lead: effectiveLead,
    targets: resolved.targets,
    totalPicked: ids.length,
    activeKind: resolved.activeKind,
    buckets: resolved.buckets,
  );
}

/// Unlocked peer layer IDs in the active Inspector scope besides [leadId].
List<int> activeInspectorPeers(WorkspaceController ws, int leadId) {
  if (leadId <= 0) return const [];
  final scope = activeInspectorScope(ws, leadId);
  if (scope.targets.length <= 1) return const [];
  final flags = RowFlags(ws);
  return [
    for (final id in scope.targets)
      if (id != leadId && !flags.isEffectivelyLocked(id)) id,
  ];
}

/// Unlocked layer IDs in the active Inspector scope (lead first when unlocked).
List<int> activeUnlockedTargets(WorkspaceController ws, int? leadId) {
  if (leadId == null) return const [];
  final scope = activeInspectorScope(ws, leadId);
  final flags = RowFlags(ws);
  final out = <int>[];
  if (scope.lead != null &&
      scope.targets.contains(scope.lead) &&
      !flags.isEffectivelyLocked(scope.lead!)) {
    out.add(scope.lead!);
  }
  for (final id in scope.targets) {
    if (id != scope.lead && !flags.isEffectivelyLocked(id)) out.add(id);
  }
  return out;
}
