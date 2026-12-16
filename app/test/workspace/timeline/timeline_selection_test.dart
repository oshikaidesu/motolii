// Contract test matrix for unified timeline selection: ensures every selectable entity type
// (generic protocol, layers, bar/lane keyframes, lane labels, stretches, Shift+Arrow, and marquee)
// obeys plain / Cmd / Shift / Cmd+Shift / empty-clear rules without gaps.
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/slip_edit.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/timeline/timeline_rows.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart';
import 'package:motolii/workspace/timeline/timeline_viewport.dart';

Layer _layer(
  int id, {
  LayerKind kind = LayerKind.shape,
  int? parent,
  List<int> keys = const [],
  List<Lane> lanes = const [],
}) => Layer(id, 'Layer $id', kind, 0, 240, keys, parent: parent, lanes: lanes);

WorkspaceController _makeWs() {
  final ws = WorkspaceController();
  addTearDown(ws.dispose);
  ws.layers.addAll([
    _layer(
      1,
      keys: const [10, 30, 60],
      lanes: const [
        Lane(
          name: 'x',
          label: 'X',
          card: null,
          at: [10 / 30, 30 / 30, 60 / 30],
          values: [0, 50, 100],
          curves: [],
        ),
        Lane(
          name: 'opacity',
          label: 'Opacity',
          card: null,
          at: [10 / 30, 60 / 30],
          values: [0, 1],
          curves: [],
        ),
      ],
    ),
    _layer(2, kind: LayerKind.group),
    _layer(3, parent: 2, keys: const [20]),
    _layer(4, keys: const [15, 45]),
    _layer(5, keys: const [5]),
  ]);
  return ws;
}

