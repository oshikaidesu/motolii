// Tests for on-stage 2D/3D transform gizmo geometry, handle export, and D/G tool commands.
import 'dart:math' as math;
import 'dart:ui' show Offset, Size;

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/workspace/stage/selection_handles.dart';
import 'package:motolii/workspace/stage/stage.dart' show stageToolCommands;
import 'package:motolii/workspace/state/art_scene.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

void main() {
  group('Transform gizmo geometry & handles', () {
    test(
      'computes orthogonal X/Y arrow tips and rotation ring from ArtBox',
      () {
        const box = ArtBox(
          Offset(200, 150),
          Size(200, 100),
          0.0,
          Offset(200, 150),
        );

        final g = gizmoGeometry((p) => p, box);
        expect(g.origin, const Offset(200, 150));
        expect(g.xAxis.dx, closeTo(1.0, 1e-6));
        expect(g.xAxis.dy, closeTo(0.0, 1e-6));
        expect(g.yAxis.dx, closeTo(0.0, 1e-6));
        expect(g.yAxis.dy, closeTo(1.0, 1e-6));
        expect(g.xTip.dx, closeTo(254.0, 1e-6));
        expect(g.xTip.dy, closeTo(150.0, 1e-6));
        expect(g.yTip.dx, closeTo(200.0, 1e-6));
        expect(g.yTip.dy, closeTo(204.0, 1e-6));
        expect(g.ringRadius, 38.0);

        final off = selectionHandles((p) => p, box, knob: true, gizmo: false);
        expect(off.containsKey('gizmo x'), isFalse);

        final on = selectionHandles((p) => p, box, knob: true, gizmo: true);
        expect(on['gizmo x']!.dx, closeTo(254.0, 1e-6));
        expect(on['gizmo y']!.dy, closeTo(204.0, 1e-6));
        expect(on['gizmo rot'], isNotNull);
        expect((on['gizmo rot']! - g.origin).distance, closeTo(38.0, 1e-3));
        expect(on.containsKey('gizmo pitch'), isFalse);

        final on3d = selectionHandles(
          (p) => p,
          box,
          knob: true,
          gizmo: true,
          gizmo3d: true,
        );
        expect(on3d['gizmo pitch'], const Offset(200, 112));
        expect(on3d['gizmo yaw'], const Offset(162, 150));
        expect(on3d['gizmo z'], const Offset(176, 174));
      },
    );

    test('follows rotated layer axes accurately', () {
      const box = ArtBox(
        Offset(100, 100),
        Size(100, 100),
        math.pi / 2,
        Offset(100, 100),
      );

      final g = gizmoGeometry((p) => p, box);
      expect(g.xAxis.dx, closeTo(0.0, 1e-6));
      expect(g.xAxis.dy, closeTo(1.0, 1e-6));
      expect(g.yAxis.dx, closeTo(-1.0, 1e-6));
      expect(g.yAxis.dy, closeTo(0.0, 1e-6));
    });
  });

  group('Stage tool commands (G / D)', () {
    test('tool.gizmo and tool.pivotMode toggle select options cleanly', () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final cmds = stageToolCommands(ws);

      cmds['tool.gizmo']!();
      expect((ws.view['stage.options'] as Map)['sel.gizmo'], 1);
      expect(ws.view['stage.tool'], 0);

      cmds['tool.gizmo']!();
      expect((ws.view['stage.options'] as Map)['sel.gizmo'], 0);

      cmds['tool.pivotMode']!();
      expect((ws.view['stage.options'] as Map)['sel.pivotMode'], 1);
      expect(ws.view['stage.tool'], 0);

      cmds['tool.pivotMode']!();
      expect((ws.view['stage.options'] as Map)['sel.pivotMode'], 0);
    });
  });
}
