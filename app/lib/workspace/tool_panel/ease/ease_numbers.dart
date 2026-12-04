// The numbers of an easing, shown exactly. Under the graph the easing's name carries the Inspector's fold mark and
// opens the numbers as a card over the foot of the graph, as an Inspector card does.
// The names are those of AbsentMotion's Keyframes.kt.
// Waves and steps are entered as a count rather than a length, which is how people think of them.
// Overshoot is switched here, next to the numbers it affects, rather than in a menu.
// Without it Y stops at 0 and 1, so typing a number cannot silently push the curve out of reach.
import 'dart:math' as math;

import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/easing/ease_text.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedDisclosure;
import 'package:motolii/widgets/disclosure_triangle.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/controls.dart' show Chip, Pressable;
import 'package:motolii/widgets/number_field.dart';

typedef _Number = ({String name, int at, double lo, double hi, bool many});
_Number _n(String name, int at, double lo, double hi, {bool many = false}) =>
    (name: name, at: at, lo: lo, hi: hi, many: many);

// For each easing kind: its default numbers, then the numbers shown with their range.
// The kinds and defaults follow engine/motion/easing_curves.h. The range is how far a drag takes the number.
final _kinds = <String, (List<double>, List<_Number>)>{
  'Bezier': (
    const [0, 0, 1, 1],
    [
      _n('X1', 0, 0, 1),
      _n('Y1', 1, -2, 3),
      _n('X2', 2, 0, 1),
      _n('Y2', 3, -2, 3),
    ],
  ),
  'Bounce': (
    const [.3, .8],
    [_n('Length', 0, .02, 1), _n('Bounce', 1, 0, .95)],
  ),
  'Elastic': (
    const [.25, 1, .5, 1],
    [_n('Half', 0, .02, .98), _n('Decay', 2, 0, 1), _n('Strength', 3, 0, 1)],
  ),
  'Cyclic': (
    const [2 / 7, 0, .5, 0, 0],
    [
      _n('Waves', 0, 1, 50, many: true),
      _n('Sharp', 1, 0, 1),
      _n('Crest', 2, .02, .98),
      _n('Floor', 3, 0, 1),
    ],
  ),
  'Random': (
    const [.5, .5, .5, .5, .5, 0],
    [
      _n('Rate', 0, 0, 1),
      _n('Size', 1, 0, 1),
      _n('Seed', 2, 0, 1),
      _n('Fade', 3, 0, 1),
      _n('Warp', 4, 0, 1),
      _n('Tilt', 5, 0, 1),
    ],
  ),
  'Steps': (
    const [.25, 0],
    [_n('Steps', 0, 1, 50, many: true), _n('Smooth', 1, 0, 1)],
  ),
  'ElasticSteps': (
    const [.2, .5],
    [_n('Steps', 0, 1, 20, many: true), _n('Over', 1, 0, 1)],
  ),
};

/// Maps perceptual Spring controls (`bounce` 0..1, `speed` 0.4..2.0) to Motolii's engine-native `Elastic` curve.
String springToElastic({required double bounce, double speed = 1.0}) {
  final b = bounce.clamp(0.0, 1.0);
  final sp = speed.clamp(0.4, 2.0);
  final half = (0.36 / sp).clamp(0.06, 0.85);
  final decay = (0.14 + b * 0.78).clamp(0.05, 0.95);
  final strength = (0.20 + b * 0.80).clamp(0.10, 1.0);
  return 'Elastic ${half.toStringAsFixed(3)} 1 ${decay.toStringAsFixed(3)} ${strength.toStringAsFixed(3)}';
}

/// Curated perceptual spring presets exposed in the Ease editor.
const springPresets = <(String, double, double)>[
  ('Snappy', 0.22, 1.45),
  ('Smooth', 0.35, 0.95),
  ('Bouncy', 0.62, 1.15),
  ('Wobbly', 0.86, 0.85),
];

/// Whether the numbers are open. It stays as the user left it, like the Inspector's cards.
bool easeNumbersOpen = false;

