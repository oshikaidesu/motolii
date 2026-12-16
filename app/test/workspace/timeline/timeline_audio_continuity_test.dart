// Pure-Dart unit tests for TimelineRows audioMuted propagation and TimelineRow equality.
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

void main() {
  test('TimelineRows sets audioMuted from Layer/RowFlags and TimelineRow equality tracks it', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.layers.addAll([
      Layer(1, 'BGM', LayerKind.audio, 0, 90, const [], muted: false),
      Layer(2, 'SFX', LayerKind.audio, 0, 90, const [], muted: true),
    ]);
    final viewport = TimelineViewport(() => 120)
      ..layout(trackWidth: 400, rowsHeight: 100, rows: 2);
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

    final drawn = rowsState.layOut();
    expect(drawn[0].audioMuted, isFalse);
    expect(drawn[1].audioMuted, isTrue);

    const unmuted = TimelineRow(
      id: 5,
      name: 'Clip',
      kind: LayerKind.image,
      inF: 0,
      outF: 60,
      keys: [],
      picked: {},
      hasAudio: true,
      audioMuted: false,
    );
    const muted = TimelineRow(
      id: 5,
      name: 'Clip',
      kind: LayerKind.image,
      inF: 0,
      outF: 60,
      keys: [],
      picked: {},
      hasAudio: true,
      audioMuted: true,
    );
    expect(unmuted == muted, isFalse);
  });
}
