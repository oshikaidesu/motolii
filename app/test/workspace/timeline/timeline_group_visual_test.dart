// Tests Ableton-style Group Track layout metadata (child mini-clips, counts, nested bracket rails) and visual rendering.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_labels.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_tracks_paint.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';
import 'package:motolii/workspace/timeline/track_drag.dart';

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

  testWidgets(
    'Ableton group labels and tracks render cleanly without overflow',
    (t) async {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      ws.layers.addAll([
        Layer(1, 'Hero Group', LayerKind.group, 0, 175, const [20, 110]),
        Layer(2, 'Title Text', LayerKind.text, 10, 135, const [
          25,
          90,
        ], parent: 1),
        Layer(3, 'Sub Group', LayerKind.group, 25, 165, const [], parent: 1),
        Layer(4, 'Glow', LayerKind.shape, 30, 120, const [45], parent: 3),
        Layer(5, 'Spark', LayerKind.particles, 70, 160, const [], parent: 3),
        Layer(6, 'Folded FX', LayerKind.group, 10, 155, const [80]),
        Layer(7, 'Beam', LayerKind.shape, 15, 95, const [35, 75], parent: 6),
        Layer(8, 'Overlay', LayerKind.image, 60, 150, const [], parent: 6),
        Layer(9, 'Audio Hit', LayerKind.audio, 90, 145, const [], parent: 6),
        Layer(10, 'Empty Group', LayerKind.group, 20, 130, const []),
        Layer(11, 'Background', LayerKind.shape, 0, 180, const []),
      ]);
      ws.turnGroup(1);
      ws.turnGroup(3);

      final viewport = TimelineViewport(() => 180)
        ..layout(trackWidth: 540, rowsHeight: 260, rows: 8);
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
      final drag = TrackDrag(
        workspaceOf: () => ws,
        viewport: viewport,
        rows: rowsState,
        slip: slip,
        snapTo: (_) => null,
      );
      addTearDown(drag.dispose);

      final drawn = rowsState.layOut();
      final menuOpens = <(int, Offset)>[];

      await t.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 780,
            height: TimelineMetrics.row * drawn.length,
            child: Row(
              children: [
                SizedBox(
                  width: 240,
                  child: Column(
                    children: [
                      for (var i = 0; i < drawn.length; i++)
                        SizedBox(
                          height: TimelineMetrics.row,
                          child: TimelineLabelRow(
                            index: rowsState.order[i].layer,
                            depth: ws.depth(
                              ws.layers[rowsState.order[i].layer],
                            ),
                            row: drawn[i],
                            hidden: false,
                            solo: false,
                            lanes: drawn[i].kind == LayerKind.group
                                ? ws.groupOpen(drawn[i].id)
                                : null,
                            onLanes: () {},
                            onSelect: () {},
                            onEye: () {},
                            onSolo: () {},
                            onLock: () {},
                            clip: false,
                            onClip: () {},
                            onMenu: (pos) => menuOpens.add((drawn[i].id, pos)),
                          ),
                        ),
                    ],
                  ),
                ),
                Expanded(
                  child: CustomPaint(
                    size: Size(540, TimelineMetrics.row * drawn.length),
                    painter: TimelineTracksPainter(
                      rows: drawn,
                      viewport: viewport,
                      fps: 30,
                      drag: drag,
                      rowsState: rowsState,
                      slip: slip,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await t.pump();
      expect(find.byKey(const ValueKey('ws-tl-group-count-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('ws-tl-group-count-6')), findsOneWidget);
      expect(find.byKey(const ValueKey('ws-tl-group-count-10')), findsNothing);
      await t.tap(find.byKey(const ValueKey('ws-tl-more-1')));
      await t.pump();
      expect(menuOpens.length, 1);
      expect(menuOpens.single.$1, 1);
      expect(menuOpens.single.$2.dx, greaterThan(0));
      expect(menuOpens.single.$2.dy, greaterThan(0));
    },
  );
}
