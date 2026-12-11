// The settings popover: a thin naked_ui sidebar of pages and the active page's controls.
import 'dart:math' as math;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedToggleGroup, NakedToggleOption;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/host_platform.dart' show hostIsMacOS;
import 'package:motolii/widgets/gestures/ime_guard.dart'
    show ImeSafeDismissAction;
import 'package:motolii/widgets/overlays/modal_card.dart' show ModalCard;
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/workspace/window/settings/settings_pages.dart';

enum SettingsPage {
  appearance,
  workspace,
  workers,
  projectDefaults,
  keyboard;

  String get label => switch (this) {
    appearance => 'Appearance',
    workspace => 'Workspace',
    workers => 'Workers',
    projectDefaults => 'New Project',
    keyboard => 'Shortcuts',
  };
}

class HomeSettingsPopover extends StatefulWidget {
  const HomeSettingsPopover({
    super.key,
    required this.folder,
    required this.onFolder,
    required this.onSkin,
    this.onClose,
    this.initialPage = SettingsPage.appearance,
  });
  final String folder;
  final VoidCallback? onFolder;
  final void Function(String?) onSkin;
  final VoidCallback? onClose;
  final SettingsPage initialPage;

  @override
  State<HomeSettingsPopover> createState() => _HomeSettingsPopoverState();
}

class _HomeSettingsPopoverState extends State<HomeSettingsPopover> {
  late SettingsPage _page = widget.initialPage;
  final _scope = FocusScopeNode(debugLabel: 'settings');
  final _was = FocusManager.instance.primaryFocus;

  @override
  void initState() {
    super.initState();
    ModalCard.pushModal();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scope.requestFocus();
    });
  }

  @override
  void dispose() {
    ModalCard.popModal();
    _scope.dispose();
    final was = _was;
    if (was != null && was.context != null && was.canRequestFocus) {
      was.requestFocus();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.maybeSizeOf(context);
    final maxW = screen != null ? math.max(320.0, screen.width - 32) : 9999.0;
    final maxH = screen != null ? math.max(280.0, screen.height - 32) : 9999.0;
    final w = math.min(Shape.z(560), maxW);
    final h = math.min(Shape.z(440), maxH);
    final box = Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: WindowTokens.body,
        borderRadius: Shape.round(12),
        border: Border.all(color: Grey.g26),
        boxShadow: WindowTokens.lift,
      ),
      child: ClipRRect(
        borderRadius: Shape.round(12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: Shape.z(148),
              decoration: BoxDecoration(
                color: WindowTokens.card,
                border: Border(right: BorderSide(color: WindowTokens.line)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      Shape.s(14),
                      Shape.s(14),
                      Shape.s(14),
                      Shape.s(8),
                    ),
                    child: Text(
                      'Settings',
                      style: TextStyles.label(Grey.g56).bold,
                    ),
                  ),
                  Expanded(
                    child: NakedToggleGroup<SettingsPage>(
                      selectedValue: _page,
                      onChanged: (p) {
                        if (p != null) setState(() => _page = p);
                      },
                      child: ListView(
                        padding: EdgeInsets.symmetric(horizontal: Shape.s(6)),
                        children: [
                          for (final p in SettingsPage.values) _navItem(p),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: EdgeInsets.all(Shape.s(12)),
                    child: Text(
                      'Motolii v0.1.0',
                      style: TextStyles.micro(Grey.g56),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(
                      Shape.s(16),
                      Shape.s(12),
                      Shape.s(12),
                      Shape.s(10),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _page.label,
                            style: TextStyles.title(Grey.g95).bold,
                          ),
                        ),
                        if (widget.onClose case final close?)
                          Pressable(
                            key: const ValueKey('settings-close'),
                            tip: 'Close',
                            tactile: true,
                            onTap: close,
                            builder: (_, hot) => Container(
                              width: Shape.z(24),
                              height: Shape.z(24),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: hot ? WindowTokens.raised : null,
                                borderRadius: Shape.round(
                                  WindowTokens.chipRadius,
                                ),
                              ),
                              child: Glyph(
                                AppGlyphs.close,
                                size: Shape.z(12),
                                color: hot ? Grey.g95 : Grey.g56,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Container(height: 1, color: WindowTokens.line),
                  Expanded(
                    child: ListView(
                      padding: EdgeInsets.all(Shape.s(16)),
                      children: settingsPageSections(
                        context: context,
                        page: _page,
                        folder: widget.folder,
                        onFolder: widget.onFolder,
                        onSkin: widget.onSkin,
                        onChanged: () => setState(() {}),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (widget.onClose == null) return box;
    return Shortcuts(
      shortcuts: {
        const SingleActivator(LogicalKeyboardKey.escape): const DismissIntent(),
        SingleActivator(
          LogicalKeyboardKey.period,
          meta: hostIsMacOS,
          control: !hostIsMacOS,
        ): const DismissIntent(),
      },
      child: Actions(
        actions: {DismissIntent: ImeSafeDismissAction(widget.onClose!)},
        child: FocusScope(node: _scope, autofocus: true, child: box),
      ),
    );
  }

  Widget _navItem(SettingsPage p) {
    final on = _page == p;
    return NakedToggleOption<SettingsPage>(
      key: ValueKey('settings-nav-${p.name}'),
      value: p,
      enableFeedback: false,
      semanticLabel: p.label,
      builder: (_, st, _) {
        final hot = st.isHovered || st.isFocused;
        return AnimatedContainer(
          duration: Motion.durOf(context, Motion.effectsFastDur),
          curve: Motion.curveOf(context, Motion.effectsFastCurve),
          margin: EdgeInsets.only(bottom: Shape.s(2)),
          padding: EdgeInsets.symmetric(
            horizontal: Shape.s(10),
            vertical: Shape.s(7),
          ),
          decoration: BoxDecoration(
            color: on
                ? WindowTokens.accent
                : hot
                ? WindowTokens.raised
                : Grey.g00.withValues(alpha: 0),
            borderRadius: Shape.round(WindowTokens.radius),
          ),
          child: Text(
            p.label,
            style: TextStyles.name(
              on
                  ? WindowTokens.onAccent
                  : hot
                  ? Grey.g95
                  : Grey.g76,
              12,
              on ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        );
      },
    );
  }
}
