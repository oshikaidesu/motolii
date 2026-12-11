// The shelf's search field, and a way for other panels to focus it.
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:naked_ui/naked_ui.dart' show NakedTextField;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/gestures/ime_guard.dart' show ImeGuard;
import 'package:motolii/workspace/commands/panel_requests.dart'
    show PanelRequests;
import 'package:motolii/workspace/state/workspace_scope.dart';

/// The search field at the top of a shelf, with a hint while empty, an optional
/// `#` tag-search trigger for tag-capable shelves, and a clear button once it has text.
class ShelfSearchField extends StatefulWidget {
  const ShelfSearchField({
    super.key,
    required this.controller,
    required this.hint,
    this.listenGlobalSearch = false,
  });
  final TextEditingController controller;
  final String hint;

  /// When true, responds to [PanelRequests.dockSearchAsked] requests while visible.
  final bool listenGlobalSearch;

  @override
  State<ShelfSearchField> createState() => _ShelfSearchFieldState();
}

class _ShelfSearchFieldState extends State<ShelfSearchField> {
  late final _ime = ImeGuard(controller: widget.controller);
  PanelRequests? _requests;

  late final FocusNode _focus = FocusNode(
    onKeyEvent: (_, event) {
      if (event is KeyDownEvent &&
          event.logicalKey == LogicalKeyboardKey.escape &&
          !_ime.isActive) {
        if (widget.controller.text.isNotEmpty) {
          widget.controller.clear();
        } else {
          _focus.unfocus();
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
  );

  void _syncRequests() {
    final next = widget.listenGlobalSearch
        ? WorkspaceScope.maybeRead(context)?.requests
        : null;
    if (next == _requests) return;
    _requests?.dockSearchAsked.removeListener(_asked);
    _requests = next;
    if (next != null) {
      next.dockSearchAsked.addListener(_asked);
      if (next.dockSearchAwaited) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _asked());
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _focus.addListener(_r);
    widget.controller.addListener(_r);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncRequests();
  }

  @override
  void didUpdateWidget(ShelfSearchField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_r);
      widget.controller.addListener(_r);
      _ime.attach(widget.controller);
    }
    if (oldWidget.listenGlobalSearch != widget.listenGlobalSearch) {
      _syncRequests();
    }
  }

  void _r() {
    if (mounted) setState(() {});
  }

  void _asked() {
    if (!mounted ||
        !widget.listenGlobalSearch ||
        !TickerMode.valuesOf(context).enabled) {
      return;
    }
    _requests?.dockSearchAwaited = false;
    _focus.requestFocus();
    // The press that asked gives the keys back to the panel it came from one frame later (see inspector_panel.dart),
    // so ask again after that frame.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => mounted && TickerMode.valuesOf(context).enabled
          ? _focus.requestFocus()
          : null,
    );
    WidgetsBinding.instance.scheduleFrame();
    widget.controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.controller.text.length,
    );
  }

  @override
  void dispose() {
    _ime.dispose();
    widget.controller.removeListener(_r);
    _requests?.dockSearchAsked.removeListener(_asked);
    _focus.removeListener(_r);
    _focus.dispose();
    super.dispose();
  }

  bool get _hasTagTrigger => widget.hint.contains('#');

  String get _displayHint {
    final h = widget.hint;
    if (h.contains('#') &&
        h.toLowerCase().contains('effect') &&
        h.length > 22) {
      return 'Search effects, #tags';
    }
    return h;
  }

  void _triggerTagSearch() {
    final c = widget.controller;
    _focus.requestFocus();
    final cur = c.text;
    // Clicking `#` again while a bare trailing `#` is active toggles it off cleanly.
    if (cur == '#' || cur.endsWith(' #')) {
      final trimmed = cur == '#' ? '' : cur.substring(0, cur.length - 2);
      c.value = TextEditingValue(
        text: trimmed,
        selection: TextSelection.collapsed(offset: trimmed.length),
      );
      return;
    }
    final next = cur.isEmpty ? '#' : (cur.endsWith(' ') ? '$cur#' : '$cur #');
    c.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final tagActive = c.text.contains('#');
    final well = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _focus.requestFocus,
      child: AnimatedContainer(
        duration: Motion.dur,
        curve: Motion.ease,
        height: Shape.z(24),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(7)),
        decoration: BoxDecoration(
          color: WindowTokens.well,
          borderRadius: Shape.round(WindowTokens.radius),
          border: Border.all(
            color: _focus.hasFocus ? WindowTokens.accentInk : WindowTokens.well,
          ),
        ),
        child: Row(
          children: [
            Glyph(
              AppGlyphs.search,
              size: Shape.z(11),
              color: _focus.hasFocus ? WindowTokens.accentInk : Grey.g56,
            ),
            SizedBox(width: Shape.s(6)),
            Expanded(
              child: NakedTextField(
                controller: c,
                focusNode: _focus,
                style: TextStyles.name(Grey.g95),
                cursorColor: WindowTokens.accent,
                cursorWidth: 1.5,
                maxLines: 1,
                builder: (context, field, editable) => Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    if (!field.hasText)
                      IgnorePointer(
                        child: Text(
                          _displayHint,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyles.name(Grey.g56),
                        ),
                      ),
                    editable,
                  ],
                ),
              ),
            ),
            if (_hasTagTrigger)
              Pressable(
                key: const ValueKey('ws-search-tag-trigger'),
                tip: 'Filter by #tag',
                onTap: _triggerTagSearch,
                builder: (_, h) => Container(
                  width: Shape.z(20),
                  height: Shape.z(20),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: h ? WindowTokens.raised : null,
                    borderRadius: Shape.round(WindowTokens.chipRadius),
                  ),
                  child: Text(
                    '#',
                    style: TextStyles.micro(
                      tagActive
                          ? WindowTokens.accentInk
                          : (h ? Grey.g95 : Grey.g56),
                    ).copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            if (c.text.isNotEmpty) ...[
              if (_hasTagTrigger) SizedBox(width: Shape.s(2)),
              Pressable(
                key: const ValueKey('ws-search-clear'),
                tip: 'Clear search',
                onTap: c.clear,
                builder: (context, h) => SizedBox(
                  width: Shape.z(20),
                  height: Shape.z(20),
                  child: Center(
                    child: Glyph(
                      AppGlyphs.close,
                      size: Shape.z(10),
                      color: h ? Grey.g95 : Grey.g63,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    ).withHints(const [ActionHint.lmb('type'), ActionHint.esc('clear')]);
    return TapRegion(
      onTapOutside: (_) {
        if (_focus.hasFocus) _focus.unfocus();
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          WindowTokens.inset,
          Shape.s(6),
          WindowTokens.inset,
          Shape.s(4),
        ),
        child: well,
      ),
    );
  }
}
