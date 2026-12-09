// The app's default forms: each control drawn the way the app has always drawn it.
import 'package:flutter/widgets.dart';

import 'package:naked_ui/naked_ui.dart';

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/forms/forms.dart';
import 'package:motolii/widgets/primitives/skin_frame.dart';
import 'package:motolii/widgets/primitives/switch_track.dart';

class OwnForms extends Forms {
  const OwnForms();

  /// A flat lime pill with dark text, or the skin's frame for it.
  @override
  Widget action(BuildContext context, ActionSpec a) {
    final enabled = a.onPressed != null;
    return Pressable(
      onTap: a.onPressed,
      cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
      builder: (_, h) => Opacity(
        opacity: enabled ? 1.0 : 0.45,
        child: SkinFrame(
          'render',
          hover: enabled && h,
          usual: BoxDecoration(
            color: !enabled
                ? Grey.g26
                : (h ? WindowTokens.accentHot : WindowTokens.accent),
            borderRadius: Shape.round(13),
          ),
          child: Container(
            height: Shape.z(26),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(14)),
            alignment: Alignment.center,
            child: Text(
              a.label,
              style: TextStyles.name(enabled ? WindowTokens.onAccent : Grey.g63)
                  .copyWith(fontWeight: FontWeight.w800),
            ),
          ),
        ),
      ),
    );
  }

  /// The word On or Off next to a switch, so the state is never shown by colour alone.
  /// The word and the switch are one control
  @override
  Widget onOff(BuildContext context, SwitchSpec s) => NakedToggle(
    value: s.on,
    asSwitch: true,
    enabled: s.enabled,
    enableFeedback: false,
    mouseCursor: s.enabled ? SystemMouseCursors.click : MouseCursor.defer,
    onChanged: s.onChanged,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: Shape.z(20),
          child: Text(
            s.on ? 'On' : 'Off',
            textAlign: TextAlign.right,
            style: TextStyles.label(s.enabled && s.on ? Grey.g95 : Grey.g56),
          ),
        ),
        SizedBox(width: Shape.s(8)),
        Opacity(
          opacity: s.enabled ? 1 : .5,
          child: PopSwitch(on: s.on),
        ),
      ],
    ),
  );

  /// A flat card, or the skin's frame for it.
  @override
  Widget card(BuildContext context, CardSpec c) => SkinFrame(
    'card',
    usual: BoxDecoration(color: InspectorSkin.card),
    child: c.own,
  );
}
