// Golden: timeline track bars (motion-velocity heat lines) and property lanes (merged stretch-selection pills).
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/timeline_tracks_golden_test.dart
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_tracks_paint.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/timeline/track_drag.dart';

import '../main_tests_only.dart';

List<double> _sample(double Function(double t) fn, [int n = 48]) => [
  for (var i = 0; i <= n; i++) fn(i / n),
];

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets(
    'timeline tracks — motion heat lines and pill stretch selection',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 360);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final easeInOut = _sample(
        (t) => t < 0.5 ? 4 * t * t * t : 1 - math.pow(-2 * t + 2, 3) / 2,
      );
      final easeOutExpo = _sample(
        (t) => t == 1 ? 1.0 : (1 - math.pow(2, -8 * t)).toDouble(),
      );
      final easeInExpo = _sample(
        (t) => t == 0 ? 0.0 : math.pow(2, 8 * (t - 1)).toDouble(),
      );
      final linear = _sample((t) => t);

      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final viewport = TimelineViewport(() => 180)
        ..layout(trackWidth: 720, rowsHeight: 180, rows: 5);
      addTearDown(viewport.dispose);
      final media = TimelineMediaCache();
      addTearDown(media.dispose);
      final slip = SlipEdit(media: media);
      addTearDown(slip.dispose);
      final rowsState = TimelineRows(
        workspaceOf: () => ws,
        viewport: viewport,
        media: media,
        slip: slip,
      );
      addTearDown(rowsState.dispose);
      final drag = TrackDrag(
        workspaceOf: () => ws,
        viewport: viewport,
        rows: rowsState,
        slip: slip,
        snapTo: (_) => null,
      );
      addTearDown(drag.dispose);

      final rows = <TimelineRow>[
        // Row 0: Selected Shape layer bar with 3 eased stretches (Ease In-Out, Ease Out, Ease In).
        TimelineRow(
          id: 1,
          name: 'Hero Card',
          kind: LayerKind.shape,
          inF: 10,
          outF: 165,
          keys: const [15, 65, 115, 155],
          picked: const {65},
          selected: true,
          stretches: [
            (from: 15, to: 65, way: 'ease_in_out', shape: easeInOut),
            (from: 65, to: 115, way: 'ease_out', shape: easeOutExpo),
            (from: 115, to: 155, way: 'ease_in', shape: easeInExpo),
          ],
        ),
        // Row 1: Property lane X with 2 contiguous stretches Shift-selected (merged pill) + 1 unselected stretch.
        TimelineRow(
          id: 1,
          name: 'x',
          kind: LayerKind.shape,
          inF: 10,
          outF: 165,
          keys: const [15, 65, 115, 155],
          picked: const {},
          lane: const [(15, 0.12), (65, 0.88), (115, 0.25), (155, 0.92)],
          laneWays: [easeInOut, easeOutExpo, easeInExpo],
          laneOn: const {0, 1},
        ),
        // Row 2: Property lane Opacity with 1 stretch selected.
        TimelineRow(
          id: 1,
          name: 'opacity',
          kind: LayerKind.shape,
          inF: 10,
          outF: 165,
          keys: const [20, 80, 145],
          picked: const {},
          lane: const [(20, 0.1), (80, 0.9), (145, 0.45)],
          laneWays: [easeOutExpo, linear],
          laneOn: const {1},
        ),
        // Row 3: Second Text layer bar with rapid ease-out motion + steady linear.
        TimelineRow(
          id: 2,
          name: 'Title',
          kind: LayerKind.text,
          inF: 25,
          outF: 155,
          keys: const [30, 85, 145],
          picked: const {},
          stretches: [
            (from: 30, to: 85, way: 'ease_out', shape: easeOutExpo),
            (from: 85, to: 145, way: 'linear', shape: linear),
          ],
        ),
        // Row 4: Low-saturation Text property lane with 1 stretch selected (crisp luminance separation).
        TimelineRow(
          id: 2,
          name: 'y',
          kind: LayerKind.text,
          inF: 25,
          outF: 155,
          keys: const [30, 85, 145],
          picked: const {},
          lane: const [(30, 0.2), (85, 0.85), (145, 0.3)],
          laneWays: [easeOutExpo, linear],
          laneOn: const {0},
        ),
      ];

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            child: SizedBox(
              width: 720,
              height: TimelineMetrics.row * 5.2,
              child: CustomPaint(
                painter: TimelineTracksPainter(
                  rows: rows,
                  viewport: viewport,
                  fps: 30,
                  drag: drag,
                  rowsState: rowsState,
                  slip: slip,
                ),
              ),
            ),
          ),
        ),
      );
      await expectLater(
        find.byType(RepaintBoundary),
        matchesGoldenFile('goldens/timeline_tracks_motion_and_pills.png'),
      );
    },
  );
}
