// The stage's navigator: the whole frame in miniature, with the part in view outlined.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/workspace/stage/stage_tokens.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/stage/view_painter.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart'
    show CameraViewLink;
import 'package:motolii/workspace/state/workspace_scope.dart';

/// The navigator: the whole frame in miniature, the part the viewport shows outlined. Shown only when zoomed past fit.
class StageNavigator extends StatefulWidget {
  const StageNavigator({
    super.key,
    required this.view,
    this.texture,
    this.onPanTo,
  });
  final StageViewport view;

  /// The engine's preview of the whole frame, drawn under the outline. It is the same texture the stage shows.
  final int? texture;

  /// Called with a composition coordinate when the user clicks or drags on the minimap.
  final ValueChanged<Offset>? onPanTo;

  @override
  State<StageNavigator> createState() => _StageNavigatorState();
}

class _StageNavigatorState extends State<StageNavigator> {
  final _link = CameraViewLink();

  void _syncLiveTexture() {
    if (!mounted) return;
    final ws = WorkspaceScope.maybeRead(context);
    if (ws == null) return;
    final visible =
        context.findAncestorWidgetOfExactType<Offstage>()?.offstage != true;
    _link.tell(ws, visible && widget.texture != null);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncLiveTexture());
  }

  @override
  void didUpdateWidget(covariant StageNavigator oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) => _syncLiveTexture());
  }

  @override
  void dispose() {
    _link.forget();
    super.dispose();
  }

  void _seek(Offset local, double w, double h) {
    if (widget.onPanTo == null || w <= 0 || h <= 0) return;
    final u = (local.dx / w).clamp(0.0, 1.0);
    final v = (local.dy / h).clamp(0.0, 1.0);
    widget.onPanTo!(
      Offset(
        u * widget.view.composition.width,
        v * widget.view.composition.height,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final w = StageTokens.mapW;
    final compW = widget.view.composition.width > 0
        ? widget.view.composition.width
        : 1.0;
    final compH = widget.view.composition.height > 0
        ? widget.view.composition.height
        : 1.0;
    final h = w * compH / compW;
    final map = Stack(
      fit: StackFit.expand,
      children: [
        if (widget.texture != null)
          Texture(
            textureId: widget.texture!,
            filterQuality: FilterQuality.medium,
          ),
        CustomPaint(
          painter: _MapPainter(
            Rect.fromPoints(
              widget.view.toComposition(widget.view.area.topLeft),
              widget.view.toComposition(widget.view.area.bottomRight),
            ),
            compW,
          ),
        ),
      ],
    );
    return Container(
      width: w + 8,
      height: h + 8,
      padding: EdgeInsets.all(Shape.s(4)),
      color: WindowTokens.card,
      child: widget.onPanTo == null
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
            ).withHints(const [ActionHint.drag('pan')]),
    );
  }
}

class _MapPainter extends CustomPainter {
  _MapPainter(this.shown, this.compW);
  final Rect shown;
  final double compW;
  @override
  void paint(Canvas c, Size s) {
    final k = s.width / compW;
    final r = Rect.fromLTRB(
      shown.left * k,
      shown.top * k,
      shown.right * k,
      shown.bottom * k,
    ).intersect(Offset.zero & s);
    c.drawRect(r.deflate(.75), linePaint(WindowTokens.accent, 1.5));
  }

  @override
  bool shouldRepaint(_MapPainter o) => o.shown != shown || o.compW != compW;
}
