import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/edits/make_relation.dart' show clickLayer;
import 'package:motolii/workspace/stage/draw_tools.dart';
import 'package:motolii/workspace/stage/stage_context.dart';
import 'package:motolii/workspace/stage/stage_tool.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/state/art_scene.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

class _FakeArtScene implements ArtScene {
  _FakeArtScene(this.layers, this._boxes, [this._seen = const {}]);

  @override
  final List<ArtLayer> layers;
  final Map<int, ArtBox> _boxes;
  final Map<int, Rect> _seen;

  @override
  ArtBox? box(int id) => _boxes[id];

  @override
  Rect? seen(int id) => _seen[id];

  @override
  bool isLocked(int id) {
    int? cur = id;
    for (var depth = 0; cur != null && depth < 64; depth++) {
      final l = layer(cur);
      if (l == null) return false;
      if (l.locked) return true;
      cur = l.parent;
    }
    return false;
  }

  @override
  Map<int, ArtBox> get boxes => _boxes;

  @override
  bool get camera => false;

  @override
  List<double> get eye => const [];

  @override
  int get frame => 0;

  @override
  List<Offset?> gizmo(int id) => const [];

  @override
  Map<int, String> get gizmos => const {};

  @override
  List<double> get guidesX => const [];

  @override
  List<double> get guidesY => const [];

  @override
  ArtLayer? layer(int? id) => layers.where((l) => l.id == id).firstOrNull;

  @override
  int get rev => 0;

  @override
  String get title => 'test';
}

class _FakeStageContext implements StageContext {
  _FakeStageContext(this.workspace, this.scene);

  @override
  final WorkspaceController workspace;

  @override
  final ArtScene scene;

  @override
  int? get selected => workspace.selected;

  @override
  final StageTool tool = const StageTool();

  @override
  Map<String, Offset> get handles => const {};

  @override
  List<double> get crop => const [];

  @override
  bool get editingPath => false;
}

