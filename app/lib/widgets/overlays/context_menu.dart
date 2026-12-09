// The workspace's right-click menu, built on naked_ui's NakedMenu.
// What the library lacks is added here: right-press-and-release runs a row,
// left press outside closes without side effects, and hiding the window closes the menu.
import 'package:flutter/gestures.dart'
    show
        GestureArenaMember,
        GestureBinding,
        GestureDisposition,
        HitTestResult,
        kPrimaryButton;
import 'package:flutter/rendering.dart' show RenderMetaData;
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedMenu, NakedMenuItem, OverlayPositionConfig;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/gestures/gestures.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;

/// One row of a menu. Null [go] = disabled; [ContextMenuItem.rule] = divider.
class ContextMenuItem {
  const ContextMenuItem(
    this.label,
    this.go, {
    this.keys = '',
    this.why = '',
    this.id,
    this.onHover,
  }) : colors = const [],
       picked = -1,
       pick = null;
  const ContextMenuItem.rule()
    : label = '',
      go = null,
      keys = '',
      why = '',
      id = null,
      onHover = null,
      colors = const [],
      picked = -1,
      pick = null;

  /// A row of colour swatches. [picked] = current index (-1 = none).
  const ContextMenuItem.colors(this.colors, this.picked, this.pick)
    : label = '',
      go = null,
      keys = '',
      why = '',
      id = null,
      onHover = null;
  final String label, keys, why;

  final String? id;
  final VoidCallback? go;
  final ValueChanged<bool>? onHover;
  final List<Color> colors;
  final int picked;
  final void Function(int)? pick;
}

class ContextMenu extends StatefulWidget {
  const ContextMenu({super.key, required this.child});
  final Widget child;
  @override
  State<ContextMenu> createState() => ContextMenuState();
}

/// A floating panel of [items]. Choosing an item runs it and calls [close].
class ContextMenuList extends StatelessWidget {
  const ContextMenuList({
    super.key,
    required this.items,
    required this.close,
    required this.max,
    required this.width,
  });
  final List<ContextMenuItem> items;
  final VoidCallback close;
  final double max, width;

  static double get _row => Shape.z(Gestures.menuRow);
  static double get _swatch => Shape.z(20);
  static double high(ContextMenuItem it) => it.colors.isNotEmpty
      ? (it.colors.length / 8).ceil() * (_swatch + Shape.s(4)) + Shape.s(4)
      : it.label.isEmpty
      ? Shape.s(8) + 1
      : _row;