void main() {
  group('generic selection protocol contract', () {
    const order = ['a', 'b', 'c', 'd', 'e'];

    test('click protocol covers plain, Cmd toggle, Shift forward/backward, and Cmd+Shift add', () {
      var s = applyClickSelection<String>(
        now: const <String>{},
        lead: null,
        id: 'b',
        order: order,
        add: false,
        span: false,
      );
      expect(s.picked, {'b'});
      expect(s.lead, 'b');

      // Shift forward b..d
      s = applyClickSelection(
        now: s.picked,
        lead: s.lead,
        id: 'd',
        order: order,
        add: false,
        span: true,
      );
      expect(s.picked, {'b', 'c', 'd'});
      expect(s.lead, 'b');

      // Second Shift backward from same anchor b -> a..b
      s = applyClickSelection(
        now: s.picked,
        lead: s.lead,
        id: 'a',
        order: order,
        add: false,
        span: true,
      );
      expect(s.picked, {'a', 'b'});
      expect(s.lead, 'b');

      // Cmd add e -> updates anchor to e
      s = applyClickSelection(
        now: s.picked,
        lead: s.lead,
        id: 'e',
        order: order,
        add: true,
        span: false,
      );
      expect(s.picked, {'a', 'b', 'e'});
      expect(s.lead, 'e');

      // Cmd+Shift from anchor e to c adds c..e while keeping a..b
      s = applyClickSelection(
        now: s.picked,
        lead: s.lead,
        id: 'c',
        order: order,
        add: true,
        span: true,
      );
      expect(s.picked, {'a', 'b', 'c', 'd', 'e'});
      expect(s.lead, 'e');

      // Cmd toggle off b
      s = applyClickSelection(
        now: s.picked,
        lead: s.lead,
        id: 'b',
        order: order,
        add: true,
        span: false,
      );
      expect(s.picked, {'a', 'c', 'd', 'e'});
    });

    test(
      'marquee protocol covers plain replace, Shift union, and Cmd toggle',
      () {
        var s = applyMarqueeSelection(
          now: const {'a'},
          hits: const ['b', 'c'],
          add: false,
          span: false,
        );
        expect(s.picked, {'b', 'c'});

        s = applyMarqueeSelection(
          now: s.picked,
          hits: const ['c', 'd'],
          add: false,
          span: true,
        );
        expect(s.picked, {'b', 'c', 'd'});

        s = applyMarqueeSelection(
          now: s.picked,
          hits: const ['b', 'e'],
          add: true,
          span: false,
        );
        expect(s.picked, {'c', 'd', 'e'});
      },
    );
  });

  group('layer selection', () {
    test(
      'Shift-click spans only visible rows and excludes folded group children',
      () {
        final ws = _makeWs();
        expect(visibleLayerOrder(ws), [1, 2, 4, 5]);

        selectTimelineLayer(ws, 1, add: false, span: false);
        selectTimelineLayer(ws, 4, add: false, span: true);
        expect(ws.many, {1, 2, 4});
        expect(ws.many.contains(3), isFalse);

        ws.turnGroup(2);
        expect(visibleLayerOrder(ws), [1, 2, 3, 4, 5]);
        selectTimelineLayer(ws, 4, add: false, span: true);
        expect(ws.many, {1, 2, 3, 4});
      },
    );

    test('Cmd-click toggles layers and normalizes 1-item and 0-item selections cleanly', () {
      final ws = _makeWs();
      selectTimelineLayer(ws, 1, add: false, span: false);
      selectTimelineLayer(ws, 4, add: true, span: false);
      expect(ws.many, {1, 4});

      selectTimelineLayer(ws, 1, add: true, span: false);
      expect(ws.selected, 4);
      expect(ws.many, isEmpty);

      selectTimelineLayer(ws, 4, add: true, span: false);
      expect(ws.selected, isNull);
      expect(ws.many, isEmpty);
    });

    test('Arrow and Shift+Arrow navigate and extend along visible rows', () {
      final ws = _makeWs();
      selectTimelineLayer(ws, 2, add: false, span: false);

      stepTimelineLayer(ws, 1, extend: true);
      expect(ws.many, {2, 4});
      expect(ws.selected, 4);

      stepTimelineLayer(ws, 1, extend: true);
      expect(ws.many, {2, 4, 5});
      expect(ws.selected, 5);

      stepTimelineLayer(ws, -1, extend: true);
      expect(ws.many, {2, 4});
      expect(ws.selected, 4);

      stepTimelineLayer(ws, -1, extend: false);
      expect(ws.selected, 2);
      expect(ws.many, isEmpty);
    });
  });

  group('keyframe & lane selection', () {
    test(
      'Shift-click spans keyframes across bar order and Cmd+Shift adds ranges',
      () {
        final ws = _makeWs();
        const k1 = (layer: 1, frame: 10, property: null);
        const k2 = (layer: 1, frame: 30, property: null);
        const k3 = (layer: 1, frame: 60, property: null);
        const k4 = (layer: 4, frame: 15, property: null);
        const k5 = (layer: 4, frame: 45, property: null);

        selectTimelineKeyframe(ws, k1, add: false, span: false);
        expect(ws.keys, {k1});

        selectTimelineKeyframe(ws, k3, add: false, span: true);
        expect(ws.keys, {k1, k2, k3});

        selectTimelineKeyframe(ws, k5, add: true, span: false);
        expect(ws.keys, {k1, k2, k3, k5});

        selectTimelineKeyframe(ws, k4, add: true, span: true);
        expect(ws.keys, {k1, k2, k3, k4, k5});

        selectTimelineKeyframe(ws, k2, add: true, span: false);
        expect(ws.keys, {k1, k3, k4, k5});
      },
    );

    test('Clicking a property lane label selects, adds, or toggles all keys on that lane', () {
      final ws = _makeWs();
      selectTimelineLaneKeys(ws, 1, 'x', add: false, span: false);
      expect(ws.keys, {
        (layer: 1, frame: 10, property: 'x'),
        (layer: 1, frame: 30, property: 'x'),
        (layer: 1, frame: 60, property: 'x'),
      });

      selectTimelineLaneKeys(ws, 1, 'x', add: true, span: false);
      expect(ws.keys, isEmpty);
    });

    test('syncWithLayers keeps property-scoped keys only while that property still has a key at that frame', () {
      final ws = _makeWs();
      const opKey = (layer: 1, frame: 10, property: 'opacity');
      const xKey = (layer: 1, frame: 30, property: 'x');
      ws.pickKeys(const [opKey, xKey]);

      // Remove opacity's key at 10 while keeping x's key at 10 and 30.
      ws.layers[0] = _layer(
        1,
        keys: const [10, 30, 60],
        lanes: const [
          Lane(
            name: 'x',
            label: 'X',
            card: null,
            at: [10 / 30, 30 / 30, 60 / 30],
            values: [0, 50, 100],
            curves: [],
          ),
          Lane(
            name: 'opacity',
            label: 'Opacity',
            card: null,
            at: [60 / 30],
            values: [1],
            curves: [],
          ),
        ],
      );
      ws.selection.syncWithLayers();
      expect(ws.keys, {xKey});
    });

    test('selectTimelineStretch supports Shift-range within a lane and across open lanes/layers', () {
      final ws = _makeWs();
      ws.layers[3] = _layer(
        4,
        keys: const [15, 45, 75],
        lanes: const [
          Lane(
            name: 'y',
            label: 'Y',
            card: null,
            at: [15 / 30, 45 / 30, 75 / 30],
            values: [0, 10, 20],
            curves: [],
          ),
        ],
      );
      ws.twirl(const [1, 4]);

      final s1x0 = resolveTimelineStretch(ws, 1, 'x', 10)!;
      final s1x1 = resolveTimelineStretch(ws, 1, 'x', 30)!;
      final s1op = resolveTimelineStretch(ws, 1, 'opacity', 10)!;
      final s4y0 = resolveTimelineStretch(ws, 4, 'y', 15)!;
      final s4y1 = resolveTimelineStretch(ws, 4, 'y', 45)!;

      // Plain click selects one stretch and sets stretchLead.
      selectTimelineStretch(ws, 1, 'x', 10, add: false, span: false);
      expect(ws.stretches, {s1x0});
      expect(ws.selection.stretchLead, s1x0);

      // Shift-click across open lanes and layers spans every intermediate stretch.
      selectTimelineStretch(ws, 4, 'y', 15, add: false, span: true);
      expect(ws.stretches, {s1x0, s1x1, s1op, s4y0});
      expect(ws.selection.stretchLead, s1x0);

      // Cmd-click toggles an individual stretch.
      selectTimelineStretch(ws, 1, 'opacity', 10, add: true, span: false);
      expect(ws.stretches, {s1x0, s1x1, s4y0});

      // Cmd+Shift adds another stretch range without clearing existing picks.
      selectTimelineStretch(ws, 4, 'y', 45, add: true, span: true);
      expect(ws.stretches, {s1x0, s1x1, s1op, s4y0, s4y1});

      // Marquee box over stretches (without hitting keys) selects/adds/toggles stretches.
      applyTimelineBoxSelection(
        ws,
        hitKeys: const [],
        hitStretches: [s1x0, s1x1],
        hitLayers: const [],
        add: false,
        span: false,
      );
      expect(ws.stretches, {s1x0, s1x1});

      applyTimelineBoxSelection(
        ws,
        hitKeys: const [],
        hitStretches: [s4y0],
        hitLayers: const [],
        add: false,
        span: true,
      );
      expect(ws.stretches, {s1x0, s1x1, s4y0});
    });

    test(
      'pickStretches supports multi-stretch selection and lead tracking',
      () {
        final ws = _makeWs();
        const s1 = (layer: 1, name: 'x', at: 10 / 30, from: 10, to: 30);
        const s2 = (layer: 1, name: 'x', at: 30 / 30, from: 30, to: 60);
        ws.pickStretches([s1, s2], lead: s1);
        expect(ws.stretches, {s1, s2});
        expect(ws.selection.stretchLead, s1);
        expect(ws.selected, 1);

        ws.clearStretch();
        expect(ws.stretches, isEmpty);
        expect(ws.selection.stretchLead, isNull);
      },
    );
  });

  group('marquee box selection', () {
    test('supports plain replace, Shift add, Cmd toggle, and empty clear for keys and layers', () {
      final ws = _makeWs();
      const k1 = (layer: 1, frame: 10, property: null);
      const k2 = (layer: 1, frame: 30, property: null);
      const k3 = (layer: 1, frame: 60, property: null);

      applyTimelineBoxSelection(
        ws,
        hitKeys: [k1, k2],
        hitLayers: [1],
        add: false,
        span: false,
      );
      expect(ws.keys, {k1, k2});

      applyTimelineBoxSelection(
        ws,
        hitKeys: [k2, k3],
        hitLayers: [1],
        add: false,
        span: true,
      );
      expect(ws.keys, {k1, k2, k3});

      applyTimelineBoxSelection(
        ws,
        hitKeys: [k2],
        hitLayers: [1],
        add: true,
        span: false,
      );
      expect(ws.keys, {k1, k3});

      applyTimelineBoxSelection(
        ws,
        hitKeys: const [],
        hitLayers: const [],
        add: false,
        span: false,
      );
      expect(ws.keys, isEmpty);
      expect(ws.selected, isNull);

      // Layer marquee with Shift add and Cmd toggle.
      applyTimelineBoxSelection(
        ws,
        hitKeys: const [],
        hitLayers: [1, 2],
        add: false,
        span: false,
      );
      expect(ws.many, {1, 2});

      applyTimelineBoxSelection(
        ws,
        hitKeys: const [],
        hitLayers: [4],
        add: false,
        span: true,
      );
      expect(ws.many, {1, 2, 4});

      applyTimelineBoxSelection(
        ws,
        hitKeys: const [],
        hitLayers: [1, 2],
        add: true,
        span: false,
      );
      expect(ws.selected, 4);
      expect(ws.many, isEmpty);
    });
  });

  test('TimelineRows filters 500 layers cleanly', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    ws.layers
      ..clear()
      ..addAll([
        for (var i = 1; i <= 500; i++)
          Layer(i, 'Layer $i', LayerKind.shape, 0, 120, const []),
      ]);
    final viewport = TimelineViewport(() => 120)
      ..layout(trackWidth: 600, rowsHeight: 240, rows: 500);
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

    expect(rows.layOut().length, 500);
    rows.setFilter('Layer 48');
    final filtered = rows.layOut();
    expect(filtered.length, 11);
    rows.setFilter('');
    expect(rows.layOut().length, 500);
  });
}
