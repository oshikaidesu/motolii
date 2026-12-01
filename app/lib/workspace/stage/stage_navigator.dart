// The stage's navigator: the whole frame in miniature, with the part in view outlined.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/workspace/stage/stage_tokens.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/stage/view_painter.dart';
import 'package:motolii/workspace/state/art_scene.dart';

/// The navigator: the whole frame in miniature, the part the viewport shows outlined. Shown only when zoomed past fit.
class StageNavigator extends StatelessWidget {
  const StageNavigator({
    super.key,
    required this.scene,
    required this.view,
    this.texture,
    this.onPanTo,
  });
  final ArtScene scene;
  final StageViewport view;

  /// The engine's preview of the whole frame, drawn under the outline. It is the same texture the stage shows.
  final int? texture;

  /// Called with a composition coordinate when the user clicks or drags on the minimap.
  final ValueChanged<Offset>? onPanTo;

  void _seek(Offset local, double w, double h) {
    if (onPanTo == null || w <= 0 || h <= 0) return;
    final u = (local.dx / w).clamp(0.0, 1.0);
    final v = (local.dy / h).clamp(0.0, 1.0);
    onPanTo!(Offset(u * ArtGeometry.comp.width, v * ArtGeometry.comp.height));
  }

  @override
  Widget build(BuildContext context) {
    final w = StageTokens.mapW;
    final compW = ArtGeometry.comp.width > 0 ? ArtGeometry.comp.width : 1.0;
    final compH = ArtGeometry.comp.height > 0 ? ArtGeometry.comp.height : 1.0;
    final h = w * compH / compW;
    final map = Stack(
      fit: StackFit.expand,
      children: [
        if (texture != null)
          Texture(textureId: texture!, filterQuality: FilterQuality.medium),
        CustomPaint(
          painter: _MapPainter(
            scene,
            Rect.fromPoints(
              view.toComposition(view.area.topLeft),
              view.toComposition(view.area.bottomRight),
            ),
          ),
        ),
      ],
    );
    return Container(
      width: w + 8,
      height: h + 8,
      padding: EdgeInsets.all(Shape.s(4)),
      color: WindowTokens.card,
      child: onPanTo == null
          ? map
          : MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: (d) => _seek(d.localPosition, w, h),
                onPanStart: (d) => _seek(d.localPosition, w, h),
                onPanUpdate: (d) => _seek(d.localPosition, w, h),
                onPanCancel: () {},
                child: map,
              ),
            ),
    );
  }
}

class _MapPainter extends CustomPainter {
  _MapPainter(this.scene, this.shown);
  final ArtScene scene;
  final Rect shown;
  @override
  void paint(Canvas c, Size s) {
    final compW = ArtGeometry.comp.width > 0 ? ArtGeometry.comp.width : 1.0;
    final k = s.width / compW;
    c.save();
    c.clipRect(Offset.zero & s);
    c.scale(k);
    c.restore();
    final r = Rect.fromLTRB(
      shown.left * k,
      shown.top * k,
      shown.right * k,
      shown.bottom * k,
    ).intersect(Offset.zero & s);
    c.drawRect(r.deflate(.75), linePaint(WindowTokens.accent, 1.5));
  }

  @override
  bool shouldRepaint(_MapPainter o) => o.scene != scene || o.shown != shown;
}
