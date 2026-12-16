// Pure-Dart tests for Ableton-style Group Track layout metadata (child mini-clips, counts, nested bracket rails).
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

void main() {
  test('TimelineRows builds Ableton group clips, descendant counts, and nested bracket rails', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.layers.addAll([
      Layer(1, 'Hero Group', LayerKind.group, 0, 180, const [15, 90]),
      Layer(2, 'Title Text', LayerKind.text, 10, 140, const [
        20,
        80,
      ], parent: 1),
      Layer(3, 'Sub Group', LayerKind.group, 25, 160, const [], parent: 1),
      Layer(4, 'Glow Shape', LayerKind.shape, 30, 120, const [40], parent: 3),
      Layer(
        5,
        'Mask Shape',
        LayerKind.shape,
        60,
        160,
        const [],
        parent: 3,
        hidden: true,
      ),
      Layer(6, 'Folded FX', LayerKind.group, 15, 150, const []),
      Layer(7, 'Flare', LayerKind.shape, 20, 90, const [30, 70], parent: 6),
      Layer(8, 'Caption', LayerKind.text, 75, 145, const [], parent: 6),
      Layer(9, 'Standalone', LayerKind.shape, 0, 180, const []),
    ]);

    final viewport = TimelineViewport(() => 180)
      ..layout(trackWidth: 600, rowsHeight: 300, rows: 9);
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

    // Initially all groups are folded: Hero Group (id=1), Folded FX (id=6), Standalone (id=9).
    final folded = rows.layOut();
    expect([for (final r in folded) r.id], [1, 6, 9]);
    expect(folded[0].groupOpen, isFalse);
    expect(folded[0].groupCount, 4); // 2, 3, 4, 5
    expect(folded[0].groupClips.length, 3); // leaf layers: 2, 4, 5
    expect(folded[0].groupClips[0].inF, 10);
    expect(folded[0].groupClips[0].outF, 140);
    expect(folded[0].groupClips[2].dim, isTrue); // hidden audio layer
    expect(folded[1].groupCount, 2);
    expect(folded[1].groupClips.length, 2);

    // Unfold Hero Group (1) and Sub Group (3) while keeping Folded FX (6) folded.
    ws.turnGroup(1);
    ws.turnGroup(3);
    final open = rows.layOut();
    expect([for (final r in open) r.id], [1, 2, 3, 4, 5, 6, 9]);
    expect(open[0].groupOpen, isTrue);
    expect(open[0].groupRails, isEmpty);
    // Title Text: inside Hero Group only, not last.
    expect(open[1].groupRails.length, 1);
    expect(open[1].groupRails.single.isLast, isFalse);
    // Sub Group: inside Hero Group, itself open.
    expect(open[2].groupOpen, isTrue);
    expect(open[2].groupRails.length, 1);
    expect(open[2].groupRails.single.isLast, isFalse);
    // Glow Shape: inside Hero Group + Sub Group, neither last.
    expect(open[3].groupRails.length, 2);
    expect(open[3].groupRails[0].isLast, isFalse);
    expect(open[3].groupRails[1].isLast, isFalse);
    // BGM: last row of BOTH Hero Group and Sub Group.
    expect(open[4].groupRails.length, 2);
    expect(open[4].groupRails[0].isLast, isTrue);
    expect(open[4].groupRails[1].isLast, isTrue);
    // Folded FX & Standalone: top-level, no ancestor rails.
    expect(open[5].groupRails, isEmpty);
    expect(open[6].groupRails, isEmpty);
  });

  test(
    'TimelineRows includes linked members inside Linked Group bar previews',
    () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      ws.layers.addAll([
        Layer(
          10,
          'Linked Glow',
          LayerKind.group,
          0,
          150,
          const [],
          links: const [('Linked', 2), ('Linked', 5)],
        ),
        Layer(2, 'Title', LayerKind.text, 10, 90, const [15, 60]),
        Layer(5, 'Ring', LayerKind.shape, 30, 140, const [45]),
        Layer(9, 'Unlinked', LayerKind.shape, 0, 150, const []),
      ]);

      final viewport = TimelineViewport(() => 180)
        ..layout(trackWidth: 600, rowsHeight: 300, rows: 4);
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
      final laid = rows.layOut();
      expect(laid[0].id, 10);
      expect(laid[0].linkedMemberCount, 2);
      expect([for (final c in laid[0].groupClips) c.id], [2, 5]);
      expect(laid[0].groupClips[0].keys, [15, 60]);
      expect(laid[1].linkedGroupColors, [ws.layers[0].tone]);
      expect(laid[3].linkedGroupColors, isEmpty);
    },
  );
}
