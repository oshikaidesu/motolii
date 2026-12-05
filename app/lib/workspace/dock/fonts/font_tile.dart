// One font on the Fonts shelf, set in its own face.
import 'package:motolii/workspace/shelf/shelf_looks.dart';

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Chip, ChipLook;
import 'package:motolii/widgets/font_files.dart';
import 'package:motolii/widgets/tile_loading.dart';
import 'package:motolii/workspace/dock/common/star_button.dart';
import 'package:motolii/workspace/dock/fonts/font_commands.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/shelf/shelf_tile.dart';
import 'package:motolii/workspace/state/media/shelf_reads.dart' show ShelfItem;
import 'package:motolii/workspace/shelf/tile_colors.dart';
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/layers/layer_reads.dart' show layerWord;

/// The text style that sets text in the font [f], from its file: the file name is often not the family name
/// (Songti.ttc is "Songti SC"), and the regular face of a family is not always the face the stage sets, so the file
/// shows the row in the face the stage will use. The family name serves until the file is read.
TextStyle fontFaceStyle(FontFile f, double size, Color c) => TextStyle(
  fontFamily: f.path == null ? f.family : fontFileFamily(f.path!),
  fontFamilyFallback: [f.family, '.AppleSystemUIFont'],
  fontSize: size,
  color: TextStyles.ink(c),
  height: 1.1,
  decoration: TextDecoration.none,
);

/// One font as a tile of the Fonts shelf: a row (narrow) or a card (wide), its sample set in its own face.
Widget fontTile(
  FontFile f,
  ShelfContext c,
  FontsController controller, {
  required bool list,
  String? usedBy,
  Widget? naming,
  ValueChanged<Offset>? onMenu,
}) {
  final commands = FontCommands(c, controller);
  final sel = c.sel == f.family, star = c.starred(f.family);
  final tags = f.script ?? controller.tagsOf(f, c.ws).take(2).join(' ');
  final activeLayer = c.ws.layer;
  final onText = activeLayer != null && activeLayer.kind == LayerKind.text;
  final liveText = onText
      ? layerWord(
          c.ws,
          activeLayer.id,
          'text',
        ).replaceAll(RegExp(r'\s+'), ' ').trim()
      : '';
  final listSample = liveText.isNotEmpty
      ? liveText
      : (f.sample ?? fontSampleLine);
  final cardSample = liveText.isNotEmpty ? liveText : (f.sample ?? 'Motion');
  final faceStyle = fontFaceStyle(f, list ? 17 : 28, dockInk(sel, Grey.g95));
  final loadingFont = f.path != null && isFontLoading(f.path!);
  return ShelfTile(
    ShelfItem(f.family, f.family, label: f.script ?? '', about: f.sample ?? ''),
    shelfLooks['Fonts']!,
    list: list,
    picked: sel,
    picks: false,
    naming: naming,
    onMenu: onMenu,
    // Single-click applies immediately on a text layer; when no text layer is selected,
    // double-click or drag-to-stage places a new text layer in this font.
    onApply: onText ? null : () => commands.setFont(f),
    onTap: () {
      c.pick(f.family);
      if (onText) {
        commands.setFont(f);
      } else {
        commands.toRole(f);
      }
    },
    art: (_) {
      final sample = list
          ? FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(listSample, maxLines: 1, style: faceStyle),
            )
          : Text(
              cardSample,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.fade,
              style: faceStyle,
            );
      return loadingFont ? Opacity(opacity: 0.45, child: sample) : sample;
    },
    says: '${f.family}  ·  $tags',
    marks: [
      if (loadingFont) ...[
        SizedBox(width: Shape.s(6)),
        SizedBox(
          width: Shape.z(22),
          height: Shape.z(5),
          child: ClipRRect(
            borderRadius: Shape.round(2.5),
            child: const TileLoading(),
          ),
        ),
      ],
      if (usedBy case final u?) ...[
        SizedBox(width: Shape.s(6)),
        Chip(label: u, look: ChipLook.tag(sel ? null : WindowTokens.toneText)),
      ],
    ],
    after: (h) => [
      if (star || h || sel)
        StarButton(
          on: star,
          ink: sel ? WindowTokens.onAccent : null,
          onTap: () => c.star(f.family),
        )
      else
        SizedBox(
          width: list ? Shape.s(20) : null,
          height: list ? null : Shape.s(20),
        ),
    ],
  );
}
