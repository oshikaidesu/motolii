// The shelves' shared tile and grid layout.
import 'package:motolii/workspace/dock/common/tile_moving.dart';
import 'package:motolii/workspace/dock/common/shelf_looks.dart';
import 'package:motolii/skin/window_tokens.dart';

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart' show ActionHint;
import 'package:motolii/widgets/primitives/grid_columns.dart';
import 'package:motolii/widgets/primitives/tile_loading.dart';
import 'package:motolii/workspace/dock/common/tile_hover.dart';
import 'package:motolii/workspace/dock/common/tile_colors.dart';
import 'package:motolii/workspace/state/media/shelf_reads.dart' show ShelfItem;

/// One shelf item, drawn in the form its shelf's [look] names, or as a row when [list] is true.
class ShelfTile extends StatelessWidget {
  const ShelfTile(
    this.item,
    this.look, {
    super.key,
    this.list = false,
    this.small = false,
    this.loading = false,
    this.art,
    this.says,
    this.picked = false,
    this.lit = false,
    this.over,
    this.after,
    this.marks = const [],
    this.naming,
    this.ink,
    this.bold = false,
    this.indent = 0,
    this.picks = true,
    this.onTap,
    this.onApply,
    this.onMenu,
    this.onHover,
    this.onMove,
    this.hints,
  });

  /// The name bar's height under a picture.
  static const bar = 17.0;
  final ShelfItem item;
  final ShelfLook look;
  final bool list, small, loading, picked, lit, bold, picks;
  final Widget Function(bool hover)? art;
  final String? says;
  final List<Widget> Function(bool hover)? over, after;
  final List<Widget> marks;

  /// Shown in place of the name while the name is being edited.
  final Widget? naming;
  final Color? ink;
  final double indent;
  final VoidCallback? onTap;

  /// Called on a double-click, or when the tile is dragged to the preview and dropped.
  final VoidCallback? onApply;

  /// [onMenu] is called on a right-click with the position on the screen.
  /// [onMove] is called as the pointer moves with the position inside the tile.
  final ValueChanged<Offset>? onMenu, onMove;
  final ValueChanged<bool>? onHover;
  final List<ActionHint>? hints;

  @override
  Widget build(BuildContext context) => DockHover(
    onTap: onTap,
    onDoubleTap: onApply,
    picks: picks,
    onHover: onHover,
    onMenu: onMenu,
    onMove: onMove,
    hints: hints,
    builder: (context, h) => switch (look.form) {
      ShelfForm.words => list ? _wordsRow(h) : _wordsCard(h),
      _ when list => _row(h),
      ShelfForm.under => _under(h),
    },
  );

  // Play all animated tiles while visible on screen so motion effects and
  // expressions show their movement immediately (hovered/picked tiles boost to
  // 12 fps; background tiles run staggered at 6 fps and pause while scrolling).
  Widget? _image(bool h) =>
      item.picture.isEmpty ? null : TileMoving(item.picture, playing: true);

  Widget _box({
    double? height,
    required EdgeInsetsGeometry padding,
    AlignmentGeometry? alignment,
    required Color color,
    required Widget child,
  }) => look.eased
      ? AnimatedContainer(
          duration: Motion.dur,
          curve: Motion.ease,
          height: height,
          padding: padding,
          alignment: alignment,
          color: color,
          child: child,
        )
      : Container(
          height: height,
          padding: padding,
          alignment: alignment,
          color: color,
          child: child,
        );

