// Messy Comp architectural invariant tests for the Flutter timeline:
// enforces locality of drags, LoopRange independence, Spacebar focus immunity,
// and zero stale previews on cancel/Escape.
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/workspace/commands/keymap.dart'
    show Keymap, KeymapShortcuts, activatorOf;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/group_links.dart';
import 'package:motolii/workspace/stage/stage_trail.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/ruler_marks.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_span_drag.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/timeline/track_drag.dart';

({
  WorkspaceController ws,
  TimelineViewport vp,
  TimelineMediaCache media,
  SlipEdit slip,
  TimelineRows rows,
  TrackDrag drag,
  RulerMarks ruler,
})
buildMessyComp() {
  final ws = WorkspaceController();
  ws.composition.frameRate = 60;
  ws.composition.duration = 480;
  ws.layers.addAll([
    Layer(1, 'Shape A', LayerKind.shape, 30, 210, const [30, 120, 210]),
    Layer(2, 'Shape B', LayerKind.shape, 120, 360, const [150, 300]),
    Layer(3, 'Text A', LayerKind.text, 60, 210, const [60, 180]),
    Layer(4, 'Text B', LayerKind.text, 240, 450, const [270, 420]),
    Layer(5, 'Parent Group', LayerKind.group, 60, 360, const []),
    Layer(6, 'Child 1', LayerKind.shape, 90, 210, const [90, 180], parent: 5),
    Layer(7, 'Child 2', LayerKind.shape, 150, 300, const [150, 270], parent: 5),
    Layer(8, 'Linked Group', LayerKind.group, 0, 360, const [0, 240]),
  ]);
  final vp = TimelineViewport(() => ws.composition.duration)
    ..layout(trackWidth: 960, rowsHeight: 300, rows: 8);
  final media = TimelineMediaCache();
  final slip = SlipEdit(media: media);
  final rows = TimelineRows(
    workspaceOf: () => ws,
    viewport: vp,
    media: media,
    slip: slip,
  )..layOut();
  final drag = TrackDrag(
    workspaceOf: () => ws,
    viewport: vp,
    rows: rows,
    slip: slip,
    snapTo: (_) => null,
  );
  final ruler = RulerMarks(
    workspaceOf: () => ws,
    viewport: vp,
    snapTo: (_) => null,
  )..takeWorkArea();
  return (
    ws: ws,
    vp: vp,
    media: media,
    slip: slip,
    rows: rows,
    drag: drag,
    ruler: ruler,
  );
}

