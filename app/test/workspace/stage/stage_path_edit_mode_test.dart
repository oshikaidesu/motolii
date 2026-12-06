import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/stage/selection_handles.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_hit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

ArtBox _rectBox(double w, double h) =>
    ArtBox(Offset(w / 2, h / 2), Size(w, h), 0, Offset(w / 2, h / 2));

(WorkspaceController, TimelineViewport, TimelineRows) _timelineFixture(
  List<Layer> layers,
) {
  final ws = WorkspaceController();
  ws.layers.addAll(layers);
  final viewport = TimelineViewport(() => 120)
    ..layout(trackWidth: 600, rowsHeight: 200, rows: layers.length);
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
    ws.dispose();
  });
  rows.layOut();
  return (ws, viewport, rows);
}

void main() {
  group('selectionHandles responsive crowding guard', () {
    test('omits side handles on narrow edges (< 28px)', () {
      final tiny = selectionHandles((p) => p, _rectBox(20, 20), knob: true);
      expect(tiny.containsKey('corner 0'), isTrue);
      expect(tiny.containsKey('side 0'), isFalse);
      expect(tiny.containsKey('side 1'), isFalse);
      expect(tiny.containsKey('side 2'), isFalse);
      expect(tiny.containsKey('side 3'), isFalse);

      final wideShort = selectionHandles(
        (p) => p,
        _rectBox(60, 18),
        knob: true,
      );
      expect(wideShort.containsKey('side 0'), isFalse);
      expect(wideShort.containsKey('side 2'), isFalse);
      expect(wideShort.containsKey('side 1'), isTrue);
      expect(wideShort.containsKey('side 3'), isTrue);

      final normal = selectionHandles((p) => p, _rectBox(100, 80), knob: true);
      expect(normal.containsKey('side 0'), isTrue);
      expect(normal.containsKey('side 1'), isTrue);
      expect(normal.containsKey('side 2'), isTrue);
      expect(normal.containsKey('side 3'), isTrue);
    });
  });

  group('timeline_hit ergonomics', () {
    test('short bar preserves center BarBodyHit between trim edges', () {
      final layer = Layer(1, 'Short', LayerKind.shape, 10, 13, const []);
      final (ws, viewport, rows) = _timelineFixture([layer]);
      final view = viewport.view;
      final a = view.x(layer.inF);
      final b = view.x(layer.outF);
      expect(b - a, lessThan(20));

      final centerHit = hitTestTrack(
        p: Offset((a + b) / 2, TimelineMetrics.row / 2),
        ws: ws,
        viewport: viewport,
        rows: rows,
      );
      expect(centerHit, isA<BarBodyHit>());
    });

    test(
      'unselected audio bar with 0 fade does not steal top-corner trim hit',
      () {
        final audio = Layer(2, 'Music', LayerKind.audio, 0, 60, const []);
        final (ws, viewport, rows) = _timelineFixture([audio]);
        final view = viewport.view;
        final a = view.x(audio.inF);
        final cy = TimelineMetrics.row / 2;
        final barTop = cy - TimelineMetrics.bar / 2;

        // Unselected: hovering near top-left edge grabs trim (not an invisible 0-frame fade).
        final unselected = hitTestTrack(
          p: Offset(a + 4, barTop + 3),
          ws: ws,
          viewport: viewport,
          rows: rows,
        );
        expect(unselected, isA<BarTrimHit>());

        // Selected: top-left edge (+10px) still grabs trim cleanly (no bar-corner fade handle stealing trim).
        ws.select(audio.id);
        final selectedTrim = hitTestTrack(
          p: Offset(a + 10, barTop + 3),
          ws: ws,
          viewport: viewport,
          rows: rows,
        );
        expect(selectedTrim, isA<BarTrimHit>());
      },
    );
  });
}
