// The footer at the bottom of a shelf, for the picked item.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Pressable;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_aspect.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

/// The footer of a shelf: the selected item (preview, name, facts), where it would go (the selected layer), and its one action.
/// A double-click anywhere on the footer runs the action, the same way a
/// shelf tile's double-click does, so the user can apply without aiming at
/// the small button. (B149, for Fonts and the other shelves that reuse this.)
class ShelfFooter extends StatelessWidget {
  const ShelfFooter({
    super.key,
    this.preview,
    required this.title,
    required this.meta,
    required this.action,
    this.onAction,
    this.done = false,
    this.doneLabel = 'Added',
    this.destructive = false,
    this.fresh = false,
    this.lasts,
    this.more,
    this.extra,
  });

  /// Whether the action creates a new layer instead of changing the selected one. The target then reads 'to new layer'.
  final bool fresh;

  /// A widget beside the action button, such as a three-dot menu as in Spotify.
  final Widget? more;

  /// Extra content below the meta line, such as tags.
  final Widget? extra;

  /// A widget beside the target saying how long the new layer lasts. The user chooses it before the layer is placed.
  final Widget? lasts;

  /// A small preview of the selected item.
  final Widget? preview;

  /// The item's name, a line of facts about it, the action button's label, and the label shown once [done].
  final String title, meta, action, doneLabel;

  /// Called when the action button is pressed.
  final VoidCallback? onAction;

  /// Whether the action has been done. The button then shows [doneLabel] and does nothing.
  final bool done;

  /// When true (e.g. 'Remove'), uses a calm destructive surface instead of the primary accent CTA.
  final bool destructive;
  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, {
          WorkspaceAspect.layers,
          WorkspaceAspect.picked,
        }),
        l = fresh ? null : ws.layer;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: Motion.dur,
      curve: Motion.ease,
      builder: (context, opacity, child) =>
          Opacity(opacity: opacity, child: child),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onDoubleTap: done ? null : onAction,
        child: Container(
          // At least 52 high and as tall as its content. A fixed 52 overflowed by a point (RenderFlex overflow) with two lines of text.
          constraints: BoxConstraints(minHeight: Shape.z(52)),
          padding: EdgeInsets.symmetric(horizontal: WindowTokens.inset),
          decoration: BoxDecoration(
            color: WindowTokens.card,
            border: Border(
              top: BorderSide(
                color: WindowTokens.ground,
                width: WindowTokens.gutter,
              ),
            ),
          ),
          child: Row(
            children: [
              if (preview case final p?) ...[
                ClipRRect(
                  borderRadius: Shape.round(WindowTokens.chipRadius),
                  child: SizedBox(
                    width: Shape.z(72),
                    height: Shape.z(40),
                    child: p,
                  ),
                ),
                SizedBox(width: Shape.s(8)),
              ],
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.name(Grey.g95)
                          .copyWith(fontWeight: FontWeight.w600),
                    ),
                    SizedBox(height: Shape.s(4)),
                    // Up to two lines of whole words before anything is cut off.
                    Text(
                      meta,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyles.label(Grey.g63),
                    ),
                    SizedBox(height: Shape.s(4)),
                    Row(
                      children: [
                        Text('to ', style: TextStyles.label(Grey.g56)),
                        if (l != null) ...[
                          Container(
                            width: Shape.z(6),
                            height: Shape.z(6),
                            decoration: BoxDecoration(
                              color: layerKindColor(l.kind),
                              borderRadius: Shape.round(1),
                            ),
                          ),
                          SizedBox(width: Shape.s(4)),
                          Flexible(
                            child: Text(
                              l.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyles.label(Grey.g91),
                            ),
                          ),
                        ] else
                          Flexible(
                            child: Text(
                              'new layer',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyles.label(Grey.g91),
                            ),
                          ),
                        // Scaled down rather than clipped when the shelf is narrow.
                        if (lasts case final w?) ...[
                          SizedBox(width: Shape.s(8)),
                          Flexible(
                            flex: 3,
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: w,
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (extra case final e?) ...[
                      SizedBox(height: Shape.s(4)),
                      e,
                    ],
                  ],
                ),
              ),
              SizedBox(width: Shape.s(6)),
              ?more,
              Pressable(
                onTap: done ? null : onAction,
                cursor: done || onAction == null
                    ? MouseCursor.defer
                    : SystemMouseCursors.click,
                builder: (context, h) => AnimatedContainer(
                  duration: Motion.dur,
                  curve: Motion.ease,
                  height: Shape.z(24),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(10)),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: done
                        ? WindowTokens.raised
                        : destructive
                        ? (h ? WindowTokens.raised : WindowTokens.well)
                        : WindowTokens.accent,
                    borderRadius: Shape.round(WindowTokens.radius),
                    border: Border.all(
                      color: done
                          ? DarkGrey.transparent
                          : destructive
                          ? (h ? Role.error.withValues(alpha: 0.6) : Grey.g26)
                          : (h ? Grey.g95 : DarkGrey.transparent),
                    ),
                  ),
                  child: Text(
                    done ? doneLabel : action,
                    style: TextStyles.name(
                      done
                          ? Grey.g76
                          : destructive
                          ? (h ? Role.error : Grey.g91)
                          : WindowTokens.onAccent,
                    ).bold,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
