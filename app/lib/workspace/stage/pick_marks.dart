// The rectangular selection marquee and multi-selection bounding boxes over the stage.
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/stage/view_painter.dart';
import 'package:motolii/workspace/state/art_scene.dart';
import 'package:motolii/workspace/state/workspace_aspect.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

class PickMarks extends StatefulWidget {
  const PickMarks({
    super.key,
    required this.scene,
    required this.v,
    required this.lasso,
    this.skipPrimary = false,
  });
  final ArtScene scene;
  final StageViewport v;
  final List<Offset>? lasso;

  /// True when [ViewPainter] already draws the primary selected layer's frame.
  final bool skipPrimary;

  @override
  State<PickMarks> createState() => _PickMarksState();
}

class _PickMarksState extends State<PickMarks> {
  WorkspaceController? _ws;
  Listenable? _listenable;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ws = WorkspaceScope.read(context);
    if (!identical(ws, _ws)) {
      _ws = ws;
      _listenable = Listenable.merge([
        ws.on[WorkspaceAspect.document],
        ws.on[WorkspaceAspect.picked],
        ws.seen,
      ]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ws = _ws!;
    return ListenableBuilder(
      listenable: _listenable!,
      builder: (context, _) {
        final primary = widget.skipPrimary ? ws.selected : null;
        final boxes = <({List<Offset> corners, bool outline})>[
          if (ws.many.length > 1)
            for (final id in ws.many)
              if (widget.scene.box(id) case final b?)
                (
                  corners: [for (final c in b.corners) widget.v.toScreen(c)],
                  outline: id != primary,
                ),
        ];
        return IgnorePointer(
          child: CustomPaint(
            size: Size.infinite,
            painter: _MarksPainter(widget.lasso, boxes),
          ),
        );
      },
    );
  }
}

class _MarksPainter extends CustomPainter {
  _MarksPainter(this.lasso, this.boxes);
  final List<Offset>? lasso;
  final List<({List<Offset> corners, bool outline})> boxes;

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
    for (final entry in boxes) {
      final corners = entry.corners;
      if (corners.length < 4) continue;
      if (entry.outline) {
        c.drawPath(Path()..addPolygon(corners, true), perLayer);
      }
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
  bool shouldRepaint(_MarksPainter o) {
    if (!listEquals(o.lasso, lasso)) return true;
    if (o.boxes.length != boxes.length) return true;
    for (var i = 0; i < boxes.length; i++) {
      if (o.boxes[i].outline != boxes[i].outline ||
          !listEquals(o.boxes[i].corners, boxes[i].corners)) {
        return true;
      }
    }
    return false;
  }
}
