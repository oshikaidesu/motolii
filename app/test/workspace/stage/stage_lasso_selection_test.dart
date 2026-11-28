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
  _FakeArtScene(this.layers, this._boxes);

  @override
  final List<ArtLayer> layers;
  final Map<int, ArtBox> _boxes;

  @override
  ArtBox? box(int id) => _boxes[id];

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
}
