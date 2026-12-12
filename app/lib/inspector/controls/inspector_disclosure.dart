// Shared collapsible disclosure row built on naked_ui's NakedDisclosure.
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedDisclosure;

import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/panel_style.dart' show PanelThemeScope;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/primitives/disclosure_triangle.dart';

/// Standard 24px collapsible fold row with a top hairline rule, optional
/// collapsed inline summary, and [DisclosureTriangle], delegated to [NakedDisclosure].
class InspectorFold extends StatelessWidget {
  const InspectorFold({
    super.key,
    this.triggerKey,
    required this.label,
    required this.open,
    required this.onChanged,
    required this.panel,
    this.summary,
    this.active = false,
  });

  final Key? triggerKey;
  final String label;
  final bool open;
  final ValueChanged<bool> onChanged;
  final Widget panel;

  /// Optional accent summary shown inline on the header while collapsed.
  final String? summary;

  /// True when any folded parameter is keyed or non-default (shows a quiet dot).
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = PanelThemeScope.of(context);
    final rule =
        theme.border?.withValues(alpha: 0.35) ?? const InspectorHairline().rule;
    return Padding(
      padding: EdgeInsets.only(top: Shape.s(4)),
      child: NakedDisclosure(
        expanded: open,
        onExpandedChanged: onChanged,
        enableFeedback: false,
        semanticLabel: label,
        animationStyle: const AnimationStyle(
          duration: Duration.zero,
          reverseDuration: Duration.zero,
        ),
        builder: (_, st, _) {
          final h = st.isHovered || st.isFocused;
          return Container(
            key: triggerKey,
            height: Shape.z(24),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: rule)),
            ),
            child: Row(
              children: [
                Text(
                  label,
                  style: TextStyles.label(
                    h || open
                        ? (theme.fg ?? Grey.g95)
                        : (theme.muted ?? Grey.g63),
                  ),
                ),
                if (!open && active) ...[
                  SizedBox(width: Shape.s(6)),
                  Container(
                    width: Shape.z(5),
                    height: Shape.z(5),
                    decoration: BoxDecoration(
                      color: Accent.fill,
                      shape: BoxShape.circle,
                    ),
                  ),
                ],
                if (!open && summary != null && summary!.isNotEmpty) ...[
                  SizedBox(width: Shape.s(8)),
                  Expanded(
                    child: Text(
                      summary!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.micro(Accent.fill),
                    ),
                  ),
                ] else
                  const Spacer(),
                DisclosureTriangle(open: open, hot: h || open),
              ],
            ),
          );
        },
        panel: SizedBox(width: double.infinity, child: panel),
      ),
    );
  }
}
