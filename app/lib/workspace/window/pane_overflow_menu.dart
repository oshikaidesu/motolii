// Motolii-native floating overflow menu for narrow pane tab strips:
// renders each pane's glyph, name, active dot, and live ActionHintBar summary in ContextMenuList chrome.
import 'dart:math' as math;

import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/gestures/gestures.dart' show Gestures;
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHintWidgetExt;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/workspace/state/window/pane.dart';

/// Controls a single floating [PaneOverflowMenuCard] anchored under a tab strip's overflow button.
class PaneOverflowMenuController {
  OverlayEntry? _entry;
  Object? _anchorTag;

  bool get isOpen => _entry != null;

  /// Toggles the overflow menu for [anchorTag]. Clicking the same trigger while open closes it.
  void toggle({
    required BuildContext anchorContext,
    required Object anchorTag,
    required List<Pane> tabs,
    required int selectedIndex,
    required ValueChanged<int> onSelect,
  }) {
    if (_entry != null && identical(_anchorTag, anchorTag)) {
      close();
      return;
    }
    close();
    if (tabs.isEmpty) return;
    final overlay = Overlay.maybeOf(anchorContext, rootOverlay: true);
    final box = anchorContext.findRenderObject() as RenderBox?;
    if (overlay == null || box == null || !box.hasSize) return;
    final overlayBox = overlay.context.findRenderObject() as RenderBox?;
    final screen = overlayBox?.size ?? MediaQuery.sizeOf(anchorContext);
    final topLeft = box.localToGlobal(Offset.zero, ancestor: overlayBox);
    final anchorRect = topLeft & box.size;

    _anchorTag = anchorTag;
    _entry = OverlayEntry(
      builder: (_) => _PaneOverflowMenuOverlay(
        anchorRect: anchorRect,
        screenSize: screen,
        tabs: tabs,
        selectedIndex: selectedIndex,
        onSelect: (index) {
          close();
          onSelect(index);
        },
        onDismiss: close,
      ),
    );
    overlay.insert(_entry!);
  }

  /// Closes the menu if open.
  void close() {
    _entry?.remove();
    _entry = null;
    _anchorTag = null;
  }
}

class _PaneOverflowMenuOverlay extends StatefulWidget {
  const _PaneOverflowMenuOverlay({
    required this.anchorRect,
    required this.screenSize,
    required this.tabs,
    required this.selectedIndex,
    required this.onSelect,
    required this.onDismiss,
  });

  final Rect anchorRect;
  final Size screenSize;
  final List<Pane> tabs;
  final int selectedIndex;
  final ValueChanged<int> onSelect;
  final VoidCallback onDismiss;

  @override
  State<_PaneOverflowMenuOverlay> createState() =>
      _PaneOverflowMenuOverlayState();
}

