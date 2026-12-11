// What a shelf shows when it has nothing to show.
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/controls.dart' show Chip, ChipLook;
import 'package:motolii/widgets/primitives/tile_loading.dart';

/// What a shelf shows when loading, when the search finds nothing, or when the shelf is empty.
class EmptyShelf extends StatelessWidget {
  const EmptyShelf(
    this.query, {
    super.key,
    this.said,
    this.loading = false,
    this.actionLabel,
    this.onAction,
  });
  final String query;

  /// Shown instead of the default message when nothing is typed or while loading.
  final String? said;

  /// True while the shelf's folder or index is still being read in the background.
  final bool loading;

  /// Optional recovery action button (e.g. "Clear search" or "Show all").
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final searching = query.isNotEmpty;
    return Padding(
      padding: EdgeInsets.all(Shape.s(28)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (loading)
            SizedBox(
              width: Shape.z(72),
              height: Shape.z(4),
              child: ClipRRect(
                borderRadius: Shape.round(2),
                child: const TileLoading(),
              ),
            )
          else
            Glyph(
              searching ? AppGlyphs.search : AppGlyphs.folder,
              size: Shape.z(24),
              color: Grey.g44,
            ),
          SizedBox(height: Shape.s(10)),
          if (loading)
            Text(
              said ?? 'Loading…',
              textAlign: TextAlign.center,
              style: TextStyles.label(Grey.g63),
            )
          else if (said != null || !searching)
            Text(
              said ?? 'Empty',
              textAlign: TextAlign.center,
              style: TextStyles.label(Grey.g63),
            )
          else
            Text.rich(
              TextSpan(
                style: TextStyles.label(Grey.g63),
                children: [
                  const TextSpan(text: 'Nothing matches '),
                  TextSpan(
                    text: '”$query”',
                    style: TextStyles.label(WindowTokens.accentInk),
                  ),
                ],
              ),
              textAlign: TextAlign.center,
            ),
          if (!loading && onAction != null) ...[
            SizedBox(height: Shape.s(12)),
            Chip(
              label: actionLabel ?? (searching ? 'Clear search' : 'Show all'),
              look: ChipLook.tool,
              onTap: onAction,
            ),
          ],
        ],
      ),
    );
  }
}
