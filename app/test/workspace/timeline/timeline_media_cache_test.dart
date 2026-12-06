// TimelineMediaCache GPU image pruning on layer deletion and TimelineRows.layOut integration.
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

ui.Image _tinyImage() {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawRect(
    const ui.Rect.fromLTWH(0, 0, 2, 2),
    ui.Paint()..color = const ui.Color(0xFFFFFFFF),
  );
  final pic = rec.endRecording();
  try {
    return pic.toImageSync(2, 2);
  } finally {
    pic.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'prune disposes cached ui.Images for deleted layers and keeps active ones',
    () {
      final cache = TimelineMediaCache();
      addTearDown(cache.dispose);

      final keptImg = _tinyImage();
      final deletedImg1 = _tinyImage();
      final deletedImg2 = _tinyImage();
      cache.seedFramesForTest(1, 'a.mp4', [keptImg]);
      cache.seedFramesForTest(2, 'b.mp4', [deletedImg1, deletedImg2]);
      expect(cache.cachedFrameLayerCount, 2);

      cache.prune({1});

      expect(cache.cachedFrameLayerCount, 1);
      expect(keptImg.debugDisposed, isFalse);
      expect(deletedImg1.debugDisposed, isTrue);
      expect(deletedImg2.debugDisposed, isTrue);
    },
  );

  test('TimelineRows.layOut prunes stale media cache entries when layers are removed', () {
    final ws = WorkspaceController();
    final cache = TimelineMediaCache();
    final viewport = TimelineViewport(() => 120);
    final slip = SlipEdit(media: cache);
    final rows = TimelineRows(
      workspaceOf: () => ws,
      viewport: viewport,
      media: cache,
      slip: slip,
    );
    addTearDown(() {
      rows.dispose();
      slip.dispose();
      viewport.dispose();
      cache.dispose();
      ws.dispose();
    });

    ws.layers.addAll([
      Layer(1, 'Clip A', LayerKind.image, 0, 60, const []),
      Layer(2, 'Clip B', LayerKind.image, 0, 60, const []),
    ]);
    final imgA = _tinyImage();
    final imgB = _tinyImage();
    cache.seedFramesForTest(1, 'a.png', [imgA]);
    cache.seedFramesForTest(2, 'b.png', [imgB]);

    rows.layOut();
    expect(imgA.debugDisposed, isFalse);
    expect(imgB.debugDisposed, isFalse);

    // Delete layer 2 and re-layout: its cached GPU texture must be disposed immediately.
    ws.layers.removeWhere((l) => l.id == 2);
    rows.layOut();
    expect(cache.cachedFrameLayerCount, 1);
    expect(imgA.debugDisposed, isFalse);
    expect(imgB.debugDisposed, isTrue);
  });
}
