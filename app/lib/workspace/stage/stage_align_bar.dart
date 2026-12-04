// Zero-text geometric icon bar for Stage align / distribute / flip / fit with hover guide callbacks.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/workspace/state/document/command_writes.dart'
    show alignPicked, fitLayer, flipLayer;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd;
import 'package:motolii/workspace/state/stage/stage_service.dart'
    show stageConnected;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Compact geometric icon group placed in Stage OptionsStrip whenever layers are selected.
class StageAlignBar extends StatelessWidget {
  const StageAlignBar({super.key, required this.ws, this.onHoverAlign});

  final WorkspaceController ws;

  /// Fires with `'left'`, `'centre'`, `'right'`, `'top'`, `'middle'`, `'bottom'`, or `null` on exit.
  final ValueChanged<String?>? onHoverAlign;

  List<int> _picked() => ws.many.isNotEmpty
      ? ws.many.toList()
      : (ws.selected != null ? [ws.selected!] : const []);

  void _align(String how) {
    final ids = _picked();
    if (ids.isEmpty || !stageConnected(ws)) return;
    ws.after(alignPicked(ws, how, ids));
  }

  void _flip(String axis) {
    final ids = _picked();
    if (ids.isEmpty || !stageConnected(ws)) return;
    if (ids.length == 1) {
      ws.after(flipLayer(ws, ids.first, axis));
      return;
    }
    groupBegin(ws);
    for (final id in ids) {
      flipLayer(ws, id, axis);
    }
    ws.after(groupEnd(ws));
  }

  void _fit() {
    final ids = _picked();
    if (ids.isEmpty || !stageConnected(ws)) return;
    if (ids.length == 1) {
      ws.after(fitLayer(ws, ids.first, 'fit'));
      return;
    }
    groupBegin(ws);
    for (final id in ids) {
      fitLayer(ws, id, 'fit');
    }
    ws.after(groupEnd(ws));
  }

  @override
  Widget build(BuildContext context) {
    final ids = _picked();
    if (ids.isEmpty) return const SizedBox.shrink();
    final canDistribute = ids.length >= 3;

    Widget btn(
      String id,
      String tip,
      _AlignGlyph glyph,
      VoidCallback? onTap, {
      String? hoverKey,
    }) => MouseRegion(
      onEnter: hoverKey == null ? null : (_) => onHoverAlign?.call(hoverKey),
      onExit: hoverKey == null ? null : (_) => onHoverAlign?.call(null),
      child: Pressable(
        key: ValueKey('ws-stage-align-$id'),
        tip: tip,
        onTap: onTap,
        builder: (_, hot) => Container(
          width: Shape.z(20),
          height: Shape.z(20),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: hot ? WindowTokens.raised : null,
            borderRadius: Shape.round(4),
          ),
          child: CustomPaint(
            size: const Size.square(12),
            painter: _AlignGlyphPainter(
              glyph,
              onTap == null ? Grey.g38 : (hot ? Grey.g95 : Grey.g63),
            ),
          ),
        ),
      ),
    );

    return Row(
      key: const ValueKey('ws-stage-align-bar'),
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 1,
          height: Shape.z(14),
          margin: EdgeInsets.symmetric(horizontal: Shape.s(4)),
          color: WindowTokens.line,
        ),
        btn(
          'left',
          'Align Left',
          _AlignGlyph.left,
          () => _align('left'),
          hoverKey: 'left',
        ),
        btn(
          'centre',
          'Align Center',
          _AlignGlyph.centre,
          () => _align('centre'),
          hoverKey: 'centre',
        ),
        btn(
          'right',
          'Align Right',
          _AlignGlyph.right,
          () => _align('right'),
          hoverKey: 'right',
        ),
        SizedBox(width: Shape.s(2)),
        btn(
          'top',
          'Align Top',
          _AlignGlyph.top,
          () => _align('top'),
          hoverKey: 'top',
        ),
        btn(
          'middle',
          'Align Middle',
          _AlignGlyph.middle,
          () => _align('middle'),
          hoverKey: 'middle',
        ),
        btn(
          'bottom',
          'Align Bottom',
          _AlignGlyph.bottom,
          () => _align('bottom'),
          hoverKey: 'bottom',
        ),
        if (canDistribute) ...[
          SizedBox(width: Shape.s(2)),
          btn(
            'across',
            'Distribute Horizontally',
            _AlignGlyph.across,
            () => _align('across'),
          ),
          btn(
            'down',
            'Distribute Vertically',
            _AlignGlyph.down,
            () => _align('down'),
          ),
        ],
        Container(
          width: 1,
          height: Shape.z(14),
          margin: EdgeInsets.symmetric(horizontal: Shape.s(4)),
          color: WindowTokens.line,
        ),
        btn('flip-x', 'Flip Horizontal', _AlignGlyph.flipX, () => _flip('x')),
        btn('flip-y', 'Flip Vertical', _AlignGlyph.flipY, () => _flip('y')),
        btn('fit', 'Fit to Canvas', _AlignGlyph.fit, _fit),
      ],
    );
  }
}

