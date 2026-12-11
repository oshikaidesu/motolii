// Hover and tap handling for a shelf tile, with the double-click and drag-to-preview a tile with an action of its own has.
import 'dart:async';

import 'package:flutter/gestures.dart' show kDoubleTapTimeout, kPrimaryButton;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintsController;
import 'package:motolii/widgets/primitives/picks.dart' show clickKeys;

/// Hover and tap handling for a tile. It rebuilds only when the pointer enters or leaves.
class DockHover extends StatefulWidget {
  const DockHover({
    super.key,
    required this.builder,
    this.onTap,
    this.onDoubleTap,
    this.picks = false,
    this.onHover,
    this.onMenu,
    this.onMove,
    this.hints,
  });

  /// The selection keys held when the last tile was pressed: [add] is Cmd (Ctrl on Windows and Linux), [span] is Shift.
  /// A tap is resolved after the double-tap wait, when the keys may have been let go, so they are read at the press.
  static ({bool add, bool span}) keysAtPress = (add: false, span: false);

  /// True after a tile with a double-click action was pressed, while a second press may still come (see [ShelfContext.foot]).
  static final secondMayCome = ValueNotifier(false);
  static Timer? _past;
  final Widget Function(BuildContext context, bool hover) builder;
  final VoidCallback? onTap;

  /// Called on a double-click. It runs the item's own action directly, for a tile that has no footer button.
  final VoidCallback? onDoubleTap;

  /// Whether a single press only selects the tile. [onTap] is called as soon as the button goes down.
  /// A font tile does not do this, because its tap sets the font of a role.
  final bool picks;

  /// Called with true when the pointer enters and false when it leaves.
  /// It is also called with false if the tile is removed while the pointer is over it,
  /// because a MouseRegion that is unmounted under the pointer sends no exit event.
  final ValueChanged<bool>? onHover;

  /// Called on a secondary press (right click) with its position on the screen.
  final ValueChanged<Offset>? onMenu;

  /// Called when the pointer moves over the tile, with its position in the tile.
  final ValueChanged<Offset>? onMove;

  /// Optional custom bottom-bar hints. When null, sensible defaults derive from [onDoubleTap] / [onMenu].
  final List<ActionHint>? hints;
  @override
  State<DockHover> createState() => _DockHoverState();
}

class _DockHoverState extends State<DockHover> {
  final Object _hintToken = Object();
  bool _h = false;
  // Active while a second press would make a double-click.
  Timer? _second;
  DateTime? _lastTapAt;

  List<ActionHint> _resolvedHints() {
    if (widget.hints != null) return widget.hints!;
    return [
      if (widget.onDoubleTap != null) ...const [
        ActionHint.dblClick('apply'),
        ActionHint.drag('place'),
      ] else if (widget.onTap != null)
        const ActionHint.lmb('select'),
      if (widget.onMenu != null) const ActionHint.rmb('menu'),
    ];
  }

  @override
  void didUpdateWidget(DockHover oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_h) {
      ActionHintsController.instance.update(_hintToken, _resolvedHints());
    }
  }

  @override
  void dispose() {
    _second?.cancel();
    if (_h) {
      ActionHintsController.instance.leave(_hintToken);
      widget.onHover?.call(false);
    }
    super.dispose();
  }

  void _hover(bool h) {
    setState(() => _h = h);
    if (h) {
      ActionHintsController.instance.enter(_hintToken, _resolvedHints());
    } else {
      ActionHintsController.instance.leave(_hintToken);
    }
    widget.onHover?.call(h);
  }

  // A tile that is selected by one press and acted on by two is selected as the button goes down, as Finder does with an icon.
  // Waiting until a second press could no longer come (Flutter's tap waits kDoubleTapTimeout beside a double tap)
  // left the shelf's button acting on the previously selected tile. The second press belongs to the double-click.
  void _down(PointerDownEvent e) {
    DockHover.keysAtPress = clickKeys();
    if (!widget.picks ||
        widget.onDoubleTap == null ||
        widget.onTap == null ||
        e.buttons != kPrimaryButton) {
      return;
    }
    final second = _second?.isActive ?? false;
    _second?.cancel();
    _second = second ? null : Timer(kDoubleTapTimeout, () {});
    DockHover._past?.cancel();
    DockHover.secondMayCome.value = true;
    if (!second) widget.onTap!();
  }

  // The window is counted from the release, as in Flutter's own double tap (multitap.dart, _registerFirstTap).
  void _up(PointerEvent e) {
    if (!DockHover.secondMayCome.value) return;
    DockHover._past?.cancel();
    DockHover._past = Timer(
      kDoubleTapTimeout,
      () => DockHover.secondMayCome.value = false,
    );
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: widget.onTap == null ? MouseCursor.defer : SystemMouseCursors.click,
    onEnter: (_) => _hover(true),
    onExit: (_) => _hover(false),
    onHover: widget.onMove == null
        ? null
        : (e) => widget.onMove!(e.localPosition),
    child: _carried(
      Listener(
        // Sees the press as it arrives, before the gesture arena decides what it is.
        onPointerDown: _down,
        onPointerUp: _up,
        onPointerCancel: _up,
        child: widget.picks && widget.onDoubleTap != null
            ? GestureDetector(
                behavior: HitTestBehavior.opaque,
                onDoubleTap: widget.onDoubleTap,
                onSecondaryTapDown: widget.onMenu == null
                    ? null
                    : (d) => widget.onMenu!(d.globalPosition),
                child: widget.builder(context, _h),
              )
            : GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: widget.onTap == null && widget.onDoubleTap == null
                    ? null
                    : () {
                        final now = DateTime.now();
                        final dbl =
                            widget.onDoubleTap != null &&
                            _lastTapAt != null &&
                            now.difference(_lastTapAt!) <= kDoubleTapTimeout;
                        if (dbl) {
                          _lastTapAt = null;
                          widget.onDoubleTap!();
                          return;
                        }
                        _lastTapAt = now;
                        widget.onTap?.call();
                      },
                onSecondaryTapDown: widget.onMenu == null
                    ? null
                    : (d) => widget.onMenu!(d.globalPosition),
                child: widget.builder(context, _h),
              ),
      ),
    ),
  );

  /// Lets a tile with an action of its own be dragged to the preview, where dropping it does what a double-click does.
  Widget _carried(Widget tile) => widget.onDoubleTap == null
      ? tile
      : Draggable<VoidCallback>(
          data: widget.onDoubleTap!,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          childWhenDragging: Opacity(opacity: 0.4, child: tile),
          feedback: IgnorePointer(
            child: Container(
              width: Shape.z(22),
              height: Shape.z(22),
              decoration: BoxDecoration(
                color: WindowTokens.accent,
                borderRadius: Shape.round(4),
              ),
            ),
          ),
          child: tile,
        );
}
