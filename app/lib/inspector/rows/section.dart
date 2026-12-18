// A card of the inspector: a heading and its rows.
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedDisclosure;

import 'package:motolii/inspector/inspector_badges.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/panel_style.dart';
import 'package:motolii/skin/theme.dart' show ColorTheme;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart';
import 'package:motolii/widgets/forms/forms.dart';

/// A card: a heading and its rows. Clicking the heading folds the card.
/// Alt-click folds or opens every card of the document at once, like Option-click on a disclosure triangle in Finder's list view.
class Section extends StatefulWidget {
  const Section({
    super.key,
    required this.title,
    required this.children,
    this.trailing,
    this.trailingBuilder,
    required this.tone,
    this.surface,
    this.leading,
    this.bypassed = false,
    this.defaultFolded = false,
    this.collapsedSummary,
  });

  /// The heading text. It also names the card's fold flag in the document.
  final String title;

  /// The rows shown while the card is open.
  final List<Widget> children;

  /// A static widget placed at the right end of the heading.
  final Widget? trailing;

  /// Hover-aware builder for the heading's trailing controls.
  final Widget? Function(bool cardHovered)? trailingBuilder;

  /// The colour of the card's badge.
  final Color tone;

  /// Optional VST-style custom faceplate styling declared by a `.ui.js` card.
  final PanelStyle? surface;

  /// Optional leading visual (e.g. an 18x18 hover-playing effect thumbnail)
  /// shown in place of the generic layer badge dot.
  final Widget Function(bool hover)? leading;

  /// When true (effect bypassed via eye toggle), dims title and body for instant 0.1s clarity.
  final bool bypassed;

  /// Default fold state when the user has not explicitly toggled `fold.<title>`.
  final bool defaultFolded;

  /// Quiet inline summary shown beside the title while the card is folded.
  final Widget? collapsedSummary;

  @override
  State<Section> createState() => _SectionState();
}

class _SectionState extends State<Section> {
  bool _cardHovered = false;

  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    final title = widget.title;
    final bypassed = widget.bypassed;
    final open = !(doc.flags['fold.$title'] ?? widget.defaultFolded);
    void toggle() {
      if (!HardwareKeyboard.instance.isAltPressed) {
        return doc.flag('fold.$title', open);
      }
      for (final c in doc.cards) {
        doc.flag('fold.${c.name}', open);
      }
      doc.flag('fold.$title', open);
    }

    final surf = ColorTheme.customCardSkins.value ? widget.surface : null;
    final customFg = surf != null ? resolvePanelColor(surf.fg) : null;
    final customAccent = surf != null ? resolvePanelColor(surf.accent) : null;
    final badgeTone = customAccent ?? widget.tone;
    final useMono = surf?.mono ?? false;
    final trailingWidget =
        widget.trailingBuilder?.call(_cardHovered) ?? widget.trailing;

    Widget headRow(bool h) => SizedBox(
      height: InspectorSkin.titleH,
      child: Row(
        children: [
          // The mark is centred in its box and the gap after it equals the card's inset, so it has equal space on both sides.
          DisclosureTriangle(open: open, hot: h),
          SizedBox(width: InspectorSkin.inset),
          Opacity(
            opacity: bypassed ? 0.4 : 1.0,
            child: widget.leading != null
                ? widget.leading!(h)
                : cardBadge(title, badgeTone),
          ),
          SizedBox(width: Shape.s(6)),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style:
                        TextStyles.title(
                          bypassed
                              ? Grey.g56
                              : (customFg ?? (h ? Grey.g100 : Grey.g95)),
                        ).copyWith(
                          fontSize: TextStyles.px(surf?.fontSize ?? 12),
                          letterSpacing: surf?.letterSpacing ?? 0,
                          fontWeight: FontWeight.w700,
                          fontFamily: useMono ? TextStyles.mono : null,
                        ),
                  ),
                ),
                if (!open && widget.collapsedSummary != null) ...[
                  SizedBox(width: Shape.s(8)),
                  Flexible(child: widget.collapsedSummary!),
                ],
              ],
            ),
          ),
          ?trailingWidget,
        ],
      ),
    );
    final body = open ? widget.children : const <Widget>[];
    final pad =
        surf?.resolvePadding() ??
        EdgeInsets.symmetric(
          horizontal: InspectorSkin.inset,
          vertical: InspectorSkin.insetY,
        );
    final content = Padding(
      padding: pad,
      child: NakedDisclosure(
        expanded: open,
        onExpandedChanged: (_) => toggle(),
        enableFeedback: false,
        semanticLabel: title,
        animationStyle: AnimationStyle(
          curve: Motion.spatialCurve,
          duration: Motion.spatialDur,
          reverseDuration: Motion.spatialFastDur,
        ),
        builder: (_, st, _) => headRow(st.isHovered || st.isFocused).withHints(
          const [ActionHint.lmb('toggle'), ActionHint.alt('foldall')],
        ),
        panel: Opacity(
          opacity: bypassed ? 0.42 : 1.0,
          child: SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(height: InspectorSkin.titleGap),
                ...widget.children,
              ],
            ),
          ),
        ),
      ),
    );
    final Widget card;
    if (surf != null) {
      final inherited = const PanelThemeData().mergeStyle(surf);
      final bottomMargin = surf.shadow != null
          ? (InspectorSkin.gap + surf.shadow!.y.abs() + surf.shadow!.blur * 0.4)
          : InspectorSkin.gap;
      card = Padding(
        padding: EdgeInsets.only(bottom: bottomMargin),
        child: Container(
          decoration: surf.toDecoration(
            fallbackBg: InspectorSkin.card,
            fallbackBorder: Grey.g26,
            fallbackRadius: 8.0,
          ),
          child: PanelThemeScope(data: inherited, child: content),
        ),
      );
    } else {
      card = Padding(
        padding: EdgeInsets.only(bottom: InspectorSkin.gap),
        child: Forms.worn.card(
          context,
          CardSpec(
            title: title,
            tone: widget.tone,
            open: open,
            onToggle: toggle,
            trailing: trailingWidget,
            body: body,
            own: content,
          ),
        ),
      );
    }
    return MouseRegion(
      onEnter: (_) => setState(() => _cardHovered = true),
      onExit: (_) => setState(() => _cardHovered = false),
      child: card,
    );
  }
}
