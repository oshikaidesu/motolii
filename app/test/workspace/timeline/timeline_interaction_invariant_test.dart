// Reference state-machine and mathematical invariant tests for timeline pointer interactions:
// continuous grab precision, scale freeze across right-edge extension, direct-diamond vs outer-bracket
// priority, and clean idle reset on cancel/Escape.
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_hit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_span_drag.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/timeline/track_drag.dart';

void main() {
  test('TimelineSpanDrag keyframe slide uses continuous grabFrame with zero sub-frame pickup jump', () {
    final drag = TimelineSpanDrag();
    // Pointer grabbed slightly right of keyframe center (300.4 instead of 300.0).
    drag.beginKeySlide(
      keys: const [(layer: 1, frame: 300, property: 'rotate')],
      grabFrame: 300.4,
      snapAnchorFrame: 300,
    );

    // Tiny pointer jitter of +0.2f (300.6) stays at delta 0 — no 1-frame snap jump!
    expect(drag.updateKeySlide(300.6, stagger: false), isFalse);
    expect(drag.previewKeyFrame(1, 300, property: 'rotate'), 300);

    // Exact +46.0f drag (300.4 -> 346.4) yields exact frame 346.
    expect(drag.updateKeySlide(346.4, stagger: false), isTrue);
    expect(drag.previewKeyFrame(1, 300, property: 'rotate'), 346);

    // Returning to exact start resets moved to false.
    expect(drag.updateKeySlide(300.4, stagger: false), isTrue);
    expect(drag.moved, isFalse);
  });

  test('TrackDrag phase transitions cleanly across idle -> armed -> marquee -> idle and pointerCancel', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.composition.frameRate = 60;
    ws.composition.duration = 480;
    ws.layers.add(
      Layer(
        1,
        'Group',
        LayerKind.group,
        0,
        480,
        const [60, 300],
        lanes: const [
          Lane(
            name: 'rotate',
            label: 'Rotation',
            card: 'Transform',
            at: [1.0, 5.0],
            values: [0, 90],
            curves: [],
          ),
        ],
      ),
    );
    ws.turnGroup(1);

    TrackDrag? drag;
    final vp = TimelineViewport(
      () => ws.composition.duration,
      dragExtent: () => drag?.liveMaxFrame ?? 0,
    )..layout(trackWidth: 600, rowsHeight: 200, rows: 2);
    addTearDown(vp.dispose);
    final media = TimelineMediaCache();
    addTearDown(media.dispose);
    final slip = SlipEdit(media: media);
    addTearDown(slip.dispose);
    final rows = TimelineRows(
      workspaceOf: () => ws,
      viewport: vp,
      media: media,
      slip: slip,
    );
    addTearDown(rows.dispose);
    rows.layOut();

    drag = TrackDrag(
      workspaceOf: () => ws,
      viewport: vp,
      rows: rows,
      slip: slip,
      snapTo: (_) => null,
    );
    addTearDown(drag.dispose);

    expect(drag.phase, TimelineDragPhase.idle);

    // Pointer down on empty space arms the state machine.
    final blank = Offset(vp.view.x(400), TimelineMetrics.row * 1.5);
    drag.pointerDown(1, blank);
    expect(drag.phase, TimelineDragPhase.armed);

    // Moving past drag slop transitions cleanly to marquee.
    drag.pointerMove(1, blank + const Offset(25, 0));
    expect(drag.phase, TimelineDragPhase.marquee);

    // Pointer cancel returns cleanly to idle with no lingering selection box.
    drag.pointerCancel(1);
    expect(drag.phase, TimelineDragPhase.idle);
    expect(drag.selectionBox, isNull);
  });

  test('viewport scale stays frozen when extending keyframes past composition duration', () {
    var liveMax = 0;
    final vp = TimelineViewport(() => 480, dragExtent: () => liveMax)
      ..layout(trackWidth: 600, rowsHeight: 200, rows: 2);
    addTearDown(vp.dispose);

    final beforeScale = vp.pixelsPerFrame;
    vp.freezeScale();
    liveMax = 900; // Dragged far past composition duration (480).
    // Pixels-per-frame MUST remain strictly identical while dragging so pointer-to-frame mapping never accelerates.
    expect(vp.pixelsPerFrame, beforeScale);
  });

  test('2-keyframe selection never hijacks direct diamond grab into stretch on either lane or bar', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.composition.frameRate = 60;
    ws.composition.duration = 480;
    ws.layers.add(
      Layer(
        1,
        'Group',
        LayerKind.group,
        0,
        480,
        const [120, 300],
        lanes: const [
          Lane(
            name: 'rotate',
            label: 'Rotation',
            card: 'Transform',
            at: [2.0, 5.0],
            values: [0, 180],
            curves: [],
          ),
        ],
      ),
    );
    ws.turnGroup(1);
    ws.pickKeys(const [
      (layer: 1, frame: 120, property: 'rotate'),
      (layer: 1, frame: 300, property: 'rotate'),
    ]);

    final vp = TimelineViewport(() => 480)
      ..layout(trackWidth: 720, rowsHeight: 200, rows: 2);
    addTearDown(vp.dispose);
    final media = TimelineMediaCache();
    addTearDown(media.dispose);
    final slip = SlipEdit(media: media);
    addTearDown(slip.dispose);
    final rows = TimelineRows(
      workspaceOf: () => ws,
      viewport: vp,
      media: media,
      slip: slip,
    );
    addTearDown(rows.dispose);
    rows.layOut();

    final v = vp.view;
    final barY = TimelineMetrics.row * 0.5;
    final laneY = TimelineMetrics.row * 1.5;

    // Clicking directly on either endpoint diamond (120 or 300) hits the keyframe, NOT StretchHandleHit.
    for (final f in const [120, 300]) {
      expect(
        hitTestTrack(
          ws: ws,
          viewport: vp,
          rows: rows,
          p: Offset(v.x(f), laneY),
          stretchHandles: (120, 300),
        ),
        isA<LaneKeyHit>().having((h) => h.frame, 'frame', f),
      );
      expect(
        hitTestTrack(
          ws: ws,
          viewport: vp,
          rows: rows,
          p: Offset(v.x(f), barY),
          stretchHandles: (120, 300),
        ),
        isA<BarKeyHit>().having((h) => h.frame, 'frame', f),
      );
    }

    // Grabbing the outer `[` and `]` brackets still hits StretchHandleHit cleanly.
    final grips = stretchHandlePositions(v, 120, 300);
    expect(
      hitTestTrack(
        ws: ws,
        viewport: vp,
        rows: rows,
        p: Offset(grips.leftX, laneY),
        stretchHandles: (120, 300),
      ),
      isA<StretchHandleHit>().having((h) => h.isLeft, 'isLeft', isTrue),
    );
    expect(
      hitTestTrack(
        ws: ws,
        viewport: vp,
        rows: rows,
        p: Offset(grips.rightX, laneY),
        stretchHandles: (120, 300),
      ),
      isA<StretchHandleHit>().having((h) => h.isLeft, 'isLeft', isFalse),
    );
  });
}
