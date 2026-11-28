import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/timeline/frame_snap.dart';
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
}
