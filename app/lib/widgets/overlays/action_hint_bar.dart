// Blender-style quiet bottom status/hint strip: paints language-independent mouse/key glyphs + localized short verbs.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart';

/// Single-row bottom strip anchored at the bottom of the workspace window.
/// Shows contextual gestures for the widget under the pointer (native Flutter or Vism),
/// falling back to the workspace baseline when idle.
class ActionHintBar extends StatelessWidget {
  const ActionHintBar({super.key, this.controller, this.trailing});

  final ActionHintsController? controller;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final ctrl = controller ?? ActionHintsController.instance;
    return ListenableBuilder(
      listenable: ctrl,
      builder: (context, _) {
        final pane = ctrl.currentPane;
        final hints = ctrl.current;
        final lang = ctrl.language.value;
        final paneSummary = pane?.resolve(lang) ?? '';
        final showSummary = !ctrl.hasHoverOverride && paneSummary.isNotEmpty;
        return Container(
          key: const ValueKey('ws-action-hint-bar'),
          height: WindowTokens.statusBar,
          padding: EdgeInsets.symmetric(horizontal: Shape.s(10)),
          decoration: BoxDecoration(
            color: WindowTokens.body,
            border: Border(top: BorderSide(color: WindowTokens.line)),
          ),
          child: Row(
            children: [
              Expanded(
                child: ClipRect(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    physics: const NeverScrollableScrollPhysics(),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (pane != null) ...[
                          Text(
                            pane.title,
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyles.micro(Grey.g91)
                                .copyWith(fontWeight: FontWeight.w600),
                          ),
                          if (showSummary) ...[
                            SizedBox(width: Shape.s(5)),
                            Text(
                              '·',
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyles.micro(Grey.g44),
                            ),
                            SizedBox(width: Shape.s(5)),
                            Text(
                              paneSummary,
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyles.micro(Grey.g63),
                            ),
                          ],
                          if (hints.isNotEmpty) ...[
                            SizedBox(width: Shape.s(10)),
                            Container(
                              width: 1,
                              height: Shape.z(10),
                              color: WindowTokens.line,
                            ),
                            SizedBox(width: Shape.s(10)),
                          ],
                        ],
                        for (var i = 0; i < hints.length; i++) ...[
                          if (i > 0) SizedBox(width: Shape.s(12)),
                          _HintChip(hint: hints[i], lang: lang),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              if (trailing != null) ...[SizedBox(width: Shape.s(8)), trailing!],
            ],
          ),
        );
      },
    );
  }
}

class _HintChip extends StatelessWidget {
  const _HintChip({required this.hint, required this.lang});

  final ActionHint hint;
  final String lang;

  @override
  Widget build(BuildContext context) {
    final label = hint.resolve(lang);
    if (label.isEmpty && hint.input == HintInput.none) {
      return const SizedBox.shrink();
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hint.input != HintInput.none) ...[
          _InputGlyph(input: hint.input, customKey: hint.customKey),
          if (label.isNotEmpty) SizedBox(width: Shape.s(4)),
        ],
        if (label.isNotEmpty)
          Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyles.micro(Grey.g63),
          ),
      ],
    );
  }
}

class _InputGlyph extends StatelessWidget {
  const _InputGlyph({required this.input, required this.customKey});

  final HintInput input;
  final String customKey;

