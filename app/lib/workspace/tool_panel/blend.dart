// The Tool Panel's Blend tool: lists the layers, front layer first, with the blend mode of each.
// Each mode is drawn as two overlapping discs, and the overlap shows the resulting color.
// Clicking a layer name selects it. Expanding a row shows every blend mode of that layer and the engine's Blending card (blend, clip).
// The list of modes comes from the engine (motolii_words); this file only draws them.
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable, IconPress;

import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedDisclosure, NakedFocusableDetector;

import 'package:motolii/skin/hex_color.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/paint_helpers.dart';
import 'package:motolii/widgets/tip.dart' show Tip;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart';
import 'package:motolii/workspace/state/layers/layer_writes.dart';
import 'package:motolii/workspace/state/workspace_aspect.dart';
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

/// One layer's row: name, current blend mode, and a disclosure that expands the list of all modes.
class _Row extends StatefulWidget {
  const _Row(this.l, {super.key, required this.picked});
  final Layer l;
  final bool picked;
  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  String? _hover;
  @override
  Widget build(BuildContext context) {
    final l = widget.l,
        ws = WorkspaceScope.of(context, {WorkspaceAspect.document}),
        t = l.id;
    final ways = layerWords(ws, t, 'blend');
    final now = ways.isEmpty
        ? ''
        : (layerWord(ws, t, 'blend').isEmpty
              ? ways.first
              : layerWord(ws, t, 'blend'));
    void say(String name, String word) {
      sayLayer(ws, t, name, word);
    }

    Widget buildRow({required bool open, required bool hot}) => Container(
      height: Shape.z(34),
      padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
      decoration: BoxDecoration(
        color: widget.picked ? WindowTokens.well : null,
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
              cursor: SystemMouseCursors.basic,
              onTap: () => selectTimelineLayer(ws, l.id),
              builder: (_, _) => Text(
                l.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.name(ways.isEmpty ? Grey.g56 : Grey.g91),
              ),
            ),
          ),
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
                child: paintInk((ink) => _Way(now, ink))(
                  open ? WindowTokens.onAccent : (hot ? Grey.g95 : Grey.g76),
                ),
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
    // Group the modes: normal, darker, lighter, contrast, difference, color.
    // A mode that is in none of the groups goes with normal.
    final groups = <List<String>>[[], [], [], [], [], []];
    for (final w in ways) {
      groups[_group(w)].add(w);
    }
    for (final (k, g) in groups.indexed) {
      g.sort((x, y) => _order[k].indexOf(x).compareTo(_order[k].indexOf(y)));
    }
    return Padding(
      padding: EdgeInsets.only(bottom: Shape.s(3)),
      child: NakedDisclosure(
        defaultExpanded: false,
        enableFeedback: false,
        builder: (_, st, _) =>
            buildRow(open: st.isExpanded, hot: st.isHovered || st.isFocused),
        panel: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                Shape.s(18),
                Shape.s(4),
                Shape.s(6),
                Shape.s(2),
              ),
              child: Wrap(
                spacing: 2,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final (k, g) in groups.indexed)
                    if (g.isNotEmpty) ...[
                      if (k > 0) SizedBox(width: Shape.s(8)),
                      for (final w in g)
                        NakedFocusableDetector(
                          canRequestFocus: false,
                          onHoverChange: (over) =>
                              setState(() => _hover = over ? w : null),
                          child: IconPress(
                            paintInk((ink) => _Way(w, ink)),
                            rest: WindowTokens.well,
                            ink: Grey.g76,
                            key: ValueKey('blend.${l.id}.$w'),
                            tip: w.replaceAll('_', ' '),
                            size: Shape.z(26),
                            on: w == now,
                            onTap: () => say('blend', w),
                          ),
                        ),
                    ],
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                Shape.s(20),
                Shape.s(2),
                Shape.s(6),
                Shape.s(4),
              ),
              child: Text(
                (_hover ?? now).replaceAll('_', ' '),
                style: TextStyles.micro(Grey.g76),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(
                Shape.s(18),
                0,
                Shape.s(6),
                Shape.s(2),
              ),
              child: LayerCards(layer: l.id, only: const ['Blending']),
            ),
          ],
        ),
      ),
    );
  }
}

/// The After Effects group of a blend mode: 0 normal, 1 darker, 2 lighter, 3 contrast, 4 difference, 5 color.
int _group(String w) => _order.indexWhere((g) => g.contains(w)).clamp(0, 5);

/// The After Effects blend mode groups, and the order of the modes within each group.
const _order = [
  ['normal'],
  ['darken', 'multiply', 'color_burn', 'linear_burn', 'darker_color'],
  ['add', 'lighten', 'screen', 'color_dodge', 'lighter_color'],
  [
    'overlay',
    'soft_light',
    'hard_light',
    'linear_light',
    'vivid_light',
    'pin_light',
  ],
  ['difference', 'exclusion', 'subtract', 'divide'],
  ['hue', 'saturation', 'color', 'luminosity'],
];

/// Draws a blend mode as two overlapping discs: a warm one below and a cool one above.
/// The overlap uses the color the engine produces for that mode with the same two colors.
class _Way extends CustomPainter {
  _Way(this.way, this.ink);
  final String way;
  final Color ink;
  static final _under = colorOfRgb(0xCC4D33), _over = colorOfRgb(0x3380E6);
  static final _meets = <String, Color>{
    'normal': colorOfRgb(0x3380E6),
    'add': colorOfRgb(0xD193EA),
    'multiply': colorOfRgb(0x27222D),
    'screen': colorOfRgb(0xCE8FE7),
    'darken': colorOfRgb(0x334D33),
    'lighten': colorOfRgb(0xCC80E6),
    'overlay': colorOfRgb(0xAD4D5C),
    'soft_light': colorOfRgb(0xB34D66),
    'hard_light': colorOfRgb(0x524ED7),
    'color_dodge': colorOfRgb(0xFF9BFF),
    'color_burn': colorOfRgb(0x00001D),
    'difference': colorOfRgb(0x9933B3),
    'exclusion': colorOfRgb(0xAD80BD),
    'hue': colorOfRgb(0x397AD2),
    'saturation': colorOfRgb(0xDC4729),
    'color': colorOfRgb(0x2F7CE2),
    'luminosity': colorOfRgb(0xD05137),
    'linear_burn': colorOfRgb(0x00001A),
    'linear_light': colorOfRgb(0x334EFF),
    'vivid_light': colorOfRgb(0x804DFF),
    'pin_light': colorOfRgb(0x664DCD),
    'darker_color': colorOfRgb(0xCC4D33),
    'lighter_color': colorOfRgb(0x3380E6),
    'subtract': colorOfRgb(0x990000),
    'divide': colorOfRgb(0xFF9939),
  };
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
    c.drawPath(lens, Paint()..color = _meets[way] ?? _over);
  }

  @override
  bool shouldRepaint(_Way o) => o.way != way || o.ink != ink;
}
