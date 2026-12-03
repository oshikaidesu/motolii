// Visual stagger delay distribution editor bound directly to `v_stagger`, `v_stagger_from`, and `v_copies`.
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/widgets/two_finger_gestures.dart' show pressingDevices;

/// Origins matching `doc_delay` in `engine/document/evaluate/relations.cpp`.
const staggerOrigins = <String>['start', 'centre', 'end', 'edges'];
const _originTips = <String>[
  'From Start',
  'From Centre',
  'From End',
  'From Edges',
];

/// Normalized per-item delay `[0..1]` matching the engine's `doc_delay` formula.
List<double> staggerFractions(int count, String from) {
  if (count < 2) return const [0.0];
  return [
    for (var i = 0; i < count; i++)
      () {
        final along = i / (count - 1);
        final centre = (along - 0.5).abs() * 2.0;
        return switch (from) {
          'centre' => centre,
          'end' => 1.0 - along,
          'edges' => 1.0 - centre,
          _ => along,
        };
      }(),
  ];
}

/// Interactive visual stagger editor shown in [ParameterGrid] when a card exposes `stagger`.
/// Uses distribution shapes and direct drag instead of text menus so timing reads at a glance.
class StaggerView extends StatefulWidget {
  const StaggerView({
    super.key,
    required this.staggerParam,
    this.hasFrom = true,
    this.hasCopies = false,
  });

  final Parameter staggerParam;
  final bool hasFrom;
  final bool hasCopies;

  @override
  State<StaggerView> createState() => _StaggerViewState();
}

class _StaggerViewState extends State<StaggerView> {
  ValueListenable<int>? _staggerWatch;
  ValueListenable<int>? _copiesWatch;
  double _dragStartVal = 0.0;

