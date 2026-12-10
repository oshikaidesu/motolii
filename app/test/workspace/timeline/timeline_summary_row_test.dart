// Unit and widget tests for the pinned multi-selection Timeline Summary row.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/timeline/timeline_hit.dart'
    show stretchHandlePositions;
import 'package:motolii/workspace/timeline/timeline_summary_row.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

Layer _layer(int id, List<int> keys, {bool locked = false}) =>
    Layer(id, 'Layer $id', LayerKind.shape, 0, 120, keys, locked: locked);

void main() {
  group('TimelineSummaryData.fromLayers', () {
    test('returns null for single selection or when no keyframes exist', () {
      expect(
        TimelineSummaryData.fromLayers(
          selectedLayers: [
            _layer(1, [0, 30]),
          ],
          pickedKeys: const {},
        ),
        isNull,
      );
      expect(
        TimelineSummaryData.fromLayers(
          selectedLayers: [_layer(1, const []), _layer(2, const [])],
          pickedKeys: const {},
        ),
        isNull,
      );
    });

    test('aggregates unique frames across unlocked layers and tracks picked/partial slices', () {
      final layers = [
        _layer(1, [10, 30]),
        _layer(2, [10, 50]),
        _layer(3, [20], locked: true),
      ];
      final data = TimelineSummaryData.fromLayers(
        selectedLayers: layers,
        pickedKeys: const {
          (layer: 1, frame: 10, property: null),
          (layer: 2, frame: 50, property: null),
        },
        isLocked: (id) => id == 3,
      )!;

      expect(data.layerCount, 3);
      expect(data.frames, [10, 30, 50]);
      expect(data.keysByFrame[10]!.length, 2);
      expect(data.pickedFrames, {50});
      expect(data.partialFrames, {10});
      expect(data.keysInRange(10, 35).length, 3);
    });
  });

  group('hitTestSummaryTrack', () {
    test('prefers direct diamond hits over outer stretch brackets and returns blank away from keys', () {
      final data = TimelineSummaryData.fromLayers(
        selectedLayers: [
          _layer(1, [10, 40]),
          _layer(2, [10, 60]),
        ],
        pickedKeys: const {},
      )!;
      final vp = TimelineViewport(() => 120)
        ..layout(trackWidth: 600, rowsHeight: 200, rows: 2);
      final view = vp.view;

      final hitKey = hitTestSummaryTrack(
        data: data,
        view: view,
        dx: view.x(40),
        stretchHandles: null,
      );
      expect(hitKey, isA<SummaryKeyHit>());
      expect((hitKey as SummaryKeyHit).frame, 40);

      // Direct diamond hit at frame 10 wins even when stretch handles are active on (10, 60).
      final directKeyWithStretch = hitTestSummaryTrack(
        data: data,
        view: view,
        dx: view.x(10),
        stretchHandles: (10, 60),
      );
      expect(directKeyWithStretch, isA<SummaryKeyHit>());
      expect((directKeyWithStretch as SummaryKeyHit).frame, 10);

      // Outer `[` grip hits SummaryStretchHit cleanly.
      final grips = stretchHandlePositions(view, 10, 60);
      final hitStretch = hitTestSummaryTrack(
        data: data,
        view: view,
        dx: grips.leftX,
        stretchHandles: (10, 60),
      );
      expect(hitStretch, isA<SummaryStretchHit>());
      expect((hitStretch as SummaryStretchHit).isLeft, isTrue);

      final hitBlank = hitTestSummaryTrack(
        data: data,
        view: view,
        dx: view.x(25),
        stretchHandles: (10, 60),
      );
      expect(hitBlank, isA<SummaryBlankHit>());
    });
  });

  testWidgets('TimelineSummaryLabel shows counts and triggers onSelectAll', (
    tester,
  ) async {
    var selectedAll = false;
    final data = TimelineSummaryData.fromLayers(
      selectedLayers: [
        _layer(1, [0, 30]),
        _layer(2, [30, 60]),
      ],
      pickedKeys: const {},
    )!;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: DefaultTextStyle(
          style: const TextStyle(),
          child: TimelineSummaryLabel(
            data: data,
            onSelectAll: () => selectedAll = true,
          ),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('ws-tl-summary-label')), findsOneWidget);
    expect(find.text('2 layers'), findsOneWidget);
    expect(find.text('3k'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ws-tl-summary-label')));
    expect(selectedAll, isTrue);
  });
}
