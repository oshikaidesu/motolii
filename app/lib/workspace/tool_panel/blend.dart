// The Tool Panel's Blend tool: lists the layers, front layer first, with the blend mode of each.
// Each mode is drawn as two overlapping discs, and the overlap shows the resulting color.
// Clicking a layer name selects it. Expanding a row shows every blend mode of that layer and the engine's Blending card (blend, clip).
// The list of modes comes from the engine (motolii_words); this file only draws them.
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;

import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedDisclosure;

import 'package:motolii/inspector/cards/blend_preview.dart'
    show exactBlendColor, nativeBlendModeOf;
import 'package:motolii/skin/hex_color.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show selectTimelineLayer;
import 'package:motolii/workspace/inspector_feed/panel.dart' show LayerCards;

/// The Blend tool: one row per layer, front layer first.
class BlendTool extends StatelessWidget {
  const BlendTool({super.key});
  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.document,
      WorkspaceAspect.picked,
    });
    if (ws.layers.isEmpty) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(Shape.s(18)),
          child: Text(
            'Add a layer to adjust blend modes.',
            textAlign: TextAlign.center,
            style: TextStyles.label(Grey.g56),
          ),
        ),
      );
    }
    return ListView(
      padding: EdgeInsets.symmetric(
        horizontal: WindowTokens.gap,
        vertical: Shape.s(6),
      ),
      children: [
        for (final l in ws.layers)
          _Row(
            l,
            key: ValueKey(l.id),
            picked: l.id == ws.selected || ws.many.contains(l.id),
          ),
      ],
    );
  }
}

/// One layer's row: name, current blend mode, and a disclosure that expands the canonical Blending card.
class _Row extends StatelessWidget {
  const _Row(this.l, {super.key, required this.picked});
  final Layer l;
  final bool picked;

  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, {WorkspaceAspect.document}), t = l.id;
    final ways = layerWords(ws, t, 'blend');
    final now = ways.isEmpty
        ? ''
        : (layerWord(ws, t, 'blend').isEmpty
              ? ways.first
              : layerWord(ws, t, 'blend'));
    final hasMatte = (layerValue(ws, t, 'clip', 0) ?? 0) > 0.5;

    Widget buildRow({required bool open, required bool hot}) => Container(
      height: Shape.z(34),
      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
      decoration: BoxDecoration(
        color: picked ? WindowTokens.well : null,
        borderRadius: Shape.round(5),
      ),
      child: Row(
        children: [
          Container(
            width: Shape.z(4),
            height: Shape.z(18),
            decoration: BoxDecoration(
              color: layerKindColor(l.kind),
              borderRadius: Shape.round(2),
            ),
          ),
          SizedBox(width: Shape.s(8)),
          Expanded(
            child: Pressable(
              cursor: SystemMouseCursors.click,
              onTap: () => selectTimelineLayer(ws, l.id),
              builder: (_, nameHot) => Text(
                l.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.name(
                  ways.isEmpty ? Grey.g56 : (nameHot ? Grey.g100 : Grey.g91),
                ),
              ),
            ),
          ),
          if (hasMatte) ...[
            Container(
              padding: EdgeInsets.symmetric(
                horizontal: Shape.s(4),
                vertical: Shape.s(1),
              ),
              decoration: BoxDecoration(
                color: WindowTokens.accent.withValues(alpha: 0.16),
                borderRadius: Shape.round(3),
              ),
              child: Text(
                'Matte',
                style: TextStyles.micro(WindowTokens.accent)
                    .copyWith(fontSize: TextStyles.px(8)),
              ),
            ),
            SizedBox(width: Shape.s(4)),
          ],
          if (ways.isNotEmpty) ...[
            // The mode is also shown as text because two small icons can look alike.
            SizedBox(
              width: Shape.z(74),
              child: Text(
                now.replaceAll('_', ' '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyles.micro(now == 'normal' ? Grey.g56 : Grey.g91),
              ),
            ),
            SizedBox(width: Shape.s(4)),
            Tip(
              'Blending Mode',
              child: Container(
                key: ValueKey('blend.${l.id}'),
                width: Shape.z(24),
                height: Shape.z(24),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: open
                      ? WindowTokens.accent
                      : (hot ? WindowTokens.raised : WindowTokens.well),
                  borderRadius: Shape.round(WindowTokens.radius),
                ),
                child: SizedBox.expand(child: CustomPaint(painter: _Way(now))),
              ),
            ),
          ],
        ],
      ),
    );
    if (ways.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: Shape.s(3)),
        child: buildRow(open: false, hot: false),
      );
    }
    return Padding(
      padding: EdgeInsets.only(bottom: Shape.s(3)),
      child: NakedDisclosure(
        defaultExpanded: false,
        enableFeedback: false,
        builder: (_, st, _) =>
            buildRow(open: st.isExpanded, hot: st.isHovered || st.isFocused),
        panel: Padding(
          padding: EdgeInsets.fromLTRB(
            Shape.s(18),
            Shape.s(4),
            Shape.s(6),
            Shape.s(4),
          ),
          child: LayerCards(layer: l.id, only: const ['Blending']),
        ),
      ),
    );
  }
}

/// Draws a blend mode as two overlapping discs: a warm one below and a cool one above.
/// The overlap uses the color the engine produces for that mode with the same two colors.
class _Way extends CustomPainter {
  _Way(this.way);
  final String way;
  static final _under = colorOfRgb(0xCC4D33), _over = colorOfRgb(0x3380E6);
  @override
  void paint(Canvas c, Size s) {
    final r = s.shortestSide * .27,
        a = Offset(s.width * .38, s.height / 2),
        b = Offset(s.width * .62, s.height / 2);
    c.drawCircle(a, r, Paint()..color = _under);
    c.drawCircle(b, r, Paint()..color = _over);
    final lens = Path.combine(
      PathOperation.intersect,
      Path()..addOval(Rect.fromCircle(center: a, radius: r)),
      Path()..addOval(Rect.fromCircle(center: b, radius: r)),
    );
    if (nativeBlendModeOf(way) case final mode?) {
      c.saveLayer(Offset.zero & s, Paint());
      c.drawPath(lens, Paint()..color = _under);
      c.drawPath(
        lens,
        Paint()
          ..color = _over
          ..blendMode = mode,
      );
      c.restore();
    } else {
      c.drawPath(lens, Paint()..color = exactBlendColor(way, _under, _over));
    }
  }

  @override
  bool shouldRepaint(_Way o) => o.way != way;
}