  Widget _under(bool h) {
    final round = Shape.round(WindowTokens.chipRadius);
    return Stack(
      children: [
        // Compact card: tight 16:9 image with a slim name bar underneath.
        ClipRRect(
          borderRadius: round,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AspectRatio(
                aspectRatio: look.aspect,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ColoredBox(color: WindowTokens.well),
                    art?.call(h) ??
                        _image(h) ??
                        (loading
                            ? const TileLoading()
                            : ColoredBox(
                                color: WindowTokens.card,
                                child: Center(
                                  child: Text(
                                    item.name.isNotEmpty
                                        ? item.name[0].toUpperCase()
                                        : '',
                                    style: TextStyles.title(Grey.g38),
                                  ),
                                ),
                              )),
                    ...?over?.call(h),
                  ],
                ),
              ),
              if (!small)
                _box(
                  height: Shape.z(bar),
                  padding: EdgeInsets.symmetric(horizontal: Shape.s(4)),
                  alignment: Alignment.centerLeft,
                  color: dockFill(picked, h, WindowTokens.card),
                  child:
                      naming ??
                      Text(
                        item.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.name(
                          dockInk(picked, ink ?? (h ? Grey.g95 : Grey.g76)),
                          9.5,
                          bold ? FontWeight.w600 : FontWeight.w400,
                          1.2,
                        ),
                      ),
                ),
            ],
          ),
        ),
        if (lit || picked || h)
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedContainer(
                duration: Motion.dur,
                curve: Motion.ease,
                decoration: BoxDecoration(
                  borderRadius: round,
                  border: Border.all(
                    color: lit || picked ? WindowTokens.accentInk : Grey.g38,
                    width: lit || picked ? 2 : 1,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _row(bool h) {
    final name =
        naming ??
        Text(
          item.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyles.name(dockInk(picked, ink)),
        );
    return _box(
      height: Shape.z(look.row),
      padding: EdgeInsets.only(
        left: Shape.s(4) + indent,
        right: WindowTokens.inset,
      ),
      color: dockFill(picked, h),
      child: Row(
        children: [
          SizedBox(
            width: Shape.z(look.rowArt.width),
            height: Shape.z(look.rowArt.height),
            child: Stack(
              fit: StackFit.expand,
              children: [
                art?.call(h) ??
                    _image(h) ??
                    (loading
                        ? const TileLoading()
                        : ColoredBox(
                            color: WindowTokens.card,
                            child: Center(
                              child: Text(
                                item.name.isNotEmpty ? item.name[0] : '',
                                style: TextStyles.micro(Grey.g38),
                              ),
                            ),
                          )),
              ],
            ),
          ),
          SizedBox(width: Shape.s(look.rowGap)),
          Expanded(
            child: switch (says) {
              null => name,
              final said => Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  name,
                  SizedBox(height: Shape.s(4)),
                  Text(
                    said,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.label(dockInk(picked, Grey.g63)),
                  ),
                ],
              ),
            },
          ),
          ...?after?.call(h),
        ],
      ),
    );
  }

  Widget _sample(bool h) =>
      art?.call(h) ??
      Text(
        item.name,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.fade,
        style: TextStyles.name(dockInk(picked, Grey.g95)),
      );

  Widget _caption() => Row(
    children: [
      Flexible(
        child:
            naming ??
            Text(
              says ?? item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.label(dockInk(picked, Grey.g76)),
            ),
      ),
      ...marks,
    ],
  );

  Widget _wordsRow(bool h) => _box(
    height: Shape.z(look.row),
    padding: EdgeInsets.only(left: WindowTokens.inset, right: Shape.s(4)),
    color: dockFill(picked, h, WindowTokens.card),
    child: Row(
      children: [
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sample(h),
              SizedBox(height: Shape.s(5)),
              _caption(),
            ],
          ),
        ),
        ...?after?.call(h),
      ],
    ),
  );

  /// The wide form: a card with the sample large enough to judge the face, what it is under it.
  Widget _wordsCard(bool h) => _box(
    height: switch (look.height) {
      final x? => Shape.z(x),
      null => null,
    },
    padding: EdgeInsets.fromLTRB(
      WindowTokens.inset,
      Shape.s(8),
      Shape.s(4),
      Shape.s(8),
    ),
    color: dockFill(picked, h, WindowTokens.card),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(children: [const Spacer(), ...?after?.call(h)]),
        const Spacer(),
        _sample(h),
        const Spacer(),
        _caption(),
      ],
    ),
  );
}

/// The shelves' shared layout: [count] tiles, as many across as fit (gridColumns, gridCellWidth) or [cols], then [footer].
/// Only the tiles in view are built, using Flutter's lazy grid. A Wrap built all 1,293 effects each time the shelf opened.
/// - [list]: the same grid one column wide, each row as high as the look's row.
/// - [small]: the tiles are their images alone.
/// - [shrinkWrap]: only as high as its content, for use inside another list that does the scrolling.
/// - [pad]: the space around the tiles. If null, only the look's top space is used.
class ShelfGrid extends StatefulWidget {
  const ShelfGrid(
    this.look, {
    super.key,
    required this.count,
    required this.tile,
    this.list = false,
    this.small = false,
    this.cols,
    this.shrinkWrap = false,
    this.pad,
    this.footer,
  });
  final ShelfLook look;
  final int count;
  final Widget Function(int i) tile;
  final bool list, small, shrinkWrap;
  final int? cols;
  final EdgeInsets? pad;
  final Widget? footer;

  @override
  State<ShelfGrid> createState() => _ShelfGridState();
}

class _ShelfGridState extends State<ShelfGrid> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final look = widget.look,
          list = widget.list,
          small = widget.small,
          shrinkWrap = widget.shrinkWrap;
      final tiled = !list && !small;
      final gap = tiled ? 3.0 : WindowTokens.gutter;
      final round =
          widget.pad ??
          (list
              ? EdgeInsets.only(top: look.top)
              : EdgeInsets.fromLTRB(
                  Shape.s(4),
                  look.top,
                  Shape.s(4),
                  WindowTokens.inset,
                ));
      final wide = box.maxWidth - round.horizontal;
      final effectiveMin = look.cell >= 130 ? 1 : look.min;
      final across = list
          ? 1
          : widget.cols ??
                gridColumns(
                  wide,
                  look.sized ? Shape.z(look.cell) : look.cell,
                  gap: gap,
                  min: effectiveMin,
                );
      final view = CustomScrollView(
        controller: shrinkWrap ? null : _scroll,
        primary: false,
        shrinkWrap: shrinkWrap,
        physics: shrinkWrap ? const NeverScrollableScrollPhysics() : null,
        slivers: [
          SliverPadding(
            padding: round,
            sliver: SliverGrid.builder(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: across,
                crossAxisSpacing: gap,
                mainAxisSpacing: gap,
                mainAxisExtent: list
                    ? Shape.z(look.row)
                    : switch (look.height) {
                        final x? => Shape.z(x),
                        null =>
                          gridCellWidth(wide, across, gap: gap) / look.aspect +
                              (small ? 0 : Shape.z(ShelfTile.bar)),
                      },
              ),
              itemCount: widget.count,
              itemBuilder: (context, i) => widget.tile(i),
            ),
          ),
          if (widget.footer case final f?) SliverToBoxAdapter(child: f),
        ],
      );
      return shrinkWrap ? view : RawScrollbar(controller: _scroll, child: view);
    },
  );
}