  void _retold() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final doc = InspectorScope.of(context).doc;
    final sw = doc.watch('v_stagger');
    if (sw != _staggerWatch) {
      _staggerWatch?.removeListener(_retold);
      _staggerWatch = sw..addListener(_retold);
    }
    final cw = widget.hasCopies ? doc.watch('v_copies') : null;
    if (cw != _copiesWatch) {
      _copiesWatch?.removeListener(_retold);
      _copiesWatch = cw?..addListener(_retold);
    }
  }

  @override
  void dispose() {
    _staggerWatch?.removeListener(_retold);
    _copiesWatch?.removeListener(_retold);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final stagger = (doc.get('v_stagger') ?? widget.staggerParam.def).clamp(
      0.0,
      widget.staggerParam.max ?? 10.0,
    );
    final rawFrom = (doc.strings['v_stagger_from'] ?? 'start').toLowerCase();
    final originIdx = staggerOrigins.indexOf(rawFrom);
    final from = originIdx >= 0 ? staggerOrigins[originIdx] : 'start';
    final rawCopies = widget.hasCopies
        ? (doc.get('v_copies') ?? 8.0).round()
        : 8;
    final count = rawCopies.clamp(4, 16);
    final fractions = staggerFractions(count, from);
    final maxStagger = widget.staggerParam.max ?? 2.0;

    return Container(
      key: const ValueKey('inspector-stagger-view'),
      padding: EdgeInsets.all(Shape.s(6)),
      decoration: BoxDecoration(
        color: Grey.g13,
        borderRadius: Shape.round(6),
        border: Border.all(color: Grey.g20, width: 0.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Drag horizontally across the distribution bars to scrub stagger delay directly.
          MouseRegion(
            cursor: SystemMouseCursors.resizeLeftRight,
            child: GestureDetector(
              supportedDevices: pressingDevices,
              behavior: HitTestBehavior.opaque,
              onHorizontalDragStart: (_) {
                _dragStartVal = stagger;
                doc.beginGesture();
              },
              onHorizontalDragUpdate: (d) {
                final scale = math.max(0.005, maxStagger / 160.0);
                final next = widget.staggerParam.typed(
                  (_dragStartVal + d.delta.dx * scale).clamp(0.0, maxStagger),
                );
                _dragStartVal = next;
                doc.set('v_stagger', next);
              },
              onHorizontalDragEnd: (_) => doc.endGesture(),
              onHorizontalDragCancel: () => doc.endGesture(),
              child: SizedBox(
                height: Shape.z(44),
                child: CustomPaint(
                  painter: _StaggerBarsPainter(
                    fractions: fractions,
                    active: stagger > 1e-4,
                    spread: maxStagger > 0
                        ? (stagger / maxStagger).clamp(0.0, 1.0)
                        : 0.0,
                  ),
                ),
              ),
            ),
          ),
          if (widget.hasFrom) ...[
            SizedBox(height: Shape.s(5)),
            Row(
              key: const ValueKey('inspector-stagger-origin'),
              children: [
                for (var i = 0; i < staggerOrigins.length; i++) ...[
                  if (i > 0) SizedBox(width: Shape.s(3)),
                  Expanded(
                    child: _OriginShapeButton(
                      key: ValueKey('stagger-origin-${staggerOrigins[i]}'),
                      origin: staggerOrigins[i],
                      tip: _originTips[i],
                      selected: (originIdx >= 0 ? originIdx : 0) == i,
                      onTap: () {
                        doc.str('v_stagger_from', staggerOrigins[i]);
                        if (mounted) setState(() {});
                      },
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Pure visual icon button showing the 5-bar stagger silhouette (Start / Centre / End / Edges).
class _OriginShapeButton extends StatelessWidget {
  const _OriginShapeButton({
    super.key,
    required this.origin,
    required this.tip,
    required this.selected,
    required this.onTap,
  });

  final String origin;
  final String tip;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    tip: tip,
    onTap: onTap,
    builder: (_, hot) => AnimatedContainer(
      duration: Motion.effectsDur,
      height: Shape.z(20),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: selected
            ? Grey.g91
            : (hot ? WindowTokens.raised : WindowTokens.well),
        borderRadius: Shape.round(4),
      ),
      child: CustomPaint(
        size: Size(Shape.z(22), Shape.z(12)),
        painter: _OriginGlyphPainter(
          fractions: staggerFractions(5, origin),
          color: selected ? Grey.g07 : (hot ? Grey.g95 : Grey.g63),
        ),
      ),
    ),
  );
}

class _OriginGlyphPainter extends CustomPainter {
  const _OriginGlyphPainter({required this.fractions, required this.color});

  final List<double> fractions;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final n = fractions.length;
    if (n == 0) return;
    final gap = 1.5;
    final barW = (size.width - gap * (n - 1)) / n;
    final paint = Paint()..color = color;
    for (var i = 0; i < n; i++) {
      final h = math.max(2.0, (0.22 + 0.78 * fractions[i]) * size.height);
      final x = i * (barW + gap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, size.height - h, barW, h),
          const Radius.circular(1),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_OriginGlyphPainter old) =>
      old.color != color || old.fractions != fractions;
}

class _StaggerBarsPainter extends CustomPainter {
  const _StaggerBarsPainter({
    required this.fractions,
    required this.active,
    required this.spread,
  });

  final List<double> fractions;
  final bool active;
  final double spread;

  @override
  void paint(Canvas canvas, Size size) {
    final n = fractions.length;
    if (n == 0 || size.width <= 0 || size.height <= 0) return;
    final gap = n > 10 ? 1.5 : 2.5;
    final rowH = math.max(2.0, (size.height - gap * (n - 1)) / n);
    final barW = math.max(12.0, size.width * (active ? 0.34 : 0.45));
    final travel = math.max(
      0.0,
      (size.width - barW) * (active ? (0.35 + 0.65 * spread) : 0.0),
    );
    final trackPaint = Paint()..color = Grey.g15;
    final barPaint = Paint()..color = active ? WindowTokens.accent : Grey.g44;
    final r = Radius.circular(math.min(2.0, rowH * 0.45));

    for (var i = 0; i < n; i++) {
      final y = i * (rowH + gap);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(0, y, size.width, rowH), r),
        trackPaint,
      );
      final x = fractions[i] * travel;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(x, y, barW, rowH), r),
        barPaint,
      );
    }
  }

  @override
  bool shouldRepaint(_StaggerBarsPainter old) =>
      old.active != active ||
      old.spread != spread ||
      old.fractions.length != fractions.length ||
      !_sameList(old.fractions, fractions);

  static bool _sameList(List<double> a, List<double> b) {
    for (var i = 0; i < a.length; i++) {
      if ((a[i] - b[i]).abs() > 1e-4) return false;
    }
    return true;
  }
}
