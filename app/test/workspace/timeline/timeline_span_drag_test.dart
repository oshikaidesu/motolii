import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/timeline/frame_snap.dart';
import 'package:motolii/workspace/state/timeline/timeline_grid.dart';
import 'package:motolii/workspace/timeline/timeline_span_drag.dart';

void main() {
  group('TimelineSpanDrag bar/group range moves', () {
    test('moves lead, multi-selected peers, and descendants in lockstep and clamps to minIn >= 0', () {
      final drag = TimelineSpanDrag();
      drag.beginBar(
        kind: SpanDragKind.bar,
        block: const SpanBlock(
          leadId: 2,
          leadIn: 30,
          leadOut: 90,
          memberIds: {2, 5, 6},
          minIn: 10,
          maxOut: 120,
        ),
        grabFrame: 40,
      );

      expect(drag.updateBar(55), isTrue);
      expect(drag.delta, 15);
      expect(drag.previewBar(2, 30, 90), (inF: 45, outF: 105));
      expect(drag.previewBar(5, 10, 50), (inF: 25, outF: 65));
      expect(drag.previewBar(6, 60, 120), (inF: 75, outF: 135));
      expect(drag.previewBar(99, 0, 100), isNull);
      expect(drag.previewKeyFrame(5, 20), 35);

      // Quantized to the same frame -> returns false (no redundant repaint).
      expect(drag.updateBar(55.2), isFalse);

      // Dragging left past group minIn clamps at -minIn (-10) so no member goes negative.
      expect(drag.updateBar(0), isTrue);
      expect(drag.delta, -10);
      expect(drag.previewBar(5, 10, 50), (inF: 0, outF: 40));
      expect(drag.previewBar(2, 30, 90), (inF: 20, outF: 80));
    });

    test('snaps group outer bounds (minIn/maxOut) as well as lead bounds', () {
      final drag = TimelineSpanDrag();
      drag.beginBar(
        kind: SpanDragKind.bar,
        block: const SpanBlock(
          leadId: 2,
          leadIn: 30,
          leadOut: 90,
          memberIds: {2, 5},
          minIn: 10,
          maxOut: 120,
        ),
        grabFrame: 40,
      );
      const snap = FrameSnap(
        targets: [SnapTarget(150, SnapKind.playhead)],
        beats: null,
        pixelsPerFrame: 2.0,
      );
      // Moving +28 puts block maxOut (120 + 28 = 148) within snap reach of 150 -> snaps to +30.
      expect(drag.updateBar(68, snap: snap.snap), isTrue);
      expect(drag.delta, 30);
      expect(drag.snappedAt, const SnapTarget(150, SnapKind.playhead));
    });

    test(
      'clamps head/tail trims to 1-frame minimum and media source bounds',
      () {
        final drag = TimelineSpanDrag();
        drag.beginBar(
          kind: SpanDragKind.head,
          block: const SpanBlock(
            leadId: 1,
            leadIn: 40,
            leadOut: 80,
            memberIds: {1},
            minIn: 40,
            maxOut: 80,
            sourceBounds: (20, 100),
          ),
          grabFrame: 40,
        );

        // Past source head (20) -> clamps at -20 and flags head limit.
        expect(drag.updateBar(10), isTrue);
        expect(drag.delta, -20);
        expect(drag.limitEdge, (id: 1, isHead: true));
        expect(drag.previewBar(1, 40, 80), (inF: 20, outF: 80));

        // Past tail - 1 -> clamps at +39 (keeps 1-frame bar).
        expect(drag.updateBar(95), isTrue);
        expect(drag.delta, 39);
        expect(drag.limitEdge, isNull);
        expect(drag.previewBar(1, 40, 80), (inF: 79, outF: 80));
        expect(drag.targetLeadSpan, (inF: 79, outF: 80));

        // Mid-commit snapshot refresh with already-updated bounds does not double-apply delta.
        expect(drag.previewBar(1, 79, 80), (inF: 79, outF: 80));
      },
    );

    test('tail trim computes authoritative targetLeadSpan from immutable start snapshot and resets moved at delta 0', () {
      final drag = TimelineSpanDrag();
      drag.beginBar(
        kind: SpanDragKind.tail,
        block: const SpanBlock(
          leadId: 1,
          leadIn: 0,
          leadOut: 480,
          memberIds: {1},
          minIn: 0,
          maxOut: 480,
        ),
        grabFrame: 480,
      );

      expect(drag.updateBar(360), isTrue);
      expect(drag.targetLeadSpan, (inF: 0, outF: 360));
      expect(drag.moved, isTrue);

      // Returning to the original tail frame marks moved false (zero-op release = no undo step).
      expect(drag.updateBar(480), isTrue);
      expect(drag.targetLeadSpan, (inF: 0, outF: 480));
      expect(drag.moved, isFalse);
    });
  });

  group('TimelineSpanDrag keyframe slide, stagger, and stretch', () {
    test(
      'slides and staggers keyframes from original positions without drift',
      () {
        final drag = TimelineSpanDrag();
        drag.beginKeySlide(
          keys: const [
            (layer: 1, frame: 10, property: null),
            (layer: 1, frame: 30, property: null),
            (layer: 2, frame: 50, property: null),
          ],
          grabFrame: 10,
        );

        expect(drag.updateKeySlide(20, stagger: false), isTrue);
        expect(drag.previewKeyFrame(1, 10), 20);
        expect(drag.previewKeyFrame(1, 30), 40);
        expect(drag.previewKeyFrame(2, 50), 60);
        expect(drag.moved, isTrue);

        // Dragging back to the starting frame yields moved == false (no empty undo step).
        expect(drag.updateKeySlide(10, stagger: false), isTrue);
        expect(drag.moved, isFalse);

        // Dragging left past 0 clamps as a group (-10), preserving relative spacing (0, 20, 40).
        expect(drag.updateKeySlide(-20, stagger: false), isTrue);
        expect(drag.previewKeyFrame(1, 10), 0);
        expect(drag.previewKeyFrame(1, 30), 20);
        expect(drag.previewKeyFrame(2, 50), 40);

        // Toggle stagger on: 0%, 50%, 100% of delta (+10).
        expect(drag.updateKeySlide(20, stagger: true), isTrue);
        expect(drag.previewKeyFrame(1, 10), 10);
        expect(drag.previewKeyFrame(1, 30), 35);
        expect(drag.previewKeyFrame(2, 50), 60);
      },
    );

    test(
      'scopes property-lane keyframe previews so sibling lanes stay fixed',
      () {
        final drag = TimelineSpanDrag();
        drag.beginKeySlide(
          keys: const [
            (layer: 1, frame: 30, property: 'opacity'),
            (layer: 1, frame: 60, property: 'x'),
          ],
          grabFrame: 30,
        );

        expect(drag.updateKeySlide(45, stagger: false), isTrue);
        expect(drag.previewKeyFrame(1, 30, property: 'opacity'), 45);
        expect(drag.previewKeyFrame(1, 30, property: 'x'), 30);
        expect(drag.previewKeyFrame(1, 60, property: 'x'), 75);
        expect(drag.previewKeyFrame(1, 60, property: 'opacity'), 60);
      },
    );

    test(
      'stretches proportionally, reverses past anchor, and snaps to targets',
      () {
        final drag = TimelineSpanDrag();
        drag.beginKeyStretch(
          keys: const [
            (layer: 1, frame: 10, property: null),
            (layer: 1, frame: 20, property: null),
            (layer: 1, frame: 30, property: null),
          ],
          anchorFrame: 10,
          fromFrame: 10,
          toFrame: 30,
        );

        // Stretch span 20 -> 40 (2x): 10, 20, 30 -> 10, 30, 50.
        expect(drag.updateKeyStretch(50), isTrue);
        expect(drag.previewKeyFrame(1, 10), 10);
        expect(drag.previewKeyFrame(1, 20), 30);
        expect(drag.previewKeyFrame(1, 30), 50);
        expect(drag.liveStretchHandles, (10, 50));

        // Stretch back to 30 (1x): returns to exact original frames and moved becomes false.
        expect(drag.updateKeyStretch(30), isTrue);
        expect(drag.previewKeyFrame(1, 10), 10);
        expect(drag.previewKeyFrame(1, 20), 20);
        expect(drag.previewKeyFrame(1, 30), 30);
        expect(drag.moved, isFalse);

        // Dragging past anchor (10) to frame 0 reverses keyframes smoothly (30 -> 0, 20 -> 5, 10 -> 10).
        expect(drag.updateKeyStretch(0), isTrue);
        expect(drag.previewKeyFrame(1, 10), 10);
        expect(drag.previewKeyFrame(1, 20), 5);
        expect(drag.previewKeyFrame(1, 30), 0);
        expect(drag.liveStretchHandles, (0, 10));

        // Stretch handle snaps to nearby target (e.g. playhead at 50 when dragging to 49).
        const snap = FrameSnap(
          targets: [SnapTarget(50, SnapKind.playhead)],
          beats: null,
          pixelsPerFrame: 2.0,
        );
        expect(drag.updateKeyStretch(49, snap: snap.snap), isTrue);
        expect(drag.previewKeyFrame(1, 30), 50);
        expect(drag.snappedAt, const SnapTarget(50, SnapKind.playhead));
      },
    );
  });

  group('TimelineSpanDrag Option+drag group bulk trim', () {
    test('tail extend follows flush children, leaves earlier ends intact, and live-toggles with Option', () {
      final drag = TimelineSpanDrag();
      drag.beginBar(
        kind: SpanDragKind.tail,
        block: const SpanBlock(
          leadId: 1,
          leadIn: 10,
          leadOut: 100,
          memberIds: {1},
          minIn: 10,
          maxOut: 100,
          childSpans: {
            2: (inF: 10, outF: 100), // flush with tail
            3: (inF: 10, outF: 60), // ends earlier intentionally
            4: (inF: 40, outF: 99), // within 1 frame of tail
          },
        ),
        grabFrame: 100,
      );

      // Plain drag (trimChildren: false) leaves children untouched.
      expect(drag.updateBar(140, trimChildren: false), isTrue);
      expect(drag.isTrimmingChildren, isFalse);
      expect(drag.previewBar(1, 10, 100), (inF: 10, outF: 140));
      expect(drag.previewBar(2, 10, 100), isNull);
      expect(drag.targetChildSpans, isEmpty);

      // Pressing Option mid-drag immediately previews bulk trim on flush children.
      expect(drag.updateBar(140, trimChildren: true), isTrue);
      expect(drag.isTrimmingChildren, isTrue);
      expect(drag.previewBar(2, 10, 100), (inF: 10, outF: 140));
      expect(drag.previewBar(3, 10, 60), isNull);
      expect(drag.previewBar(4, 40, 99), (inF: 40, outF: 140));
      expect(drag.targetChildSpans, {
        2: (inF: 10, outF: 140),
        4: (inF: 40, outF: 140),
      });

      // Releasing Option mid-drag reverts children cleanly before release.
      expect(drag.updateBar(140, trimChildren: false), isTrue);
      expect(drag.isTrimmingChildren, isFalse);
      expect(drag.previewBar(2, 10, 100), isNull);
      expect(drag.targetChildSpans, isEmpty);
    });

    test('tail shrink clamps protruding children and leaves non-overlapping children valid', () {
      final drag = TimelineSpanDrag();
      drag.beginBar(
        kind: SpanDragKind.tail,
        block: const SpanBlock(
          leadId: 1,
          leadIn: 0,
          leadOut: 120,
          memberIds: {1},
          minIn: 0,
          maxOut: 120,
          childSpans: {
            2: (inF: 0, outF: 120),
            3: (inF: 20, outF: 90),
            4: (inF: 0, outF: 40), // already shorter than newOut
            5: (inF: 80, outF: 120), // starts after newOut (60)
          },
        ),
        grabFrame: 120,
      );

      expect(drag.updateBar(60, trimChildren: true), isTrue);
      expect(drag.targetChildSpans, {
        2: (inF: 0, outF: 60),
        3: (inF: 20, outF: 60),
      });
      expect(drag.previewBar(4, 0, 40), isNull);
      expect(drag.previewBar(5, 80, 120), isNull);
    });

    test(
      'head extend/shrink follows flush heads and clamps protruding heads',
      () {
        final drag = TimelineSpanDrag();
        drag.beginBar(
          kind: SpanDragKind.head,
          block: const SpanBlock(
            leadId: 1,
            leadIn: 30,
            leadOut: 120,
            memberIds: {1},
            minIn: 30,
            maxOut: 120,
            childSpans: {
              2: (inF: 30, outF: 120), // flush with head
              3: (inF: 50, outF: 120), // starts later
              4: (inF: 31, outF: 70), // within 1 frame of head
            },
          ),
          grabFrame: 30,
        );

        // Extend left 30 -> 10: flush children (2, 4) extend left; later child (3) stays at 50.
        expect(drag.updateBar(10, trimChildren: true), isTrue);
        expect(drag.targetChildSpans, {
          2: (inF: 10, outF: 120),
          4: (inF: 10, outF: 70),
        });
        expect(drag.previewBar(3, 50, 120), isNull);

        // Shrink right 30 -> 60: all children starting before 60 and ending after 60 trim to 60.
        expect(drag.updateBar(60, trimChildren: true), isTrue);
        expect(drag.targetChildSpans, {
          2: (inF: 60, outF: 120),
          3: (inF: 60, outF: 120),
          4: (inF: 60, outF: 70),
        });
      },
    );

    test('multi-bar trim clamps each peer video to its own sourceBounds', () {
      final drag = TimelineSpanDrag();
      drag.beginBar(
        kind: SpanDragKind.tail,
        block: const SpanBlock(
          leadId: 1,
          leadIn: 10,
          leadOut: 50,
          memberIds: {1},
          minIn: 10,
          maxOut: 50,
          sourceBounds: (10, 200),
          peerSpans: {2: (inF: 10, outF: 50), 3: (inF: 10, outF: 50)},
          peerSourceBounds: {
            2: (10, 65), // video 2 has only 15 frames of headroom left
          },
        ),
        grabFrame: 50,
      );

      // Extending tail by +40 moves lead (1) and shape peer (3) to 90,
      // while video peer (2) clamps cleanly at its own source end (65).
      expect(drag.updateBar(90), isTrue);
      expect(drag.targetLeadSpan, (inF: 10, outF: 90));
      expect(drag.targetPeerSpans, {
        2: (inF: 10, outF: 65),
        3: (inF: 10, outF: 90),
      });
    });
  });
}
