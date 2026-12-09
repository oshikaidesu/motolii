// Temporary/AI code card badge (`AI` / `TEMP`) and inline Save-to-Shelf promotion form for ValuesCard.
import 'package:flutter/widgets.dart';

import 'package:motolii/inspector/card_actions.dart' show CardTemporary;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/painting/media.dart' show glyph;
import 'package:motolii/widgets/gestures/text_gestures.dart' show TypedField;

/// Compact `AI` / `TEMP` status badge and Save-to-Shelf trigger shown in a temporary card's header.
class AgentCodeHeaderControls extends StatelessWidget {
  const AgentCodeHeaderControls({
    super.key,
    required this.cardName,
    required this.temp,
    required this.saving,
    required this.onToggleSave,
  });

  final String cardName;
  final CardTemporary temp;
  final bool saving;
  final VoidCallback onToggleSave;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        padding: EdgeInsets.symmetric(
          horizontal: Shape.s(4),
          vertical: Shape.s(1),
        ),
        margin: EdgeInsets.only(right: Shape.s(4)),
        decoration: BoxDecoration(
          color: temp.isAgent ? WindowTokens.well : Grey.g20,
          borderRadius: Shape.round(3),
          border: Border.all(
            color: temp.isAgent ? WindowTokens.accent : Grey.g38,
          ),
        ),
        child: Text(
          temp.isAgent ? 'AI' : 'TEMP',
          style: TextStyles.micro(
            temp.isAgent ? WindowTokens.accent : Grey.g76,
          ).copyWith(fontSize: TextStyles.px(8), fontWeight: FontWeight.w700),
        ),
      ),
      Pressable(
        key: ValueKey('card-save-shelf:$cardName'),
        tip: 'Save to Shelf',
        onTap: onToggleSave,
        builder: (_, h) => Padding(
          padding: EdgeInsets.only(right: Shape.s(6)),
          child: glyph(
            Shape.z(12),
            (c, s) => _drawSaveDisk(
              c,
              s,
              saving || h ? WindowTokens.accent : Grey.g76,
            ),
            h,
          ),
        ),
      ),
    ],
  );
}

/// Inline shelf-promotion form shown at the top of a temporary card while saving to a shelf.
class AgentCodeSaveForm extends StatefulWidget {
  const AgentCodeSaveForm({
    super.key,
    required this.temp,
    required this.onDismiss,
  });

  final CardTemporary temp;
  final VoidCallback onDismiss;

  @override
  State<AgentCodeSaveForm> createState() => _AgentCodeSaveFormState();
}

class _AgentCodeSaveFormState extends State<AgentCodeSaveForm> {
  String _saveError = '';

  @override
  Widget build(BuildContext context) {
    final temp = widget.temp;
    return Padding(
      padding: EdgeInsets.only(bottom: Shape.s(6)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                'Save to ${temp.shelfLabel}',
                style: TextStyles.micro(Grey.g63),
              ),
              const Spacer(),
              Pressable(
                onTap: widget.onDismiss,
                builder: (_, h) => Text(
                  'Cancel',
                  style: TextStyles.micro(h ? Grey.g95 : Grey.g56),
                ),
              ),
            ],
          ),
          SizedBox(height: Shape.s(3)),
          Container(
            height: Shape.z(22),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
            alignment: Alignment.centerLeft,
            decoration: BoxDecoration(
              color: Grey.g13,
              borderRadius: Shape.round(4),
              border: Border.all(color: WindowTokens.accent),
            ),
            child: TypedField(
              text: temp.suggestedName,
              take: true,
              escapes: true,
              style: TextStyles.label(Grey.g95),
              cursor: WindowTokens.accent,
              selection: WindowTokens.accent.withValues(alpha: 0.3),
              onDone: (entered) {
                if (entered == null) {
                  widget.onDismiss();
                  return;
                }
                final why = temp.saveToShelf(entered);
                if (!mounted) return;
                if (why.isEmpty) {
                  widget.onDismiss();
                } else {
                  setState(() => _saveError = why);
                }
              },
            ),
          ),
          if (_saveError.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: Shape.s(2)),
              child: Text(_saveError, style: TextStyles.micro(Role.error)),
            ),
        ],
      ),
    );
  }
}

/// Draws a compact 12x12 save-disk icon for promoting a temporary card to the shelf.
void _drawSaveDisk(Canvas c, Size s, Color color) {
  final p = Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.2
    ..strokeJoin = StrokeJoin.round;
  final w = s.width, h = s.height;
  final body = Path()
    ..moveTo(w * .14, h * .14)
    ..lineTo(w * .72, h * .14)
    ..lineTo(w * .86, h * .28)
    ..lineTo(w * .86, h * .86)
    ..lineTo(w * .14, h * .86)
    ..close();
  c.drawPath(body, p);
  c.drawRect(Rect.fromLTWH(w * .3, h * .14, w * .34, h * .26), p);
  c.drawRect(Rect.fromLTWH(w * .26, h * .56, w * .48, h * .3), p);
}
