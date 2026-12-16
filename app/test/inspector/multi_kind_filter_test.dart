// Pure-Dart unit tests for mixed multi-selection kind-filter buckets and scope fallback.
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/inspector/inspector_selection.dart';
import 'package:motolii/workspace/state/layer.dart';

Layer _layer(int id, LayerKind kind) =>
    Layer(id, 'Layer $id', kind, 0, 60, const []);

void main() {
  group('computeMultiKindBuckets & resolveMultiKindScope', () {
    test('returns empty buckets when all selected layers share one kind', () {
      final layers = {
        1: _layer(1, LayerKind.shape),
        2: _layer(2, LayerKind.shape),
      };
      final buckets = computeMultiKindBuckets([
        1,
        2,
      ], (id) => layerKindBucketOf(layers[id]!, null));
      expect(buckets, isEmpty);
    });

    test('buckets mixed kinds in order and distinguishes video vs image and light vs shape', () {
      final layers = {
        1: _layer(1, LayerKind.text),
        2: _layer(2, LayerKind.image),
        3: _layer(3, LayerKind.image),
        4: _layer(4, LayerKind.shape),
        5: _layer(5, LayerKind.text),
      };
      final words = {2: 'video', 3: 'image', 4: 'light'};
      final buckets = computeMultiKindBuckets([
        1,
        2,
        3,
        4,
        5,
      ], (id) => layerKindBucketOf(layers[id]!, words[id]));
      expect(buckets, [
        (kind: 'Text', count: 2),
        (kind: 'Video', count: 1),
        (kind: 'Image', count: 1),
        (kind: 'Light', count: 1),
      ]);
    });

    test('filters targets to active bucket and falls back to All when bucket vanishes', () {
      final kinds = {1: 'Text', 2: 'Shape', 3: 'Text', 4: 'Image'};
      final filtered = resolveMultiKindScope(
        ids: [1, 2, 3, 4],
        requestedKind: 'Text',
        bucketOf: (id) => kinds[id]!,
      );
      expect(filtered.activeKind, 'Text');
      expect(filtered.targets, [1, 3]);

      final stale = resolveMultiKindScope(
        ids: [2, 4],
        requestedKind: 'Text',
        bucketOf: (id) => kinds[id]!,
      );
      expect(stale.activeKind, isNull);
      expect(stale.targets, [2, 4]);
    });
  });
}
