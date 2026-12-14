// The tooltip: the name of what the pointer rests on, and the key that does it, as in macOS and Windows.
// naked_ui's NakedTooltip (on Flutter's RawTooltip) owns the delay, the placing at the window's edge and the hiding; this is its look.
// A button takes its name as `tip:` (Pressable, IconPress); anything else wraps itself in [Tip].
import 'package:flutter/rendering.dart'
    show BoxHitTestEntry, BoxHitTestResult, RenderProxyBox;
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedTooltip, OverlayAlignment, OverlayPositionConfig, OverlaySide;

import 'package:motolii/skin/tokens.dart';

class Tip extends StatelessWidget {
  const Tip(this.name, {super.key, this.keys = '', required this.child});

  /// What the thing is or does. Empty shows no tooltip.
  final String name;

  /// The key bound to it, as the menus write it. Empty when none.
  final String keys;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (name.isEmpty || Overlay.maybeOf(context) == null) return child;
    // NakedTooltip wraps its trigger in MouseRegion(opaque: false), whose
    // hitTest() always returns false and hides pointer-downs from deferToChild
    // ancestors such as Draggable. Probe whether the wrapped child actually hit
    // and restore hit propagation only in that case.
    final flag = _HitFlag();
    return _PreserveChildHitTest(
      flag: flag,
      child: NakedTooltip(
        // A little wait, so it does not flash up while the pointer crosses a row of buttons.
        hoverDelay: const Duration(milliseconds: 500),
        positioning: OverlayPositionConfig(
          side: OverlaySide.bottom,
          alignment: OverlayAlignment.center,
          sideOffset: Shape.s(6),
        ),
        semanticLabel: name,
        overlayBuilder: (_, _) => Container(
          key: const ValueKey('tip'),
          constraints: const BoxConstraints(maxWidth: 260),
          padding: EdgeInsets.symmetric(
            horizontal: Shape.s(8),
            vertical: Shape.s(4),
          ),
          decoration: BoxDecoration(
            color: Grey.g13,
            borderRadius: Shape.round(4),
            border: Border.all(color: Grey.g26),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: Text(name, style: TextStyles.name(Grey.g91))),
              if (keys.isNotEmpty) ...[
                SizedBox(width: Shape.s(8)),
                Text(keys, style: TextStyles.label(Grey.g56)),
              ],
            ],
          ),
        ),
        child: _ProbeChildHitTest(flag: flag, child: child),
      ),
    );
  }
}

class _HitFlag {
  bool hit = false;
}

class _PreserveChildHitTest extends SingleChildRenderObjectWidget {
  const _PreserveChildHitTest({required this.flag, required super.child});
  final _HitFlag flag;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPreserveChildHitTest(flag);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderPreserveChildHitTest renderObject,
  ) => renderObject.flag = flag;
}

class _RenderPreserveChildHitTest extends RenderProxyBox {
  _RenderPreserveChildHitTest(this.flag);
  _HitFlag flag;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (!size.contains(position)) return false;
    flag.hit = false;
    final hit = hitTestChildren(result, position: position);
    if (hit || flag.hit) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }
}

class _ProbeChildHitTest extends SingleChildRenderObjectWidget {
  const _ProbeChildHitTest({required this.flag, required super.child});
  final _HitFlag flag;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderProbeChildHitTest(flag);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderProbeChildHitTest renderObject,
  ) => renderObject.flag = flag;
}

class _RenderProbeChildHitTest extends RenderProxyBox {
  _RenderProbeChildHitTest(this.flag);
  _HitFlag flag;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final hit = super.hitTest(result, position: position);
    if (hit) flag.hit = true;
    return hit;
  }
}
