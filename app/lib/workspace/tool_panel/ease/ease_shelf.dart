// The shelf of saved easings that slides out from the right of the Ease panel and slides back.
// It opens as a column of its own and pushes the rest left, so the flow stays in view and its cards can be dragged onto the shelf.
// It slides like the colour boxes (dock_make_2.dart) and uses as many columns as the pane has room for, like Easey's presetsPage.js.
// Dragging a card over the grip opens the shelf, like a Finder folder opening under a dragged item (macOS spring-loaded folders).
import 'package:motolii/workspace/easing/ease.dart';
import 'package:motolii/workspace/easing/ease_text.dart';
import 'package:motolii/skin/window_tokens.dart';

import 'package:flutter/widgets.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/storage/project/ease_kept.dart';
import 'package:motolii/workspace/state/ease/ease_reads.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_cards.dart';
import 'package:motolii/workspace/tool_panel/ease/easing_preset_tile.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/painting/paint_helpers.dart';
import 'package:motolii/workspace/tool_panel/ease/ease_side.dart'
    show drawEaseChevron;

import 'package:motolii/widgets/primitives/controls.dart' show Pressable;

// Each saved easing is parsed once, so fifty of them are not parsed again whenever a handle moves.
final _tiles = <String, Ease>{};

double get easeGripWide => Shape.z(8);

/// The tab at the right edge that draws the shelf out, and at its side puts it away.
class EaseGrip extends StatelessWidget {
  const EaseGrip({super.key, required this.open, required this.onTap});
  final bool open;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Pressable(
    tip: open ? 'Hide Easing Shelf' : 'Show Easing Shelf',
    onTap: onTap,
    builder: (_, h) => SizedBox(
      width: Shape.z(20),
      height: Shape.z(34),
      child: Align(
        alignment: Alignment.centerRight,
        child: Container(
          width: easeGripWide,
          height: Shape.z(34),
          decoration: BoxDecoration(
            color: h ? Grey.g56 : Grey.g38,
            borderRadius: BorderRadius.horizontal(left: Shape.r(4)),
          ),
          child: CustomPaint(
            painter: Draw(
              (cv, s) => drawEaseChevron(cv, s, h ? Grey.g95 : Grey.g76, !open),
              (h, open),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The shelf of easings.
/// The saved easings come first, followed by an empty slot for the next one. Below a divider are the easings from the
/// project and from the shelves/ease folder, so a file put there appears as one more tile.
/// Clicking a tile replaces the whole easing on the keyframe interval, so the user can try one after another.
/// Dropping a card on the shelf saves it, and so does clicking the empty slot, which saves the current easing
/// as an empty swatch in Photoshop's Swatches panel takes the current colour.
/// A saved tile is removed with its x button.
class EaseShelf extends StatelessWidget {
  const EaseShelf({
    super.key,
    required this.now,
    required this.ways,
    required this.columns,
    required this.pitch,
    required this.side,
    required this.onPick,
    required this.onKeep,
    required this.onForget,
    required this.ws,
  });

  /// The easing on the keyframe interval, as its name string.
  final String now;

  /// The easings from the project and the shelves/ease folder.
  final List<Ease> ways;

  final int columns;
  final double pitch, side;
  final WorkspaceController ws;
  final ValueChanged<Ease> onPick, onForget;

  /// Called with the index of a dropped card, or a negative number to save all the cards.
  final ValueChanged<int> onKeep;

  @override
  Widget build(BuildContext context) {
    final kept = easeKept();
    final keptSet = kept.toSet();
    _tiles.removeWhere((k, _) => !keptSet.contains(k));
    final across = SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: columns,
      mainAxisExtent: pitch,
    );
    Widget tile(Ease e, Key key) => EasingPresetTile(
      e,
      key: key,
      on: said(e) == now,
      side: side,
      onTap: () => said(e) == now ? null : onPick(e),
    );
    return DragTarget<int>(
      onAcceptWithDetails: (d) => onKeep(d.data),
      builder: (_, hot, _) => DecoratedBox(
        decoration: BoxDecoration(
          color: WindowTokens.card,
          border: hot.isEmpty
              ? Border(left: BorderSide(color: Grey.g38))
              : WindowTokens.chosen,
        ),
        child: CustomScrollView(
          slivers: [
            SliverGrid.builder(
              gridDelegate: across,
              itemCount: kept.length + 1,
              itemBuilder: (_, i) => i == kept.length
                  ? Pressable(
                      key: const ValueKey('ease.shelf.slot'),
                      onTap: () => onKeep(-1),
                      builder: (_, h) => Center(
                        child: EaseSlot(
                          side: side,
                          ink: h ? Grey.g76 : Grey.g38,
                        ),
                      ),
                    )
                  : EaseHoverBox(
                      builder: (_, h) {
                        final e = _tiles[kept[i]] ??= easeCardFor(ws, kept[i]);
                        return Stack(
                          children: [
                            Positioned.fill(
                              child: tile(e, ValueKey('ease.kept.${kept[i]}')),
                            ),
                            if (h)
                              Positioned(
                                right: 0,
                                top: 0,
                                child: EaseOff(
                                  key: ValueKey('ease.forget.${kept[i]}'),
                                  onTap: () => onForget(e),
                                ),
                              ),
                          ],
                        );
                      },
                    ).withHints(const [
                      ActionHint.lmb('apply'),
                      ActionHint.drag('place'),
                    ]),
            ),
            SliverToBoxAdapter(
              child: Container(
                height: 1,
                margin: EdgeInsets.symmetric(
                  vertical: Shape.s(3),
                  horizontal: Shape.s(4),
                ),
                color: Grey.g38,
              ),
            ),
            SliverGrid.builder(
              gridDelegate: across,
              itemCount: ways.length,
              itemBuilder: (_, i) =>
                  tile(ways[i], ValueKey('ease.${ways[i].name}')),
            ),
          ],
        ),
      ),
    );
  }
}
