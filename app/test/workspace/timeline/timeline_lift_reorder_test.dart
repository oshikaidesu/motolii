// Tests for AbsentMotion-style depth-lift vertical layer reordering on the timeline.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

void main() {
  test(
    'TimelineRows drives AbsentMotion lift, slide, and drop-settle motion',
    () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      ws.layers
        ..clear()
        ..addAll([
          Layer(1, 'Title', LayerKind.text, 0, 120, const []),
          Layer(2, 'BGM.wav', LayerKind.audio, 0, 180, const [], hidden: true),
          Layer(3, 'Clip.mp4', LayerKind.image, 15, 200, const []),
          Layer(4, 'Pad.mp3', LayerKind.audio, 0, 240, const [], hidden: true),
        ]);

      final viewport = TimelineViewport(() => 240)
        ..layout(trackWidth: 600, rowsHeight: 200, rows: 4);
      final media = TimelineMediaCache();
      final slip = SlipEdit(media: media);
      final rows = TimelineRows(
        workspaceOf: () => ws,
        viewport: viewport,
        media: media,
        slip: slip,
      );
      addTearDown(() {
        rows.dispose();
        slip.dispose();
        media.dispose();
        viewport.dispose();
      });

      final drawn = rows.layOut();
      expect(drawn[1].dim, isFalse);

      var lifted = 0;
      var shifted = 0;
      VoidCallback? pendingDrop;
      rows.onLiftStart = () => lifted++;
      rows.onShiftChanged = () => shifted++;
      rows.onDropSettle = (done) => pendingDrop = done;

      // Pick up row 2 (Clip.mp4): starts 100ms lift transition.
      rows.reorderStart(ws.layers[2], 2);
      expect(rows.isReordering, isTrue);
      expect(lifted, 1);
      expect(rows.liftAmount, 0);
      rows.setLiftProgress(1.0);
      expect(rows.liftAmount, 1.0);

      // Drag up past row 1: sibling slides smoothly over 120ms.
      rows.reorderBy(-TimelineMetrics.row * 0.8);
      expect(rows.dragDeltaLayers, -1);
      expect(shifted, 1);
      rows.setShiftProgress(0.5);
      expect(
        rows.animatedRowOffset(1),
        closeTo(TimelineMetrics.row * 0.5, 1e-6),
      );
      rows.setShiftProgress(1.0);
      expect(rows.animatedRowOffset(1), closeTo(TimelineMetrics.row, 1e-6));

      // Release: enters 150ms drop-settle easing into slot 1 while lowering lift back to 0.
      rows.reorderEnd(ws.layers[2]);
      expect(rows.isSettling, isTrue);
      expect(pendingDrop, isNotNull);
      rows.setDropProgress(0.5);
      expect(rows.liftAmount, closeTo(0.5, 1e-6));
      expect(rows.dragOffsetY, closeTo(-TimelineMetrics.row * 0.9, 1e-6));
      rows.setDropProgress(1.0);
      expect(rows.liftAmount, 0.0);
      expect(rows.dragOffsetY, closeTo(-TimelineMetrics.row, 1e-6));

      pendingDrop!();
      expect(rows.isReordering, isFalse);
      expect(rows.isSettling, isFalse);
    },
  );
}