void main() {
  test('Locality: dragging one bar or keyframe never previews or mutates untouched layers', () {
    final c = buildMessyComp();
    addTearDown(() {
      c.drag.dispose();
      c.ruler.dispose();
      c.slip.dispose();
      c.media.dispose();
      c.vp.dispose();
      c.ws.dispose();
    });
    final snapSpans = {for (final l in c.ws.layers) l.id: (l.inF, l.outF)};

    // Bar locality via TimelineSpanDrag: moving Shape A (+120f) must leave all other 7 layers untouched.
    final span = TimelineSpanDrag()
      ..beginBar(
        kind: SpanDragKind.bar,
        block: const SpanBlock(
          leadId: 1,
          leadIn: 30,
          leadOut: 210,
          minIn: 30,
          maxOut: 210,
          memberIds: {1},
        ),
        grabFrame: 80.0,
      );
    expect(span.updateBar(200.0), isTrue);
    expect(span.previewBar(1, 30, 210), (inF: 150, outF: 330));
    for (final l in c.ws.layers) {
      if (l.id == 1) continue;
      expect(
        span.previewBar(l.id, l.inF, l.outF),
        isNull,
        reason: 'untouched layer ${l.id} must not preview during Shape A drag',
      );
      expect((l.inF, l.outF), snapSpans[l.id]);
    }
    span.clear();
    expect(span.active, isFalse);

    // Keyframe locality via TimelineSpanDrag: sliding Shape A key @120 (+40f) leaves all other layers' keys untouched.
    span.beginKeySlide(
      keys: const [(layer: 1, frame: 120, property: null)],
      grabFrame: 120.0,
      snapAnchorFrame: 120,
    );
    expect(span.updateKeySlide(160.0, stagger: false), isTrue);
    expect(span.previewKeyFrame(1, 120), 160);
    for (final l in c.ws.layers) {
      if (l.id == 1) continue;
      for (final kf in l.keys) {
        expect(span.previewKeyFrame(l.id, kf), kf);
      }
    }
    span.clear();
    expect(span.active, isFalse);
    expect(span.previewKeyFrame(1, 120), 120);
  });

  test('LoopRange independence: dragging loop brace never mutates layer spans or duration', () {
    final c = buildMessyComp();
    addTearDown(() {
      c.drag.dispose();
      c.ruler.dispose();
      c.slip.dispose();
      c.media.dispose();
      c.vp.dispose();
      c.ws.dispose();
    });
    c.vp.setZoom(0.5, anchor: 0);
    final v = c.vp.view;
    final beforeDuration = c.ws.composition.duration;
    final beforeSpans = {for (final l in c.ws.layers) l.id: (l.inF, l.outF)};

    // Extend right loop handle far past duration (480 -> 840).
    c.ruler.down(Offset(v.x(480), 6));
    c.ruler.move(Offset(v.x(840), 6));
    expect(c.ruler.workOut, 840);
    expect(c.ws.composition.duration, beforeDuration);
    for (final l in c.ws.layers) {
      expect((l.inF, l.outF), beforeSpans[l.id]);
    }
    c.ruler.cancel();
    expect(c.ruler.isDragging, isFalse);
    expect(c.ruler.activeLoopDrag, isNull);
  });

  test('Zero stale previews after cancel across consecutive drags', () {
    final c = buildMessyComp();
    addTearDown(() {
      c.drag.dispose();
      c.ruler.dispose();
      c.slip.dispose();
      c.media.dispose();
      c.vp.dispose();
      c.ws.dispose();
    });
    final v = c.vp.view;

    // Consecutive marquee + ruler drags leave zero stale preview state after cancel.
    c.drag.down(const Offset(10, 260));
    c.drag.move(const Offset(240, 290));
    expect(c.drag.selectionBox, isNotNull);
    c.drag.up(keep: false);
    expect(c.drag.phase, TimelineDragPhase.idle);
    expect(c.drag.snappedAt, isNull);
    expect(c.drag.selectionBox, isNull);

    c.ruler.down(Offset(v.x(480), 6));
    c.ruler.move(Offset(v.x(300), 6));
    expect(c.ruler.isDragging, isTrue);
    c.ruler.cancel();
    expect(c.ruler.isDragging, isFalse);
    expect(c.ruler.activeLoopDrag, isNull);

    // Consecutive TimelineSpanDrag drags across Shape A -> cancel -> Shape B -> cancel leave zero stale previews.
    final span = TimelineSpanDrag()
      ..beginBar(
        kind: SpanDragKind.bar,
        block: const SpanBlock(
          leadId: 1,
          leadIn: 30,
          leadOut: 210,
          minIn: 30,
          maxOut: 210,
          memberIds: {1},
        ),
        grabFrame: 80.0,
      );
    span.updateBar(180.0);
    expect(span.previewBar(1, 30, 210), (inF: 130, outF: 310));
    span.clear();
    expect(span.previewBar(1, 30, 210), isNull);

    span.beginBar(
      kind: SpanDragKind.bar,
      block: const SpanBlock(
        leadId: 2,
        leadIn: 120,
        leadOut: 360,
        minIn: 120,
        maxOut: 360,
        memberIds: {2},
      ),
      grabFrame: 210.0,
    );
    span.updateBar(290.0);
    expect(span.previewBar(1, 30, 210), isNull);
    expect(span.previewBar(2, 120, 360), (inF: 200, outF: 440));
    span.clear();
    expect(span.previewBar(2, 120, 360), isNull);
  });

  testWidgets(
    'Spacebar focus immunity: toggles playback even after button tap, ignores repeats, yields to EditableText',
    (tester) async {
      var playing = false;
      var buttonPresses = 0;
      final editorFocus = FocusNode();
      final editorController = TextEditingController();
      addTearDown(() {
        editorFocus.dispose();
        editorController.dispose();
      });

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: KeymapShortcuts(
            keymap: Keymap([(activatorOf('space')!, 'play.continue')]),
            commands: {'play.continue': () => playing = !playing},
            child: Column(
              children: [
                Pressable(
                  onTap: () => buttonPresses++,
                  builder: (_, _) => const Text('Action'),
                ),
                EditableText(
                  controller: editorController,
                  focusNode: editorFocus,
                  style: const TextStyle(color: Color(0xFFFFFFFF)),
                  cursorColor: const Color(0xFFFFFFFF),
                  backgroundCursorColor: const Color(0xFF000000),
                ),
              ],
            ),
          ),
        ),
      );

      // Tap button, then press Space -> toggles playback, never re-fires button.
      await tester.tap(find.text('Action'));
      await tester.pump();
      expect(buttonPresses, 1);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(playing, isTrue);
      expect(buttonPresses, 1);

      // Holding Space (KeyRepeatEvent) must not flicker playback.
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(playing, isTrue);

      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(playing, isFalse);

      // Focusing EditableText yields Space to text input.
      editorFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(playing, isFalse);
    },
  );

  test('StageTrail.sampleKeyPoints emits zero diamonds on 0-key procedural paths and exact points on keyed paths', () {
    const pts = [Offset(0, 0), Offset(50, 0), Offset(100, 0)];
    // Procedural (Each-group / signal driven) path with 0 position keys -> zero diamonds.
    expect(StageTrail.sampleKeyPoints(pts, 0.0, 2.0, const []), isEmpty);
    // Keyed path with keys at 0.0s, 1.0s, 2.0s (with duplicates across x/y) -> deduplicated exact points.
    final kps = StageTrail.sampleKeyPoints(pts, 0.0, 2.0, const [
      0.0,
      1.0,
      1.0,
      2.0,
    ]);
    expect(kps, const [Offset(0, 0), Offset(50, 0), Offset(100, 0)]);

    // Typed Layer.groupLinks SSOT flows cleanly through linkedMembersOf / linkingGroupsOf.
    final g = Layer(
      10,
      'G',
      LayerKind.group,
      0,
      120,
      const [],
      groupLinks: const [1, 2],
      groupEach: true,
    );
    final a = Layer(1, 'A', LayerKind.shape, 0, 120, const []);
    final b = Layer(2, 'B', LayerKind.shape, 0, 120, const []);
    expect(linkedMembersOf(g), const [1, 2]);
    expect(linkingGroupsOf([g, a, b], 2).map((l) => l.id), const [10]);
  });
}
