// Reference state-machine and mathematical invariant tests for timeline pointer interactions:
// continuous grab precision, scale freeze across right-edge extension, direct-diamond vs outer-bracket
// priority, and clean idle reset on cancel/Escape.
import 'package:flutter/services.dart' show SystemMouseCursors;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/ruler_marks.dart';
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

  test('Ableton 2-tier ruler: hover zones/cursors, paint new loop range activates Loop, and Loop ON/OFF playback start', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.composition.frameRate = 60;
    ws.composition.duration = 600;
    timeline_service.setLooping(ws, false);

    final vp = TimelineViewport(() => ws.composition.duration)
      ..layout(trackWidth: 600, rowsHeight: 200, rows: 1);
    addTearDown(vp.dispose);

    final ruler = RulerMarks(
      workspaceOf: () => ws,
      viewport: vp,
      snapTo: (_) => null,
    );
    addTearDown(ruler.dispose);
    ruler.takeWorkArea();

    final v = vp.view;
    final topY = TimelineMetrics.band * 0.5;
    final scrubY = TimelineMetrics.band + 10.0;

    // Hovering left/right loop handles gives resize cursor; bottom tier is scrub.
    ruler.hover(Offset(v.x(0), topY));
    expect(ruler.hoverZone, RulerHover.loopIn);
    expect(ruler.cursorNotifier.value, SystemMouseCursors.resizeLeftRight);

    ruler.hover(Offset(v.x(600), topY));
    expect(ruler.hoverZone, RulerHover.loopOut);
    expect(ruler.cursorNotifier.value, SystemMouseCursors.resizeLeftRight);

    ruler.hover(Offset(v.x(300), scrubY));
    expect(ruler.hoverZone, RulerHover.scrub);

    // Dragging across the top Loop Brace lane paints a new loop range and activates Loop ON.
    var tapped = false;
    ruler.pointerDown(1, Offset(v.x(120), topY));
    ruler.pointerMove(1, Offset(v.x(300), topY));
    expect(ruler.workIn, 120);
    expect(ruler.workOut, 300);

    // Hovering the narrowed loop body shows grab cursor.
    ruler.hover(Offset(v.x(210), topY));
    expect(ruler.hoverZone, RulerHover.loopBody);

    ruler.pointerUp(
      1,
      Offset(v.x(300), topY),
      onTap: (_) => tapped = true,
      onDoubleTap: (_) {},
    );
    expect(tapped, isFalse);
    expect(timeline_service.isLooping(ws), isTrue);

    // Dragging left handle resizes workIn cleanly; dragging right handle resizes workOut cleanly.
    ruler.pointerDown(2, Offset(v.x(0), topY));
    ruler.pointerMove(2, Offset(v.x(120), topY));
    expect(ruler.workIn, 120);
    expect(ruler.workOut, 600);
    ruler.pointerCancel(2);

    // Loop OFF continues freely from current frame (even at/past auto-end);
    // Loop ON rewinds into the loop range.
    timeline_service.setLooping(ws, false);
    ws.frame = 600;
    ws.playing = true;
    expect(ws.frame, 600);
    ws.playing = false;

    timeline_service.setLooping(ws, true);
    ws.frame = 600;
    ws.playing = true;
    expect(ws.frame, 0);
    ws.playing = false;
  });

  test('Ableton non-stop playback: seek, live edits, ruler vertical zoom, and Time Selection never kill playback', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.composition.frameRate = 60;
    ws.composition.duration = 600;
    ws.playing = true;
    expect(ws.playing, isTrue);

    // Seeking playhead mid-playback moves frame & insertFrame WITHOUT stopping playback.
    ws.seek(180, setInsert: true);
    expect(ws.playing, isTrue);
    expect(ws.frame, 180);
    expect(ws.playhead.insertFrame, 180);

    // LiveEdit entry points (Inspector sliders, bar drags, keyframe overlay, ease moves) never kill playback.
    ws.live.hold(1);
    expect(ws.playing, isTrue);
    ws.live.holdBars(const [1]);
    expect(ws.playing, isTrue);
    ws.live.holdKeyOverlay();
    expect(ws.playing, isTrue);
    ws.live.move((_) => const []);
    expect(ws.playing, isTrue);

    // Time Selection orders endpoints and surfaces via activeTimeRange without stopping playback.
    ws.setTimeSelection(300, 120);
    expect(ws.timeSelection, (120, 300));
    expect(timeline_service.activeTimeRange(ws), (120, 300));
    expect(ws.playing, isTrue);

    // Vertical drag on the bottom ruler timecode lane acts as Ableton magnifying-glass zoom.
    final vp = TimelineViewport(() => ws.composition.duration)
      ..layout(trackWidth: 600, rowsHeight: 200, rows: 1);
    addTearDown(vp.dispose);
    final ruler = RulerMarks(
      workspaceOf: () => ws,
      viewport: vp,
      snapTo: (_) => null,
    );
    addTearDown(ruler.dispose);
    var followPaused = false;
    ruler.onViewportInteracted = () => followPaused = true;

    final startZoom = vp.zoom;
    final startPos = Offset(vp.view.x(240), TimelineMetrics.band + 10);
    ruler.pointerDown(1, startPos);
    ruler.pointerMove(1, startPos + const Offset(0, 60));
    expect(vp.zoom, greaterThan(startZoom));
    expect(followPaused, isTrue);
    expect(ruler.cursorNotifier.value, SystemMouseCursors.resizeUpDown);
    expect(ws.playing, isTrue);
    ruler.pointerUp(
      1,
      startPos + const Offset(0, 60),
      onTap: (_) {},
      onDoubleTap: (_) {},
    );
    ws.playing = false;
  });

  test('infinite open canvas: playhead, time selection, loop brace, and Loop OFF playback never hit a duration wall', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.composition.frameRate = 60;
    ws.composition.duration = 480; // 8s current auto-end

    // Playhead seeks freely past current auto-end (e.g. 20s = 1200f), floored at 0.
    ws.seek(1200, setInsert: true);
    expect(ws.frame, 1200);
    expect(ws.playhead.insertFrame, 1200);
    ws.frame = -30;
    expect(ws.frame, 0);

    // Loop OFF playback starting past auto-end stays at 1200f without rewinding to 0.
    ws.playhead.looping.value = false;
    ws.frame = 1200;
    ws.playing = true;
    expect(ws.playing, isTrue);
    expect(ws.frame, 1200);
    ws.playing = false;

    // Time Selection extends freely past current auto-end.
    ws.setTimeSelection(600, 1500);
    expect(ws.timeSelection, (600, 1500));

    // Dragging the Loop Brace right handle extends cleanly past auto-end (480f -> 960f).
    final vp = TimelineViewport(() => ws.composition.duration)
      ..layout(trackWidth: 1000, rowsHeight: 200, rows: 1)
      ..setZoom(0.4, anchor: 0);
    addTearDown(vp.dispose);
    final ruler = RulerMarks(
      workspaceOf: () => ws,
      viewport: vp,
      snapTo: (_) => null,
    )..takeWorkArea();
    addTearDown(ruler.dispose);
    expect(ruler.workOut, 480);

    final outPos = Offset(vp.view.x(480), 6);
    ruler.down(outPos);
    ruler.move(Offset(vp.view.x(960), 6));
    expect(ruler.workOut, 960);
    ruler.cancel();
  });
}
