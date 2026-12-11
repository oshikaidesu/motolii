// A dialog over the window, and the pieces that fill it: a dimmed scrim that closes the dialog when it is pressed, a card in the middle
// with a title, a labelled group of chips, and a labelled dropdown. The size box and the render box are made of these.
import 'dart:ui' show SemanticsRole;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart' show NakedDialog;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/host_platform.dart' show hostIsMacOS;
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart';
import 'package:motolii/widgets/gestures/ime_guard.dart'
    show ImeSafeDismissAction;
import 'package:motolii/widgets/primitives/list_select.dart';

/// A dialog card over a scrim. It closes itself the way a Mac or Windows dialog does: a press on the scrim, Esc and Cmd+. call [onClose],
/// and the keyboard focus goes back to where it was when it closes. Flutter's own Shortcuts and DismissIntent carry the keys.
/// A text field inside takes the focus itself; otherwise the card holds it, so Esc is heard either way.
class ModalCard extends StatefulWidget {
  const ModalCard({
    super.key,
    required this.title,
    required this.onClose,
    required this.children,
    this.cardKey,
    this.width = 380,
    this.headerTrailing,
    this.across = CrossAxisAlignment.start,
  });

  /// The heading of the card.
  final String title;

  /// What a press on the scrim, Esc and Cmd+. do.
  final VoidCallback onClose;

  /// What the card holds under its heading, and how it lines them up across the card.
  final List<Widget> children;
  final CrossAxisAlignment across;

  /// Logical width of the card (scaled by Shape; clamped to viewport with padding).
  final double width;

  /// Optional trailing control placed beside the close button in the title row.
  final Widget? headerTrailing;

  /// The key of the card itself, for the tests to find it by.
  final Key? cardKey;

  /// True while any [ModalCard] or registered full-window modal overlay is open.
  static bool get isAnyOpen => _ModalCardState.isAnyOpen;

  /// Registers a non-[ModalCard] modal overlay (e.g. Settings, feedback mode) so global shortcuts stay blocked.
  static void pushModal() => _ModalCardState._openCount++;

  /// Releases a modal registration added with [pushModal].
  static void popModal() => _ModalCardState._openCount =
      (_ModalCardState._openCount - 1).clamp(0, 1000);

  @override
  State<ModalCard> createState() => _ModalCardState();
}

class _ModalCardState extends State<ModalCard> {
  final _scope = FocusScopeNode(debugLabel: 'dialog');
  // The widget that had the keyboard focus before the dialog opened, given it back on close.
  final _was = FocusManager.instance.primaryFocus;

  static int _openCount = 0;

  static bool get isAnyOpen => _openCount > 0;

