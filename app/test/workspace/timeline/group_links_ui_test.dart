// Tests linked-group state queries, timeline row link buttons/highlights, and Inspector header link/Linked-by UX.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/cards/group_body.dart'
    show formatGroupLinks, parseGroupLinks;
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_header.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/skin/layer_colors.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/group_links.dart';
import 'package:motolii/workspace/state/timeline/row_folds.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_hit.dart';
import 'package:motolii/workspace/timeline/timeline_labels.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_metrics.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

InspectorEdits _noopEdits() => InspectorEdits(
  onRoute: (_) {},
  onAim: (_) {},
  onWords: (_, {required live}) => true,
  onAnimateAll: (_) {},
  onValues: (_, {required live}) {},
  onDrop: () {},
  onKey: (_, _) {},
  together: (tells) => tells(),
);

void main() {
  group('group_links queries', () {
    final layers = [
      Layer(
        10,
        'Glow Group',
        LayerKind.group,
        0,
        90,
        const [],
        links: const [('Linked', 1), ('Linked', 2), ('Linked', 10)],
      ),
      Layer(
        11,
        'Pulse Group',
        LayerKind.group,
        0,
        90,
        const [],
        links: const [('Linked', 2)],
      ),
      Layer(1, 'Title', LayerKind.text, 0, 90, const []),
      Layer(2, 'Ring', LayerKind.shape, 0, 90, const []),
      Layer(3, 'BG', LayerKind.image, 0, 90, const []),
    ];

    test('linkedMembersOf ignores self-links and duplicates', () {
      expect(linkedMembersOf(layers[0]), [1, 2]);
      expect(linkedMembersOf(layers[2]), isEmpty);
    });

    test('linkingGroupsOf and groupsByLinkedMember resolve reverse links', () {
      expect(linkingGroupsOf(layers, 1).map((g) => g.id), [10]);
      expect(linkingGroupsOf(layers, 2).map((g) => g.id), [10, 11]);
      expect(linkingGroupsOf(layers, 3), isEmpty);

      final rev = groupsByLinkedMember(layers);
      expect(rev[2]?.map((g) => g.name), ['Glow Group', 'Pulse Group']);
    });

    test('linkHighlightGroups highlights counterpart rows on selection', () {
      final fromGroup = linkHighlightGroups(layers, const {10});
      expect(fromGroup.keys.toSet(), {1, 2});
      expect(fromGroup[1]?.id, 10);

      final fromMember = linkHighlightGroups(layers, const {2});
      expect(fromMember.keys.toSet(), {10, 11});
      expect(fromMember[10]?.id, 10);

      // Already-selected counterparts are not dimmed/highlighted as unselected peers.
      final both = linkHighlightGroups(layers, const {10, 1});
      expect(both.keys.toSet(), {2});
    });

    test('parseGroupLinks and formatGroupLinks deduplicate, ignore invalid tokens, and round-trip', () {
      expect(parseGroupLinks('  3 7  3 -1 foo 0 12 '), [3, 7, 12]);
      expect(formatGroupLinks([3, 7, 12]), '3 7 12');
      expect(parseGroupLinks(''), isEmpty);
    });
  });

  testWidgets('TimelineLabelRow renders link trigger and fires onLink', (
    tester,
  ) async {
    Offset? menuPos;
    final tone = layerLabelColor(10);
    final row = TimelineRow(
      id: 2,
      name: 'Ring',
      kind: LayerKind.shape,
      inF: 0,
      outF: 90,
      keys: const [],
      picked: const {},
      linkedGroupColors: [tone],
      linkHighlight: tone,
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 260,
          height: TimelineMetrics.row,
          child: TimelineLabelRow(
            index: 0,
            depth: 0,
            row: row,
            hidden: false,
            solo: false,
            lanes: null,
            onLanes: () {},
            onSelect: () {},
            onEye: () {},
            onSolo: () {},
            onLock: () {},
            clip: false,
            onClip: () {},
            onLink: (pos) => menuPos = pos,
          ),
        ),
      ),
    );
    final linkBtn = find.byKey(const ValueKey('ws-tl-link-2'));
    expect(linkBtn, findsOneWidget);
    await tester.tap(linkBtn);
    await tester.pump();
    expect(menuPos, isNotNull);
  });

  testWidgets(
    'InspectorHeader exposes 1-click Link Group button in multi-select and Linked-by chips on members',
    (tester) async {
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);

      var linkGroupCalls = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 340,
            child: InspectorHost(
              layer: const InspectedLayer(
                kind: LayerKind.text,
                title: 'Title',
                pickedCount: 2,
              ),
              snapshot: const InspectorSnapshot(),
              actions: CardActions(
                onMultiOp: (_) {},
                onLinkGroup: () => linkGroupCalls++,
              ),
              edits: _noopEdits(),
              live: live,
              child: const InspectorHeader(),
            ),
          ),
        ),
      );

      final linkBtn = find.byKey(const ValueKey('inspector-link-group'));
      expect(linkBtn, findsOneWidget);
      await tester.tap(linkBtn);
      await tester.pump();
      expect(linkGroupCalls, 1);

      int? jumped;
      int? unlinked;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 340,
            child: InspectorHost(
              key: const ValueKey('member-hdr'),
              layer: InspectedLayer(
                kind: LayerKind.shape,
                title: 'Ring',
                linkedByGroups: [
                  (id: 10, name: 'Glow Group', color: layerLabelColor(10)),
                ],
              ),
              snapshot: const InspectorSnapshot(),
              actions: CardActions(
                onSelectLayer: (id) => jumped = id,
                onUnlinkGroup: (id) => unlinked = id,
              ),
              edits: _noopEdits(),
              live: live,
              child: const InspectorHeader(),
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('inspector-linked-by')), findsOneWidget);
      expect(find.text('Glow Group'), findsOneWidget);

      await tester.tap(find.text('Glow Group'));
      await tester.pump();
      expect(jumped, 10);

      await tester.tap(
        find.byKey(const ValueKey('inspector-linked-by-remove-10')),
      );
      await tester.pump();
      expect(unlinked, 10);
    },
  );

  test('expanded Group emits translucent linkedGhost bars while preserving Z-order and routing rowAt to the real member', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.layers.addAll([
      Layer(
        10,
        'Glow Group',
        LayerKind.group,
        0,
        90,
        const [],
        links: const [('Linked', 2)],
      ),
      Layer(1, 'Top Shape', LayerKind.shape, 0, 90, const []),
      Layer(2, 'Linked Ring', LayerKind.shape, 15, 75, const [20, 60]),
    ]);
    ws.turnGroup(10);

    final vp = TimelineViewport(() => 90)
      ..layout(trackWidth: 400, rowsHeight: 200, rows: 4);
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

    final drawn = rows.layOut();
    // Order: [Group 10, Ghost of Ring 2, Top Shape 1, Original Ring 2]
    expect(drawn.length, 4);
    expect(drawn[0].id, 10);
    expect(drawn[0].groupOpen, isTrue);
    expect(drawn[1].id, 2);
    expect(drawn[1].linkedGhost, isTrue);
    expect(drawn[1].inF, 15);
    expect(drawn[1].outF, 75);
    expect(drawn[1].keys, [20, 60]);
    expect(drawn[1].groupRails.length, 1);
    expect(drawn[1].groupRails.single.isLast, isTrue);
    expect(drawn[2].id, 1);
    expect(drawn[2].linkedGhost, isFalse);
    expect(drawn[3].id, 2);
    expect(drawn[3].linkedGhost, isFalse);

    // Hit-testing row 1 (the translucent ghost bar) resolves to the real member Layer 2.
    final hit = rows.rowAt(TimelineMetrics.row * 1.5);
    expect(hit, isNotNull);
    expect(hit!.l.id, 2);
    expect(hit.value, isNull);
  });

  test('RowFolds auto-opens a Group when a new member is linked', () {
    var layers = [
      Layer(10, 'Group', LayerKind.group, 0, 90, const []),
      Layer(1, 'Circle', LayerKind.shape, 0, 90, const []),
    ];
    final folds = RowFolds(layers: () => layers, onChanged: () {});
    folds.syncWithLayers();
    expect(folds.groupOpen(10), isFalse);

    layers = [
      Layer(
        10,
        'Group',
        LayerKind.group,
        0,
        90,
        const [],
        links: const [('Linked', 1)],
      ),
      Layer(1, 'Circle', LayerKind.shape, 0, 90, const []),
    ];
    folds.syncWithLayers();
    expect(folds.groupOpen(10), isTrue);
  });

  test('Group layer exposes its own animated lanes above linked members and hit-tests keys identically to shapes', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.composition.frameRate = 60;
    ws.layers.addAll([
      Layer(
        10,
        'Each Group',
        LayerKind.group,
        0,
        180,
        const [30, 90],
        links: const [('Linked', 2)],
        lanes: const [
          Lane(
            name: 'x_mod_amount',
            label: 'Position X · Max',
            card: 'Group',
            at: [30 / 60.0, 90 / 60.0],
            values: [0, 120],
            curves: [],
          ),
        ],
      ),
      Layer(2, 'Circle', LayerKind.shape, 0, 180, const []),
    ]);
    // Pressing U (twirl) opens lanes; turnGroup closes both cleanly with no stuck open triangle.
    ws.twirl(const [10]);
    expect(ws.lanesOpen(10), isTrue);
    ws.turnGroup(10);
    expect(ws.lanesOpen(10), isFalse);
    expect(ws.groupOpen(10), isFalse);

    ws.turnGroup(10);
    final vp = TimelineViewport(() => 180)
      ..layout(trackWidth: 600, rowsHeight: 200, rows: 4);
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

    final drawn = rows.layOut();
    // Order: [Group 10, Group's own x_mod_amount lane, Linked ghost of Circle 2, Original Circle 2]
    expect(drawn.length, 4);
    expect(drawn[0].id, 10);
    expect(drawn[0].keys, [30, 90]);
    expect(drawn[1].id, 10);
    expect(drawn[1].name, 'x_mod_amount');
    expect(drawn[1].keys, [30, 90]);
    expect(drawn[2].id, 2);
    expect(drawn[2].linkedGhost, isTrue);

    final v = vp.view;
    final barKey = hitTestTrack(
      ws: ws,
      viewport: vp,
      rows: rows,
      p: Offset(v.x(30), TimelineMetrics.row * 0.5),
    );
    expect(
      barKey,
      isA<BarKeyHit>()
          .having((h) => h.layer.id, 'layer.id', 10)
          .having((h) => h.frame, 'frame', 30),
    );
    final laneKey = hitTestTrack(
      ws: ws,
      viewport: vp,
      rows: rows,
      p: Offset(v.x(90), TimelineMetrics.row * 1.5),
    );
    expect(
      laneKey,
      isA<LaneKeyHit>()
          .having((h) => h.layer.id, 'layer.id', 10)
          .having((h) => h.property, 'property', 'x_mod_amount')
          .having((h) => h.frame, 'frame', 90),
    );
  });
}