  @override
  Widget build(BuildContext context) {
    final isMouse = switch (input) {
      HintInput.lmb ||
      HintInput.dblClick ||
      HintInput.rmb ||
      HintInput.mmb ||
      HintInput.drag ||
      HintInput.scroll => true,
      _ => false,
    };
    if (isMouse) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: Shape.z(10),
            height: Shape.z(13),
            child: CustomPaint(
              painter: _MouseGlyphPainter(
                input: input,
                strokeColor: Grey.g56,
                fillColor: Grey.g91,
              ),
            ),
          ),
          if (input == HintInput.dblClick) ...[
            SizedBox(width: Shape.s(2)),
            Text(
              '×2',
              style: TextStyles.micro(Grey.g91).copyWith(
                fontSize: TextStyles.px(9.5),
                fontWeight: FontWeight.w600,
              ),
            ),
          ] else if (input == HintInput.drag) ...[
            SizedBox(width: Shape.s(2)),
            SizedBox(
              width: Shape.z(9),
              height: Shape.z(9),
              child: CustomPaint(painter: _DragArrowPainter(color: Grey.g91)),
            ),
          ],
        ],
      );
    }
    final cap = input.keycapText(customKey);
    if (cap.isEmpty) return const SizedBox.shrink();
    return Container(
      height: Shape.z(15),
      constraints: BoxConstraints(minWidth: Shape.z(16)),
      padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(3),
        border: Border.all(color: Grey.g26),
      ),
      child: Text(
        cap,
        maxLines: 1,
        softWrap: false,
        style: TextStyles.micro(Grey.g91).copyWith(
          fontSize: TextStyles.px(9.5),
          fontWeight: FontWeight.w600,
          height: 1.0,
        ),
      ),
    );
  }
}

/// Crisp 1-stroke mouse icon highlighting left/right/middle button or scroll wheel.
class _MouseGlyphPainter extends CustomPainter {
  const _MouseGlyphPainter({
    required this.input,
    required this.strokeColor,
    required this.fillColor,
  });

  final HintInput input;
  final Color strokeColor;
  final Color fillColor;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final bodyRect = Rect.fromLTWH(0.6, 0.6, w - 1.2, h - 1.2);
    final radius = Radius.circular(w * 0.44);
    final bodyRRect = RRect.fromRectAndRadius(bodyRect, radius);
    final midY = h * 0.46;
    final midX = w * 0.5;

    canvas.save();
    canvas.clipRRect(bodyRRect);
    final fill = Paint()..color = fillColor;
    if (input == HintInput.lmb ||
        input == HintInput.dblClick ||
        input == HintInput.drag) {
      canvas.drawRect(Rect.fromLTWH(0, 0, midX, midY), fill);
    } else if (input == HintInput.rmb) {
      canvas.drawRect(Rect.fromLTWH(midX, 0, w - midX, midY), fill);
    }
    canvas.restore();

    final stroke = Paint()
      ..color = strokeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    canvas.drawRRect(bodyRRect, stroke);
    canvas.drawLine(
      Offset(bodyRect.left, midY),
      Offset(bodyRect.right, midY),
      stroke,
    );
    canvas.drawLine(Offset(midX, bodyRect.top), Offset(midX, midY), stroke);

    if (input == HintInput.mmb || input == HintInput.scroll) {
      final wheelRect = RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: Offset(midX, h * 0.28),
          width: w * 0.24,
          height: h * 0.26,
        ),
        const Radius.circular(1.5),
      );
      canvas.drawRRect(wheelRect, Paint()..color = fillColor);
    }
  }

  @override
  bool shouldRepaint(_MouseGlyphPainter old) =>
      old.input != input ||
      old.strokeColor != strokeColor ||
      old.fillColor != fillColor;
}

/// Minimal horizontal drag indicator arrows beside the mouse glyph.
class _DragArrowPainter extends CustomPainter {
  const _DragArrowPainter({required this.color});
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.1
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final cy = size.height * 0.5;
    final w = size.width;
    canvas.drawLine(Offset(1.0, cy), Offset(w - 1.0, cy), p);
    final leftHead = Path()
      ..moveTo(3.2, cy - 2.2)
      ..lineTo(1.0, cy)
      ..lineTo(3.2, cy + 2.2);
    final rightHead = Path()
      ..moveTo(w - 3.2, cy - 2.2)
      ..lineTo(w - 1.0, cy)
      ..lineTo(w - 3.2, cy + 2.2);
    canvas.drawPath(leftHead, p);
    canvas.drawPath(rightHead, p);
  }

  @override
  bool shouldRepaint(_DragArrowPainter old) => old.color != color;
}
