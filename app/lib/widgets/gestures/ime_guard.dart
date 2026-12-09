// Unified IME composition guard and focused-text helpers so Enter, Esc, and
// panel shortcuts never hijack Japanese/CJK input or steal focus from editors.
import 'dart:async' show Timer;

import 'package:flutter/widgets.dart';

/// Tracks active IME composition plus a short post-confirm grace window.
/// On macOS, Flutter clears `value.composing` milliseconds before delivering
/// the confirming `KeyDownEvent(enter)` / `onSubmitted`; checking only
/// `composing` lets the confirming Enter accidentally submit or dismiss.
class ImeGuard {
  ImeGuard({
    TextEditingController? controller,
    this.postConfirmGrace = const Duration(milliseconds: 80),
    this.clock,
  }) {
    if (controller != null) attach(controller);
  }

  final Duration postConfirmGrace;
  final DateTime Function()? clock;

  TextEditingController? _controller;
  bool _wasComposing = false;
  bool _recentlyConfirmed = false;
  DateTime? _confirmedAt;
  Timer? _graceTimer;

  void attach(TextEditingController controller) {
    if (identical(_controller, controller)) return;
    detach();
    _controller = controller;
    _wasComposing = isTextComposing(controller.value);
    _clearGrace();
    controller.addListener(_onChanged);
  }

  void detach() {
    _controller?.removeListener(_onChanged);
    _controller = null;
    _wasComposing = false;
    _clearGrace();
  }

  void dispose() => detach();

  void _clearGrace() {
    _graceTimer?.cancel();
    _graceTimer = null;
    _recentlyConfirmed = false;
    _confirmedAt = null;
  }

  static DateTime? _lastConfirmAt;

  void _onChanged() {
    final c = _controller;
    if (c == null) return;
    final now = isTextComposing(c.value);
    if (_wasComposing && !now) {
      _lastConfirmAt = clock?.call() ?? DateTime.now();
      _graceTimer?.cancel();
      if (clock case final clk?) {
        _confirmedAt = clk();
        _recentlyConfirmed = true;
      } else {
        _recentlyConfirmed = true;
        _graceTimer = Timer(postConfirmGrace, () {
          _recentlyConfirmed = false;
          _graceTimer = null;
        });
      }
    } else if (!now) {
      // Subsequent non-composing edits clear the grace window immediately.
      _clearGrace();
    }
    _wasComposing = now;
  }

  /// True while the attached controller has a non-collapsed IME composing range.
  bool get isComposing {
    final c = _controller;
    return c != null && isTextComposing(c.value);
  }

  /// True briefly after an IME composition commits, covering the macOS Enter race.
  bool get recentlyConfirmed {
    if (!_recentlyConfirmed) return false;
    if (clock case final clk?) {
      final at = _confirmedAt;
      if (at == null) return false;
      return clk().difference(at) < postConfirmGrace;
    }
    return true;
  }

  /// True when Enter/Esc/Arrow shortcuts should yield to the IME.
  bool get isActive => isComposing || recentlyConfirmed;

  /// Checks [isActive] and consumes any post-confirm grace window so an immediate
  /// second Enter (confirm -> submit) is never dropped.
  bool consumeIfActive() {
    if (isComposing) return true;
    if (recentlyConfirmed) {
      _clearGrace();
      return true;
    }
    return false;
  }

  static bool isTextComposing(TextEditingValue value) =>
      value.composing.isValid && !value.composing.isCollapsed;
}

/// True while the primary (or given) focus is inside an editable text widget.
bool isEditableTextFocused([FocusNode? node]) {
  final ctx = (node ?? FocusManager.instance.primaryFocus)?.context;
  if (ctx == null) return false;
  return ctx.findAncestorWidgetOfExactType<EditableText>() != null ||
      ctx.findAncestorStateOfType<EditableTextState>() != null;
}

/// True while the currently focused [EditableText] has an active IME composition.
bool isAnyImeComposing() {
  final c = FocusManager.instance.primaryFocus?.context
      ?.findAncestorStateOfType<EditableTextState>()
      ?.textEditingValue
      .composing;
  return c != null && c.isValid && !c.isCollapsed;
}

/// True while any text field is composing or just confirmed/cancelled an IME session
/// within [grace], covering macOS's key-event ordering where composing clears before Esc/Enter arrives.
bool isAnyImeActive({Duration grace = const Duration(milliseconds: 80)}) {
  if (isAnyImeComposing()) return true;
  final at = ImeGuard._lastConfirmAt;
  return at != null && DateTime.now().difference(at) < grace;
}

/// A [DismissIntent] action disabled during IME composition so Escape cancels
/// the composition instead of closing dialogs or screens.
class ImeSafeDismissAction extends Action<DismissIntent> {
  ImeSafeDismissAction(this.onDismiss);
  final VoidCallback onDismiss;

  @override
  bool isEnabled(DismissIntent intent) => !isAnyImeActive();

  @override
  Object? invoke(DismissIntent intent) {
    onDismiss();
    return null;
  }
}
