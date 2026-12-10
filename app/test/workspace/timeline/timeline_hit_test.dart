// Contract tests for unified timeline track hit-testing and cursor mapping.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_hit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

void main() {
  test('hitTestTrack resolves bar, trim, key, lane key, lane stretch, stretch handle, and empty consistently', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.layers.add(
      Layer(
        1,
        'Shape',
        LayerKind.shape,
        20,
        120,
        const [30, 60, 90],
        lanes: const [
          Lane(
            name: 'x',
            label: 'X',
            card: null,
            at: [30 / 30, 60 / 30, 90 / 30],
            values: [0, 50, 100],
            curves: [],
          ),
        ],
      ),
    );
    ws.twirl(const [1]);

    final viewport = TimelineViewport(() => ws.composition.duration)
      ..layout(trackWidth: 600, rowsHeight: 200, rows: 2);
    addTearDown(viewport.dispose);
    final media = TimelineMediaCache();
    addTearDown(media.dispose);
    final slip = SlipEdit(media: media);
    addTearDown(slip.dispose);
    final rows = TimelineRows(
      workspaceOf: () => ws,
      viewport: viewport,
      media: media,
      slip: slip,
    );
    addTearDown(rows.dispose);
    rows.layOut();

    final v = viewport.view;
    final barY = TimelineMetrics.row * 0.5;
    final laneY = TimelineMetrics.row * 1.5;

    // Bar trim head/tail, keyframe, body, and outside-bar empty.
    expect(
      hitTestTrack(
        ws: ws,
        viewport: viewport,
        rows: rows,
        p: Offset(v.x(20), barY),
      ),
      isA<BarTrimHit>().having((h) => h.isHead, 'isHead', isTrue),
    );
    expect(
      hitTestTrack(
        ws: ws,
        viewport: viewport,
        rows: rows,
        p: Offset(v.x(120), barY),
      ),
      isA<BarTrimHit>().having((h) => h.isHead, 'isHead', isFalse),
    );
    final barKeyHit = hitTestTrack(
      ws: ws,
      viewport: viewport,
      rows: rows,
      p: Offset(v.x(60), barY),
    );
    expect(barKeyHit, isA<BarKeyHit>().having((h) => h.frame, 'frame', 60));
    expect(cursorForTrackHit(barKeyHit), SystemMouseCursors.click);

    final barBodyHit = hitTestTrack(
      ws: ws,
      viewport: viewport,
      rows: rows,
      p: Offset(v.x(45), barY),
    );
    expect(barBodyHit, isA<BarBodyHit>());
    expect(cursorForTrackHit(barBodyHit), SystemMouseCursors.grab);

    expect(
      hitTestTrack(
        ws: ws,
        viewport: viewport,
        rows: rows,
        p: Offset(v.x(5), barY),
      ),
      isA<EmptyTrackHit>(),
    );

    // Property lane keyframe, stretch, and blank.
    final laneKeyHit = hitTestTrack(
      ws: ws,
      viewport: viewport,
      rows: rows,
      p: Offset(v.x(30), laneY),
    );
    expect(
      laneKeyHit,
      isA<LaneKeyHit>()
          .having((h) => h.property, 'property', 'x')
          .having((h) => h.frame, 'frame', 30),
    );
    expect(cursorForTrackHit(laneKeyHit), SystemMouseCursors.click);

    final laneStretchHit = hitTestTrack(
      ws: ws,
      viewport: viewport,
      rows: rows,
      p: Offset(v.x(45), laneY),
    );
    expect(
      laneStretchHit,
      isA<LaneStretchHit>()
          .having((h) => h.property, 'property', 'x')
          .having((h) => h.fromFrame, 'fromFrame', 30)
          .having((h) => h.laneFrames, 'laneFrames', [30, 60, 90]),
    );
    expect(cursorForTrackHit(laneStretchHit), SystemMouseCursors.click);

    final laneBlankHit = hitTestTrack(
      ws: ws,
      viewport: viewport,
      rows: rows,
      p: Offset(v.x(110), laneY),
    );
    expect(laneBlankHit, isA<LaneBlankHit>());
    expect(cursorForTrackHit(laneBlankHit), SystemMouseCursors.precise);

    // Direct keyframe diamond grab ALWAYS wins over outer stretch brackets even with >= 2 keys selected.
    ws.pickKeys(const [
      (layer: 1, frame: 30, property: null),
      (layer: 1, frame: 90, property: null),
    ]);
    final directKeyHit = hitTestTrack(
      ws: ws,
      viewport: viewport,
      rows: rows,
      p: Offset(v.x(30), laneY),
      stretchHandles: (30, 90),
    );
    expect(
      directKeyHit,
      isA<LaneKeyHit>()
          .having((h) => h.property, 'property', 'x')
          .having((h) => h.frame, 'frame', 30),
    );
    expect(cursorForTrackHit(directKeyHit), SystemMouseCursors.click);

    // Outer `[` and `]` bracket grips hit StretchHandleHit cleanly without stealing diamond grabs.
    final grips = stretchHandlePositions(v, 30, 90);
    final leftStretchHit = hitTestTrack(
      ws: ws,
      viewport: viewport,
      rows: rows,
      p: Offset(grips.leftX, laneY),
      stretchHandles: (30, 90),
    );
    expect(
      leftStretchHit,
      isA<StretchHandleHit>().having((h) => h.isLeft, 'isLeft', isTrue),
    );
    expect(
      cursorForTrackHit(leftStretchHit),
      SystemMouseCursors.resizeLeftRight,
    );

    final rightStretchHit = hitTestTrack(
      ws: ws,
      viewport: viewport,
      rows: rows,
      p: Offset(grips.rightX, barY),
      stretchHandles: (30, 90),
    );
    expect(
      rightStretchHit,
      isA<StretchHandleHit>().having((h) => h.isLeft, 'isLeft', isFalse),
    );
  });

  test('direct keyframe at layer start (inF) or end (outF) wins over inner bar trim while outer overhang still trims', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.layers.add(
      Layer(1, 'EdgeKeys', LayerKind.shape, 30, 150, const [30, 150]),
    );

    final viewport = TimelineViewport(() => ws.composition.duration)
      ..layout(trackWidth: 600, rowsHeight: 200, rows: 1);
    addTearDown(viewport.dispose);
    final media = TimelineMediaCache();
    addTearDown(media.dispose);
    final slip = SlipEdit(media: media);
    addTearDown(slip.dispose);
    final rows = TimelineRows(
      workspaceOf: () => ws,
      viewport: viewport,
      media: media,
      slip: slip,
    );
    addTearDown(rows.dispose);
    rows.layOut();

    final v = viewport.view;
    final barY = TimelineMetrics.row * 0.5;

    // Directly on the keyframe diamond at inF / outF -> grabs the keyframe, NOT BarTrimHit.
    expect(
      hitTestTrack(
        ws: ws,
        viewport: viewport,
        rows: rows,
        p: Offset(v.x(30), barY),
      ),
      isA<BarKeyHit>().having((h) => h.frame, 'frame', 30),
    );
    expect(
      hitTestTrack(
        ws: ws,
        viewport: viewport,
        rows: rows,
        p: Offset(v.x(150), barY),
      ),
      isA<BarKeyHit>().having((h) => h.frame, 'frame', 150),
    );

    // Outer trim overhang outside the bar edge still trims cleanly.
    expect(
      hitTestTrack(
        ws: ws,
        viewport: viewport,
        rows: rows,
        p: Offset(v.x(30) - 5, barY),
      ),
      isA<BarTrimHit>().having((h) => h.isHead, 'isHead', isTrue),
    );
    expect(
      hitTestTrack(
        ws: ws,
        viewport: viewport,
        rows: rows,
        p: Offset(v.x(150) + 5, barY),
      ),
      isA<BarTrimHit>().having((h) => h.isHead, 'isHead', isFalse),
    );
  });
}