enum _AlignGlyph {
  left,
  centre,
  right,
  top,
  middle,
  bottom,
  across,
  down,
  flipX,
  flipY,
  fit,
}

class _AlignGlyphPainter extends CustomPainter {
  const _AlignGlyphPainter(this.glyph, this.color);
  final _AlignGlyph glyph;
  final Color color;

  @override
  void paint(Canvas c, Size s) {
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round;
    final fill = Paint()..color = color;
    final dim = Paint()..color = color.withValues(alpha: 0.45);
    switch (glyph) {
      case _AlignGlyph.left:
        c.drawLine(const Offset(1.5, 1), const Offset(1.5, 11), line);
        c.drawRect(const Rect.fromLTWH(3.5, 2.5, 7, 2.5), fill);
        c.drawRect(const Rect.fromLTWH(3.5, 7, 4.5, 2.5), fill);
      case _AlignGlyph.centre:
        c.drawLine(const Offset(6, 1), const Offset(6, 11), line);
        c.drawRect(const Rect.fromLTWH(2, 2.5, 8, 2.5), fill);
        c.drawRect(const Rect.fromLTWH(3.5, 7, 5, 2.5), fill);
      case _AlignGlyph.right:
        c.drawLine(const Offset(10.5, 1), const Offset(10.5, 11), line);
        c.drawRect(const Rect.fromLTWH(1.5, 2.5, 7, 2.5), fill);
        c.drawRect(const Rect.fromLTWH(4, 7, 4.5, 2.5), fill);
      case _AlignGlyph.top:
        c.drawLine(const Offset(1, 1.5), const Offset(11, 1.5), line);
        c.drawRect(const Rect.fromLTWH(2.5, 3.5, 2.5, 7), fill);
        c.drawRect(const Rect.fromLTWH(7, 3.5, 2.5, 4.5), fill);
      case _AlignGlyph.middle:
        c.drawLine(const Offset(1, 6), const Offset(11, 6), line);
        c.drawRect(const Rect.fromLTWH(2.5, 2, 2.5, 8), fill);
        c.drawRect(const Rect.fromLTWH(7, 3.5, 2.5, 5), fill);
      case _AlignGlyph.bottom:
        c.drawLine(const Offset(1, 10.5), const Offset(11, 10.5), line);
        c.drawRect(const Rect.fromLTWH(2.5, 1.5, 2.5, 7), fill);
        c.drawRect(const Rect.fromLTWH(7, 4, 2.5, 4.5), fill);
      case _AlignGlyph.across:
        c.drawLine(const Offset(1.5, 1.5), const Offset(1.5, 10.5), line);
        c.drawLine(const Offset(10.5, 1.5), const Offset(10.5, 10.5), line);
        c.drawRect(const Rect.fromLTWH(4.5, 3, 3, 6), fill);
      case _AlignGlyph.down:
        c.drawLine(const Offset(1.5, 1.5), const Offset(10.5, 1.5), line);
        c.drawLine(const Offset(1.5, 10.5), const Offset(10.5, 10.5), line);
        c.drawRect(const Rect.fromLTWH(3, 4.5, 6, 3), fill);
      case _AlignGlyph.flipX:
        c.drawLine(const Offset(6, 1), const Offset(6, 11), line);
        c.drawPath(
          Path()
            ..moveTo(4.5, 3)
            ..lineTo(1.5, 6)
            ..lineTo(4.5, 9)
            ..close(),
          fill,
        );
        c.drawPath(
          Path()
            ..moveTo(7.5, 3)
            ..lineTo(10.5, 6)
            ..lineTo(7.5, 9)
            ..close(),
          dim,
        );
      case _AlignGlyph.flipY:
        c.drawLine(const Offset(1, 6), const Offset(11, 6), line);
        c.drawPath(
          Path()
            ..moveTo(3, 4.5)
            ..lineTo(6, 1.5)
            ..lineTo(9, 4.5)
            ..close(),
          fill,
        );
        c.drawPath(
          Path()
            ..moveTo(3, 7.5)
            ..lineTo(6, 10.5)
            ..lineTo(9, 7.5)
            ..close(),
          dim,
        );
      case _AlignGlyph.fit:
        c.drawRect(const Rect.fromLTWH(1.5, 1.5, 9, 9), line);
        c.drawRect(const Rect.fromLTWH(3.8, 3.8, 4.4, 4.4), fill);
    }
  }

  @override
  bool shouldRepaint(_AlignGlyphPainter old) =>
      old.glyph != glyph || old.color != color;
}
