// The rectangular selection marquee and multi-selection bounding boxes over the stage.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/stage/view_painter.dart';
import 'package:motolii/workspace/state/art_scene.dart';
import 'package:motolii/workspace/state/workspace_aspect.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

class PickMarks extends StatelessWidget {
  const PickMarks({
    super.key,
    required this.scene,
    required this.v,
    required this.lasso,
  });
  final ArtScene scene;
  final StageViewport v;
  final List<Offset>? lasso;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      WorkspaceScope.read(context).on[WorkspaceAspect.document],
      WorkspaceScope.read(context).on[WorkspaceAspect.picked],
      WorkspaceScope.read(context).seen,
    ]), // Where the layers are in the preview shown.
    builder: (context, _) {
      final ws = WorkspaceScope.read(context);
      final boxes = <List<Offset>>[
        if (ws.many.length > 1)
          for (final id in ws.many)
            if (scene.box(id) case final b?)
              [for (final c in b.corners) v.toScreen(c)],
      ];
      return IgnorePointer(
        child: CustomPaint(
          size: Size.infinite,
          painter: _MarksPainter(lasso, boxes),
        ),
      );
    },
  );
}

class _MarksPainter extends CustomPainter {
  _MarksPainter(this.lasso, this.boxes);
  final List<Offset>? lasso;
  final List<List<Offset>> boxes;

  @override
  void paint(Canvas c, Size s) {
    if (lasso case final l? when l.length > 1) {
      final rect = Rect.fromPoints(l.first, l.last);
      c.drawRect(
        rect,
        Paint()..color = WindowTokens.accent.withValues(alpha: 0.14),
      );
      c.drawRect(rect, linePaint(WindowTokens.accent, 1.0));
    }
    if (boxes.isEmpty) return;
    final perLayer = linePaint(
      WindowTokens.accent.withValues(alpha: 0.65),
      1.0,
    );
    Rect? union;
    for (final corners in boxes) {
      if (corners.length < 4) continue;
      c.drawPath(Path()..addPolygon(corners, true), perLayer);
      for (final pt in corners) {
        final r = Rect.fromLTWH(pt.dx, pt.dy, 0, 0);
        union = union == null ? r : union.expandToInclude(r);
      }
    }
    if (union != null) {
      c.drawRect(union, linePaint(WindowTokens.accent, 1.25));
    }
  }

  @override
  bool shouldRepaint(_MarksPainter o) => true;
}