  Widget _one(ContextMenuItem it) => it.colors.isNotEmpty
      ? Padding(
          // Eight swatches to a row.
          padding: EdgeInsets.all(Shape.s(4)),
          child: Wrap(
            spacing: Shape.s(4),
            runSpacing: Shape.s(4),
            children: [
              for (var k = 0; k < it.colors.length; k++)
                Pressable(
                  key: ValueKey('ws-menu-colour-$k'),
                  cursor: SystemMouseCursors.click,
                  onTap: () {
                    close();
                    it.pick?.call(k);
                  },
                  builder: (_, h) => Container(
                    width: _swatch,
                    height: _swatch,
                    decoration: BoxDecoration(
                      color: it.colors[k],
                      borderRadius: Shape.round(3),
                      border: Border.all(
                        color: k == it.picked || h
                            ? Grey.g95
                            : DarkGrey.transparent,
                        width: 2,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        )
      : it.label.isEmpty
      ? Padding(
          padding: EdgeInsets.symmetric(vertical: Shape.s(4)),
          child: SizedBox(height: 1, child: ColoredBox(color: Grey.g20)),
        )
      : MetaData(
          // A right press held down and let go here runs the row (ContextMenuState._let).
          metaData: it,
          behavior: HitTestBehavior.translucent,
          child: MouseRegion(
            onEnter: it.onHover == null ? null : (_) => it.onHover!(true),
            onExit: it.onHover == null ? null : (_) => it.onHover!(false),
            child: NakedMenuItem<ContextMenuItem>(
              key: ValueKey(it.id ?? 'ws-menu-${it.label}'),
              value: it,
              enabled: it.go != null,
              semanticLabel: it.label,
              builder: (_, st, _) {
                final h = (st.isHovered || st.isFocused) && it.go != null;
                final showWhy = it.go == null && it.why.isNotEmpty;
                return ConstrainedBox(
                  constraints: BoxConstraints(minHeight: _row),
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: Shape.s(8),
                      vertical: showWhy ? Shape.s(4) : 0,
                    ),
                    decoration: BoxDecoration(
                      color: h ? Grey.g20 : null,
                      borderRadius: Shape.round(4),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                it.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyles.name(
                                  it.go != null ? Grey.g91 : Grey.g56,
                                ),
                              ),
                            ),
                            if (it.keys.isNotEmpty) ...[
                              SizedBox(width: Shape.s(8)),
                              Text(
                                it.keys,
                                maxLines: 1,
                                style: TextStyles.label(Grey.g56),
                              ),
                            ],
                          ],
                        ),
                        if (showWhy)
                          Padding(
                            padding: EdgeInsets.only(top: Shape.s(1)),
                            child: Text(
                              it.why,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyles.micro(Grey.g44),
                            ),
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
        );

  @override
  Widget build(BuildContext context) => Container(
    key: const ValueKey('ws-menu'),
    width: width,
    padding: EdgeInsets.all(Shape.s(4)),
    decoration: BoxDecoration(
      color: Grey.g13,
      borderRadius: Shape.round(6),
      border: Border.all(color: Grey.g26),
      boxShadow: [
        BoxShadow(
          color: DarkGrey.shadow,
          blurRadius: 24,
          offset: const Offset(0, 8),
        ),
      ],
    ),
    child: ConstrainedBox(
      // A long list scrolls within [max]. Consume scroll notifications so the
      // owning ContextMenu's outer listener only closes on background scroll.
      constraints: BoxConstraints(maxHeight: max),
      child: NotificationListener<ScrollNotification>(
        onNotification: (_) => true,
        child: items.length > 32
            ? FocusTraversalGroup(
                child: ListView.builder(
                  primary: false,
                  shrinkWrap: true,
                  itemCount: items.length,
                  itemBuilder: (_, i) => _one(items[i]),
                ),
              )
            : SingleChildScrollView(
                primary: false,
                child: FocusTraversalGroup(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [for (final it in items) _one(it)],
                  ),
                ),
              ),
      ),
    ),
  );
}

/// The one wrapper around [NakedMenu] that every menu in the app uses.
class MenuHost extends StatelessWidget {
  const MenuHost({
    super.key,
    required this.controller,
    required this.items,
    required this.width,
    required this.child,
    this.positioning = const OverlayPositionConfig(),
    this.useRootOverlay = false,
    this.onClose,
  });
  final MenuController controller;
  final List<ContextMenuItem> items;
  final double width;
  final Widget child;
  final OverlayPositionConfig positioning;
  final bool useRootOverlay;
  final VoidCallback? onClose;

  // Single active-menu registry so opening any menu closes any previously open menu.
  static MenuController? _active;

  static void claimActive(MenuController controller) {
    final prev = _active;
    if (prev != null && !identical(prev, controller) && prev.isOpen) {
      prev.close();
    }
    _active = controller;
  }

  static void releaseActive(MenuController controller) {
    if (identical(_active, controller)) _active = null;
  }

  @override
  Widget build(BuildContext context) => NakedMenu<ContextMenuItem>(
    controller: controller,
    positioning: positioning,
    useRootOverlay: useRootOverlay,
    // Closing is done by [PressOutside], which also keeps the closing press from reaching what is under it.
    closeOnClickOutside: false,
    consumeOutsideTaps: false,
    onOpen: () => claimActive(controller),
    onSelected: (it) => it.go?.call(),
    onClose: () {
      releaseActive(controller);
      onClose?.call();
    },
    overlayBuilder: (context, info) => PressOutside(
      group: info.tapRegionGroupId,
      shut: controller.close,
      child: ContextMenuList(
        items: items,
        close: controller.close,
        max: info.overlaySize.height * .5,
        width: width,
      ),
    ),
    child: child,
  );
}

/// Closes on press outside. Left press is consumed; right press passes through.
class PressOutside extends StatelessWidget {
  const PressOutside({
    super.key,
    required this.group,
    required this.shut,
    required this.child,
  });
  final Object group;
  final VoidCallback shut;
  final Widget child;
  @override
  Widget build(BuildContext context) => TapRegion(
    groupId: group,
    onTapOutside: (e) {
      shut();
      if (e.buttons & kPrimaryButton != 0) {
        GestureBinding.instance.gestureArena
            .add(e.pointer, _Swallow())
            .resolve(GestureDisposition.accepted);
      }
    },
    child: child,
  );
}

class _Swallow extends GestureArenaMember {
  @override
  void acceptGesture(int pointer) {}
  @override
  void rejectGesture(int pointer) {}
}

class ContextMenuState extends State<ContextMenu> with WidgetsBindingObserver {
  final _m = MenuController();
  List<ContextMenuItem> _items = const [];
  Offset? _from;
  bool _listening = false;
  VoidCallback? _onClose;

  void _stopListening() {
    if (_listening) {
      GestureBinding.instance.pointerRouter.removeGlobalRoute(_let);
    }
    _listening = false;
  }

  void _finishClose() {
    _stopListening();
    final cb = _onClose;
    _onClose = null;
    cb?.call();
  }

  /// Opens the menu with [items] at [at]. Only one menu at a time.
  void show(Offset at, List<ContextMenuItem> items, {VoidCallback? onClose}) {
    _onClose?.call();
    _onClose = onClose;
    setState(() {
      _items = items;
      _at = at;
    });
    final box = context.findRenderObject() as RenderBox?;
    _from = box?.localToGlobal(at);
    if (!_listening) GestureBinding.instance.pointerRouter.addGlobalRoute(_let);
    _listening = true;
    // After the frame that moves the point, so the menu is placed against the new one.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _m.open();
    });
  }

  // Release over an enabled row (away from the open point) runs it.
  void _let(PointerEvent e) {
    if (e is! PointerUpEvent && e is! PointerCancelEvent) return;
    _stopListening();
    final from = _from;
    if (e is! PointerUpEvent || !_m.isOpen || from == null) return;
    if ((e.position - from).distance < Gestures.dragSlop) return;
    final hit = HitTestResult();
    WidgetsBinding.instance.hitTestInView(hit, e.position, e.viewId);
    for (final entry in hit.path) {
      if (entry.target case RenderMetaData(
        metaData: ContextMenuItem(:final go?),
      )) {
        _m.close();
        go();
        return;
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    MenuHost.releaseActive(_m);
    WidgetsBinding.instance.removeObserver(this);
    _finishClose();
    super.dispose();
  }

  // Window went to background.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _finishClose();
      if (_m.isOpen) _m.close();
    }
  }

  // The menu is anchored at this point inside the child.
  Offset _at = Offset.zero;

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollNotification>(
        // Close if the content under the menu scrolls (RawMenuAnchor does not detect this).
        onNotification: (_) {
          if (_m.isOpen) {
            _stopListening();
            _m.close();
          }
          return false;
        },
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            widget.child,
            Positioned(
              left: _at.dx,
              top: _at.dy,
              child: MenuHost(
                controller: _m,
                items: _items,
                width: Shape.z(Gestures.menuWidth),
                useRootOverlay: true,
                onClose: _finishClose,
                child: const SizedBox.shrink(),
              ),
            ),
          ],
        ),
      );
}