/// Whether the easing uses its kind's default numbers. A tile then draws the kind itself, otherwise the easing's own curve.
bool easeIsUsual(String said) {
  final w = said.split(' '), usual = _kinds[w.first]?.$1;
  // A Bezier tile already draws its own numbers.
  if (usual == null || w.length == 1 || w.first == 'Bezier') return true;
  return [
    for (final (i, x) in w.skip(1).indexed)
      (double.tryParse(x) ?? 0) - (i < usual.length ? usual[i] : 0),
  ].every((d) => d.abs() < 1e-6);
}

/// The easing's name with the fold-out card of its numbers.
class EaseNumbers extends StatefulWidget {
  const EaseNumbers({
    super.key,
    required this.card,
    required this.onChanged,
    this.overshoot = false,
    this.onOvershoot,
  });

  /// The easing being edited: one card, or the whole easing, which has a name and no numbers.
  final Ease card;

  /// Called with the changed easing.
  final ValueChanged<Ease> onChanged;

  /// Whether a Bezier may go past 0 and 1 in Y
  final bool overshoot;

  /// Called when the user toggles Overshoot.
  final VoidCallback? onOvershoot;
  @override
  State<EaseNumbers> createState() => _EaseNumbersState();
}

class _EaseNumbersState extends State<EaseNumbers> {
  @override
  Widget build(BuildContext context) {
    final word = said(widget.card),
        laid = easeIsLaid(word),
        turned = easeIsTurned(word),
        plain = turned ? easeTurn(word) : word;
    final w = plain.split(' '),
        bezier = w.first == 'Linear' || w.first == 'Bezier',
        kind = laid ? null : _kinds[bezier ? 'Bezier' : w.first];
    Widget name(bool hot, bool open) => SizedBox(
      height: Shape.z(16),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            (laid ? 'Result' : easeWord(widget.card)).toUpperCase(),
            maxLines: 1,
            style: TextStyles.micro(hot ? Grey.g95 : Grey.g63)
                .copyWith(letterSpacing: .6),
          ),
          if (kind != null) ...[
            SizedBox(width: Shape.s(3)),
            DisclosureTriangle(open: open, hot: hot),
          ],
        ],
      ),
    );
    if (kind == null) {
      return Align(
        alignment: Alignment.bottomCenter,
        child: name(false, false),
      );
    }
    final said_ = [for (final x in w.skip(1)) double.tryParse(x) ?? 0];
    final now = w.first == 'Linear'
        ? kind.$1
        : [
            for (final (i, u) in kind.$1.indexed)
              i < said_.length ? said_[i] : u,
          ];
    void change(int at, double to) {
      final next = [...now]..[at] = to,
          made = bezier
              ? 'Bezier ${next.join(' ')}'
              : '${w.first} ${next.join(' ')}';
      widget.onChanged(heard(turned ? easeTurn(made) : made));
    }

    return Align(
      alignment: Alignment.bottomCenter,
      child: NakedDisclosure(
        expanded: easeNumbersOpen,
        onExpandedChanged: (open) => setState(() => easeNumbersOpen = open),
        enableFeedback: false,
        builder: (_, st, _) => KeyedSubtree(
          key: const ValueKey('ease-numbers'),
          child: name(st.isHovered || st.isFocused, st.isExpanded),
        ),
        panel: Container(
          color: WindowTokens.card,
          padding: EdgeInsets.all(Shape.s(3)),
          child: LayoutBuilder(
            builder: (_, box) {
              final each =
                  (box.maxWidth - Shape.s(3)) /
                      (box.maxWidth / Shape.z(92)).floor().clamp(
                        1,
                        kind.$2.length,
                      ) -
                  Shape.s(3);
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: Shape.s(3),
                    runSpacing: Shape.s(3),
                    children: [
                      for (final n in kind.$2)
                        if ((
                              n.name.startsWith('Y') && !widget.overshoot
                                  ? 0.0
                                  : n.lo,
                              n.name.startsWith('Y') && !widget.overshoot
                                  ? 1.0
                                  : n.hi,
                            )
                            case (final lo, final hi))
                          SizedBox(
                            width: each,
                            child: NumberField(
                              key: ValueKey('ease-number-${n.name}'),
                              inline: true,
                              caption: n.name,
                              accent: WindowTokens.accent,
                              value: () => n.many ? 1 / now[n.at] : now[n.at],
                              text: (v, _) => n.many
                                  ? v.toStringAsFixed(
                                      v == v.roundToDouble() ? 0 : 2,
                                    )
                                  : v.toStringAsFixed(2),
                              min: lo,
                              max: hi,
                              perPx: n.many ? .05 : (hi - lo) / 200,
                              // Dragging stops at the range given in _kinds.
                              reach: (to, _) => to.clamp(lo, hi),
                              // A typed number is limited only where the engine limits it: Bezier X to 0..1
                              // (interp_ease in engine/motion/easing_curves.h clamps x1 and x2), and Y too while Overshoot is off.
                              onChange: (v) => change(
                                n.at,
                                n.many
                                    ? 1 / (v <= 0 ? 0.01 : v)
                                    : (n.name.startsWith('X') ||
                                              n.name.startsWith('Y') &&
                                                  !widget.overshoot
                                          ? v.clamp(lo, hi)
                                          : v),
                              ),
                            ),
                          ),
                      if (bezier)
                        SizedBox(
                          width: each,
                          child: Chip(
                            key: const ValueKey('ease-overshoot'),
                            label: 'Overshoot',
                            on: widget.overshoot,
                            onTap: widget.onOvershoot,
                          ),
                        ),
                    ],
                  ),
                  if (w.first == 'Elastic' || bezier) ...[
                    SizedBox(height: Shape.s(3)),
                    Row(
                      children: [
                        for (var i = 0; i < springPresets.length; i++) ...[
                          if (i > 0) SizedBox(width: Shape.s(3)),
                          Expanded(
                            child: _SpringCurveTile(
                              key: ValueKey(
                                'ease-spring-${springPresets[i].$1.toLowerCase()}',
                              ),
                              tip: springPresets[i].$1,
                              bounce: springPresets[i].$2,
                              speed: springPresets[i].$3,
                              onTap: () {
                                final made = springToElastic(
                                  bounce: springPresets[i].$2,
                                  speed: springPresets[i].$3,
                                );
                                widget.onChanged(
                                  heard(turned ? easeTurn(made) : made),
                                );
                              },
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Visual spring-curve thumbnail tile (no text label) so the user picks bounce shape by eye.
class _SpringCurveTile extends StatelessWidget {
  const _SpringCurveTile({
    super.key,
    required this.tip,
    required this.bounce,
    required this.speed,
    required this.onTap,
  });

  final String tip;
  final double bounce;
  final double speed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    tip: tip,
    onTap: onTap,
    builder: (_, hot) => AnimatedContainer(
      duration: Motion.effectsDur,
      height: Shape.z(24),
      padding: EdgeInsets.all(Shape.s(3)),
      decoration: BoxDecoration(
        color: hot ? WindowTokens.raised : WindowTokens.well,
        borderRadius: Shape.round(4),
        border: Border.all(
          color: hot ? WindowTokens.accent : Grey.g20,
          width: 0.5,
        ),
      ),
      child: CustomPaint(
        painter: _SpringPreviewPainter(
          bounce: bounce,
          speed: speed,
          color: hot ? WindowTokens.accent : Grey.g76,
        ),
      ),
    ),
  );
}

class _SpringPreviewPainter extends CustomPainter {
  const _SpringPreviewPainter({
    required this.bounce,
    required this.speed,
    required this.color,
  });

  final double bounce;
  final double speed;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;
    // Target baseline at y = 1.0 (leaving headroom above for spring overshoot).
    final baseY = size.height * 0.40;
    final floorY = size.height * 0.88;
    final spanY = floorY - baseY;
    canvas.drawLine(
      Offset(0, baseY),
      Offset(size.width, baseY),
      Paint()
        ..color = Grey.g26
        ..strokeWidth = 0.75,
    );
    final path = Path();
    const steps = 28;
    final damping = 2.0 + (1.0 - bounce) * 6.5;
    final omega = (4.0 + speed * 7.0);
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final env = math.exp(-damping * t);
      final v = 1.0 - env * math.cos(omega * t);
      final x = t * size.width;
      final y = (floorY - v * spanY).clamp(0.5, size.height - 0.5);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.35
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_SpringPreviewPainter old) =>
      old.bounce != bounce || old.speed != speed || old.color != color;
}