void main() {
  const viewport = StageViewport(
    Offset.zero,
    1.0,
    Rect.fromLTWH(0, 0, 800, 600),
    Size(800, 600),
  );

  ({WorkspaceController ws, DrawTools draw}) makeFixture() {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    final artLayers = [
      ArtLayer(Layer(1, 'One', LayerKind.shape, 0, 60, const [])),
      ArtLayer(Layer(2, 'Two', LayerKind.shape, 0, 60, const [])),
      ArtLayer(Layer(3, 'Three', LayerKind.shape, 0, 60, const [])),
    ];
    final boxes = <int, ArtBox>{
      1: const ArtBox(Offset(100, 100), Size(40, 40), 0, Offset.zero),
      2: const ArtBox(Offset(250, 100), Size(40, 40), 0, Offset.zero),
      3: const ArtBox(Offset(400, 100), Size(40, 40), 0, Offset.zero),
    };
    final ctx = _FakeStageContext(ws, _FakeArtScene(artLayers, boxes));
    final draw = DrawTools(ctx);
    addTearDown(draw.dispose);
    return (ws: ws, draw: draw);
  }

  void runLasso(
    DrawTools draw,
    List<Offset> points, {
    bool add = false,
    bool span = false,
  }) {
    draw.lassoDragStart(points.first);
    for (final p in points.skip(1)) {
      draw.lassoDragUpdate(p);
    }
    draw.lassoDragEnd(viewport, add: add, span: span);
  }

  List<Offset> box(double left, double right) => [
    Offset(left, 50),
    Offset(right, 50),
    Offset(right, 150),
    Offset(left, 150),
  ];

  test('plain lasso normalizes 1-item, multi-item, and empty selection with valid lead', () {
    final (:ws, :draw) = makeFixture();

    // 1-item lasso: single select with lead set and `many` empty.
    runLasso(draw, box(50, 150));
    expect(ws.selected, 1);
    expect(ws.many, isEmpty);
    expect(ws.selection.lead, 1);

    // Multi-item lasso: `many` populated, `selected` and `lead` kept valid.
    runLasso(draw, box(50, 300));
    expect(ws.many, {1, 2});
    expect(ws.selected, 2);
    expect(ws.selection.lead, 2);

    // Empty lasso: clears selection and lead completely.
    runLasso(draw, box(500, 600));
    expect(ws.selected, isNull);
    expect(ws.many, isEmpty);
    expect(ws.selection.lead, isNull);
  });

  test('Shift-lasso unions new hits into existing selection', () {
    final (:ws, :draw) = makeFixture();

    runLasso(draw, box(50, 150));
    expect(ws.selected, 1);

    runLasso(draw, box(200, 450), span: true);
    expect(ws.many, {1, 2, 3});
    expect(ws.selected, 3);
    expect(ws.selection.lead, 3);
  });

  test('Cmd-lasso toggles hits and normalizes down to single or empty', () {
    final (:ws, :draw) = makeFixture();

    // Start with {1, 2}.
    runLasso(draw, box(50, 300));
    expect(ws.many, {1, 2});

    // Cmd-lasso over {2, 3} removes 2 and adds 3 -> {1, 3}.
    runLasso(draw, box(200, 450), add: true);
    expect(ws.many, {1, 3});
    expect(ws.selected, 3);
    expect(ws.selection.lead, 3);

    // Cmd-lasso over {3} removes 3 -> single-selected 1 (many normalized empty).
    runLasso(draw, box(350, 450), add: true);
    expect(ws.selected, 1);
    expect(ws.many, isEmpty);
    expect(ws.selection.lead, 1);

    // Cmd-lasso over {1} removes 1 -> empty selection.
    runLasso(draw, box(50, 150), add: true);
    expect(ws.selected, isNull);
    expect(ws.many, isEmpty);
    expect(ws.selection.lead, isNull);
  });

  test('plain clickLayer keeps ws.selection.lead aligned with selected', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);

    clickLayer(ws, 2);
    expect(ws.selected, 2);
    expect(ws.many, isEmpty);
    expect(ws.selection.lead, 2);
  });

  test('lasso intersects partial layer bounds and skips locked layers', () {
    final ws = WorkspaceController();
    addTearDown(ws.dispose);
    final artLayers = [
      ArtLayer(
        Layer(1, 'Locked', LayerKind.shape, 0, 60, const [], locked: true),
      ),
      ArtLayer(
        Layer(2, 'LockedGroup', LayerKind.group, 0, 60, const [], locked: true),
      ),
      ArtLayer(
        Layer(3, 'ChildOfLocked', LayerKind.shape, 0, 60, const [], parent: 2),
      ),
      ArtLayer(Layer(4, 'WideBar', LayerKind.shape, 0, 60, const [])),
    ];
    final boxes = <int, ArtBox>{
      1: const ArtBox(Offset(100, 100), Size(40, 40), 0, Offset.zero),
      3: const ArtBox(Offset(100, 100), Size(40, 40), 0, Offset.zero),
      // WideBar spans x=[200..400], center at 300.
      4: const ArtBox(Offset(300, 100), Size(200, 40), 0, Offset.zero),
    };
    final draw = DrawTools(
      _FakeStageContext(ws, _FakeArtScene(artLayers, boxes)),
    );
    addTearDown(draw.dispose);

    // Drag across only the left edge of WideBar (x=[50..220]), overlapping locked 1 & 3 too.
    runLasso(draw, box(50, 220));
    expect(ws.selected, 4);
    expect(ws.many, isEmpty);
  });

  test('ArtGeometry.hits skips locked/ancestor-locked, respects shapes, seen AABB, and exact-over-slop', () {
    final artLayers = [
      ArtLayer(
        Layer(1, 'LockedBg', LayerKind.shape, 0, 60, const [], locked: true),
      ),
      ArtLayer(
        Layer(2, 'LockedGroup', LayerKind.group, 0, 60, const [], locked: true),
      ),
      ArtLayer(
        Layer(3, 'LockedChild', LayerKind.shape, 0, 60, const [], parent: 2),
      ),
      ArtLayer(
        Layer(
          4,
          'Circle',
          LayerKind.shape,
          0,
          60,
          const [],
          form: (shape: 'circle', colour: null, outline: false),
        ),
      ),
      ArtLayer(
        Layer(
          5,
          'ThinLine',
          LayerKind.shape,
          0,
          60,
          const [],
          form: (shape: 'rect', colour: null, outline: false),
        ),
      ),
      ArtLayer(Layer(6, 'UnderRect', LayerKind.shape, 0, 60, const [])),
    ];
    final boxes = <int, ArtBox>{
      1: const ArtBox(Offset(100, 100), Size(200, 200), 0, Offset.zero),
      3: const ArtBox(Offset(100, 100), Size(200, 200), 0, Offset.zero),
      // Circle centered at (100, 100), radius 50 (box 100x100).
      4: const ArtBox(Offset(100, 100), Size(100, 100), 0, Offset.zero),
      // Thin horizontal line at y=220, height=2.
      5: const ArtBox(Offset(100, 220), Size(100, 2), 0, Offset.zero),
      // UnderRect overlaps Circle at (100, 100) and extends to (145, 145).
      6: const ArtBox(Offset(100, 100), Size(100, 100), 0, Offset.zero),
    };
    final seen = <int, Rect>{
      // Tight seen rect clips UnderRect to x<=120 so (145, 145) is outside seen!
      6: const Rect.fromLTRB(50, 50, 120, 150),
    };
    final scene = _FakeArtScene(artLayers, boxes, seen);

    // Inside circle center: hits Circle (4) then UnderRect (6), skipping locked 1 & 3.
    expect(ArtGeometry.hits(scene, const Offset(100, 100)), [4, 6]);
    expect(ArtGeometry.hit(scene, const Offset(100, 100)), 4);

    // Corner of circle's bounding box (145, 145): outside circle AND outside UnderRect's tight seen rect.
    expect(ArtGeometry.hits(scene, const Offset(145, 145)), isEmpty);

    // Corner inside UnderRect's seen rect (55, 55): outside circle (dx=-45, dy=-45, r=63.6>50), hits UnderRect (6)!
    expect(ArtGeometry.hits(scene, const Offset(55, 55)), [6]);

    // 4px above ThinLine (y=216): misses with slop=0, hits with slop=5!
    expect(ArtGeometry.hits(scene, const Offset(100, 216), slop: 0), isEmpty);
    expect(ArtGeometry.hits(scene, const Offset(100, 216), slop: 5), [5]);
  });
}
