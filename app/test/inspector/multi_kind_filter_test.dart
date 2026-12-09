// Unit and widget tests for mixed multi-selection kind-filter buckets and InspectorHeader strip.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_header.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/workspace/state/inspector/inspector_selection.dart';
import 'package:motolii/workspace/state/layer.dart';

Layer _layer(int id, LayerKind kind) =>
    Layer(id, 'Layer $id', kind, 0, 60, const []);

InspectorEdits _noopEdits() => InspectorEdits(
  onRoute: (_) {},
  onAim: (_) {},
  onWords: (_, {required live}) => true,
  onAnimateAll: (_) {},
  onValues: (_, {required live}) {},
  onDrop: () {},
  onKey: (_, _) {},
  together: (tells) => tells(),
);

Widget _surface(Widget child) => MediaQuery(
  data: const MediaQueryData(size: Size(360, 600)),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: DefaultTextStyle(style: const TextStyle(), child: child),
  ),
);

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

    test('buckets mixed kinds in order and distinguishes video vs image and behaviour vs shape', () {
      final layers = {
        1: _layer(1, LayerKind.text),
        2: _layer(2, LayerKind.image),
        3: _layer(3, LayerKind.image),
        4: _layer(4, LayerKind.shape),
        5: _layer(5, LayerKind.text),
      };
      final words = {2: 'video', 3: 'image', 4: 'behaviour'};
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
        (kind: 'Behaviour', count: 1),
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

  group('InspectorHeader kind-filter strip', () {
    testWidgets(
      'hidden for homogeneous selection and toggles kinds for mixed selection',
      (tester) async {
        String? active;
        final live =
            ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
              const {},
              const {},
            ));
        addTearDown(live.dispose);

        Widget buildHeader({
          required List<({String kind, int count})> buckets,
          required int picked,
          required int total,
        }) => _surface(
          InspectorHost(
            layer: InspectedLayer(
              kind: Kind.shape,
              title: 'Lead',
              pickedCount: picked,
              totalPickedCount: total,
              multiKinds: buckets,
              activeMultiKind: active,
            ),
            snapshot: const InspectorSnapshot(),
            actions: CardActions(onMultiKindFilter: (k) => active = k),
            edits: _noopEdits(),
            live: live,
            child: const InspectorHeader(),
          ),
        );

        // Single kind: strip must stay hidden.
        await tester.pumpWidget(
          buildHeader(buckets: const [], picked: 3, total: 3),
        );
        expect(
          find.byKey(const ValueKey('inspector-kind-filter')),
          findsNothing,
        );

        // Mixed selection: All + per-kind tabs show up and switch cleanly.
        const mixedBuckets = [
          (kind: 'Text', count: 3),
          (kind: 'Shape', count: 2),
        ];
        await tester.pumpWidget(
          buildHeader(buckets: mixedBuckets, picked: 5, total: 5),
        );
        expect(
          find.byKey(const ValueKey('inspector-kind-filter')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('inspector-kind-all')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('inspector-kind-text')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('inspector-kind-shape')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('inspector-kind-text')));
        await tester.pump();
        expect(active, 'Text');

        // Re-rendering with active filter updates header title to show subset count.
        await tester.pumpWidget(
          buildHeader(buckets: mixedBuckets, picked: 3, total: 5),
        );
        expect(find.text('3/5 Text'), findsOneWidget);

        // Tapping the active kind again toggles back to All (null).
        await tester.tap(find.byKey(const ValueKey('inspector-kind-text')));
        await tester.pump();
        expect(active, isNull);
      },
    );
  });
}