  @override
  void initState() {
    super.initState();
    _openCount++;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_inside(FocusManager.instance.primaryFocus)) {
        _scope.requestFocus();
      }
    });
  }

  bool _inside(FocusNode? n) {
    for (var p = n; p != null; p = p.parent) {
      if (p == _scope) return true;
    }
    return false;
  }

  @override
  void dispose() {
    _openCount = (_openCount - 1).clamp(0, 1000);
    _scope.dispose();
    final was = _was;
    if (was != null && was.context != null && was.canRequestFocus) {
      was.requestFocus();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Shortcuts(
    shortcuts: {
      const SingleActivator(LogicalKeyboardKey.escape): const DismissIntent(),
      SingleActivator(
        LogicalKeyboardKey.period,
        meta: hostIsMacOS,
        control: !hostIsMacOS,
      ): const DismissIntent(),
    },
    child: Actions(
      actions: {DismissIntent: ImeSafeDismissAction(widget.onClose)},
      child: FocusScope(
        node: _scope,
        autofocus: true,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onClose,
                child: ColoredBox(color: Grey.g00.withValues(alpha: 0.53)),
              ),
            ),
            Center(
              child: Padding(
                padding: EdgeInsets.all(Shape.s(20)),
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: Shape.z(widget.width)),
                  child: NakedDialog(
                    semanticsRole: SemanticsRole.dialog,
                    semanticLabel: widget.title,
                    child: Container(
                      key: widget.cardKey,
                      width: double.infinity,
                      padding: EdgeInsets.all(Shape.s(18)),
                      decoration: BoxDecoration(
                        color: WindowTokens.card,
                        borderRadius: Shape.round(WindowTokens.modalRadius),
                        border: Border.all(
                          color: WindowTokens.hairline,
                          width: 0.5,
                        ),
                        boxShadow: WindowTokens.lift,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: widget.across,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  widget.title,
                                  style: TextStyles.title(Grey.g95).bold,
                                ),
                              ),
                              if (widget.headerTrailing case final extra?) ...[
                                extra,
                                SizedBox(width: Shape.s(10)),
                              ],
                              Pressable(
                                tip: 'Close',
                                tactile: true,
                                onTap: widget.onClose,
                                builder: (ctx, hot) => AnimatedContainer(
                                  duration: Motion.durOf(
                                    ctx,
                                    Motion.effectsFastDur,
                                  ),
                                  curve: Motion.curveOf(
                                    ctx,
                                    Motion.effectsFastCurve,
                                  ),
                                  width: Shape.z(24),
                                  height: Shape.z(24),
                                  alignment: Alignment.center,
                                  decoration: BoxDecoration(
                                    color: hot ? WindowTokens.raised : null,
                                    borderRadius: Shape.round(
                                      WindowTokens.pillRadius,
                                    ),
                                  ),
                                  child: Glyph(
                                    AppGlyphs.close,
                                    size: Shape.z(13),
                                    color: hot ? Grey.g95 : Grey.g56,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          SizedBox(height: Shape.s(14)),
                          Flexible(
                            child: SingleChildScrollView(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: widget.across,
                                children: widget.children,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// A small heading over a row of chips that wraps.
class ChipGroup extends StatelessWidget {
  const ChipGroup(this.label, this.chips, {super.key});
  final String label;
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: TextStyles.label(Grey.g56)),
      SizedBox(height: Shape.s(6)),
      Wrap(spacing: Shape.s(6), runSpacing: Shape.s(6), children: chips),
    ],
  );
}

/// A label beside a dropdown (an HTML `<select>`): a long list of choices that a short list would show as chips.
///
/// The list and its keys are [ListSelect]'s, as [Chooser]'s are. Each option is a `(value, label)`; [value] is the chosen one.
class MenuRow<T> extends StatelessWidget {
  const MenuRow({
    super.key,
    required this.label,
    required this.value,
    required this.options,
    required this.onChanged,
    this.menuKey,
  });
  final String label;
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T>? onChanged;
  final Key? menuKey;

  String get _shown =>
      options.where((o) => o.$1 == value).map((o) => o.$2).firstOrNull ??
      options.firstOrNull?.$2 ??
      '';

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Text(label, style: TextStyles.label(Grey.g56)),
      SizedBox(width: Shape.s(12)),
      SizedBox(
        width: Shape.z(130),
        child: ListSelect<T>(
          value: value,
          options: options,
          onChanged: (v) => onChanged?.call(v),
          itemHeight: Shape.z(24),
          minWidth: Shape.z(130),
          builder: (_, st, _) => Container(
            key: menuKey,
            height: Shape.z(26),
            padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
            decoration: BoxDecoration(
              color: st.isHovered || st.isOpen ? Grey.g10 : WindowTokens.well,
              borderRadius: Shape.round(6),
              border: Border.all(
                color: st.isOpen ? Grey.g63 : WindowTokens.line,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _shown,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.name(Grey.g91),
                  ),
                ),
                DisclosureTriangle(open: true, hot: st.isOpen),
              ],
            ),
          ),
        ),
      ),
    ],
  );
}