class _PaneOverflowMenuOverlayState extends State<_PaneOverflowMenuOverlay> {
  final _focus = FocusNode(debugLabel: 'pane-overflow-menu');
  int? _focused;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final menuWidth = Shape.z(180);
    final pad = Shape.s(6);
    final maxHeight = math.max(
      Shape.z(80),
      widget.screenSize.height - widget.anchorRect.bottom - Shape.s(12),
    );
    // Align menu's right edge with the overflow button, clamped inside the window.
    final rawLeft = widget.anchorRect.right - menuWidth;
    final left = rawLeft
        .clamp(pad, math.max(pad, widget.screenSize.width - menuWidth - pad))
        .toDouble();
    final top = (widget.anchorRect.bottom + Shape.s(4))
        .clamp(pad, math.max(pad, widget.screenSize.height - Shape.z(80) - pad))
        .toDouble();

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (_, e) {
        if (e is! KeyDownEvent) return KeyEventResult.ignored;
        if (e.logicalKey == LogicalKeyboardKey.escape) {
          widget.onDismiss();
          return KeyEventResult.handled;
        }
        if (e.logicalKey == LogicalKeyboardKey.arrowDown) {
          setState(
            () => _focused = _focused == null
                ? (widget.selectedIndex + 1) % widget.tabs.length
                : (_focused! + 1) % widget.tabs.length,
          );
          return KeyEventResult.handled;
        }
        if (e.logicalKey == LogicalKeyboardKey.arrowUp) {
          setState(
            () => _focused = _focused == null
                ? (widget.selectedIndex - 1 + widget.tabs.length) %
                      widget.tabs.length
                : (_focused! - 1 + widget.tabs.length) % widget.tabs.length,
          );
          return KeyEventResult.handled;
        }
        if (e.logicalKey == LogicalKeyboardKey.enter ||
            e.logicalKey == LogicalKeyboardKey.numpadEnter) {
          widget.onSelect(
            _focused ?? widget.selectedIndex.clamp(0, widget.tabs.length - 1),
          );
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Stack(
        children: [
          Positioned.fill(
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) => widget.onDismiss(),
              child: const SizedBox.expand(),
            ),
          ),
          Positioned(
            left: left,
            top: top,
            child: Listener(
              // Prevent pointer-down inside the card from hitting the dismiss scrim beneath.
              behavior: HitTestBehavior.opaque,
              onPointerDown: (_) {},
              child: MouseRegion(
                onHover: (_) {
                  if (_focused != null) setState(() => _focused = null);
                },
                child: PaneOverflowMenuCard(
                  tabs: widget.tabs,
                  selectedIndex: widget.selectedIndex,
                  focusedIndex: _focused,
                  width: menuWidth,
                  maxHeight: maxHeight,
                  onSelect: widget.onSelect,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Floating Motolii menu card listing tabs in a strip with each pane's glyph, name, and active indicator.
class PaneOverflowMenuCard extends StatelessWidget {
  const PaneOverflowMenuCard({
    super.key,
    required this.tabs,
    required this.selectedIndex,
    required this.onSelect,
    this.focusedIndex,
    this.width,
    this.maxHeight = 360,
  });

  final List<Pane> tabs;
  final int selectedIndex;
  final int? focusedIndex;
  final double? width;
  final double maxHeight;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final rowH = Shape.z(Gestures.menuRow);
    return Container(
      key: const ValueKey('ws-tab-overflow-menu'),
      width: width ?? Shape.z(180),
      padding: EdgeInsets.all(Shape.s(4)),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        borderRadius: Shape.round(WindowTokens.radius),
        border: Border.all(color: Grey.g26),
        boxShadow: WindowTokens.lift,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SingleChildScrollView(
          primary: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < tabs.length; i++)
                _PaneMenuRow(
                  pane: tabs[i],
                  selected: i == selectedIndex,
                  focused: i == focusedIndex,
                  height: rowH,
                  onTap: () => onSelect(i),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PaneMenuRow extends StatelessWidget {
  const _PaneMenuRow({
    required this.pane,
    required this.selected,
    required this.focused,
    required this.height,
    required this.onTap,
  });

  final Pane pane;
  final bool selected;
  final bool focused;
  final double height;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    key: ValueKey('ws-tab-overflow-item:${pane.name}'),
    cursor: SystemMouseCursors.click,
    onTap: onTap,
    builder: (_, hot) {
      final lit = hot || focused;
      final iconInk = selected ? Grey.g95 : (lit ? Grey.g91 : Grey.g63);
      return Container(
        height: height,
        padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
        decoration: BoxDecoration(
          color: lit ? WindowTokens.raised : null,
          borderRadius: Shape.round(WindowTokens.chipRadius),
        ),
        child: Row(
          children: [
            SizedBox(
              width: Shape.z(16),
              height: Shape.z(16),
              child: Center(
                child: pane.glyph != null
                    ? Glyph(pane.glyph!, size: Shape.z(12), color: iconInk)
                    : Container(
                        width: Shape.z(14),
                        height: Shape.z(14),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: (pane.tone ?? Grey.g56).withValues(alpha: .22),
                          borderRadius: Shape.round(3),
                        ),
                        child: Text(
                          pane.name.characters.first,
                          style: TextStyles.micro(pane.tone ?? iconInk)
                              .copyWith(
                                fontSize: TextStyles.px(9),
                                fontWeight: FontWeight.w700,
                                height: 1,
                              ),
                        ),
                      ),
              ),
            ),
            SizedBox(width: Shape.s(8)),
            Expanded(
              child: Text(
                pane.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyles.name(selected ? Grey.g95 : Grey.g91).copyWith(
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
            if (selected) ...[
              SizedBox(width: Shape.s(6)),
              Container(
                width: Shape.z(5),
                height: Shape.z(5),
                decoration: BoxDecoration(
                  color: WindowTokens.accentInk,
                  shape: BoxShape.circle,
                ),
              ),
            ],
          ],
        ),
      );
    },
  ).withPaneSummary(pane.paneSummary);
}
