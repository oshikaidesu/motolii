// One font on the Fonts shelf, set in its own face.
import 'package:motolii/workspace/shelf/shelf_looks.dart';

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/controls.dart' show Chip, ChipLook;
import 'package:motolii/widgets/font_files.dart';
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

/// Native script sample text so CJK / non-Latin fonts show their own language instead of English.
String nativeFontSample(FontFile f, Set<String> tags, {required bool list}) {
  final fam = f.family.toLowerCase();
  bool hasAny(Iterable<String> keys) =>
      keys.any((k) => tags.contains(k) || fam.contains(k));
  if (hasAny(const [
    'japanese',
    'hiragino',
    'mincho',
    'gothic',
    'meiryo',
    'yugothic',
    'yumincho',
    'kaisei',
    'shippori',
    'kaku',
    'maru',
    'jp',
  ])) {
    return list ? 'あいうえお 漢字とかな Aa 123' : 'あア永 Aa';
  }
  if (hasAny(const [
    'korean',
    'hangul',
    'apple sd gothic',
    'nanum',
    'malgun',
  ])) {
    return list ? '가나다라마바사 한글 Aa 123' : '가나 Aa';
  }
  if (hasAny(const [
    'chinese',
    'pingfang',
    'songti',
    'heiti',
    'kaiti',
    'sc',
    'tc',
    'han',
  ])) {
    return list ? '永和九年 漢字排版 Aa 123' : '永字 Aa';
  }
  if (tags.contains('arabic')) return list ? 'أبجد هوز حطي كلمن' : 'أبجد';
  if (tags.contains('thai')) return list ? 'กขคฆง ภาษาไทย 123' : 'ภาษาไทย';
  if (tags.contains('russian') || tags.contains('cyrillic')) {
    return list ? 'Съешь ещё этих мягких' : 'АбВг';
  }
  if (tags.contains('greek')) return list ? 'ΑΒΓΔΕΖ αβγδεζ 123' : 'ΑβΓδ';
  if (tags.contains('hebrew')) return list ? 'דג סקרן שט בים' : 'אבגד';
  return f.sample ?? (list ? fontSampleLine : 'Motion');
}

/// Short 2-character badge glyph for a font footer preview.
String nativeFontBadge(FontFile f, Set<String> tags) {
  final fam = f.family.toLowerCase();
  if (tags.contains('japanese') ||
      fam.contains('hiragino') ||
      fam.contains('mincho') ||
      fam.contains('gothic') ||
      fam.contains('kaisei')) {
    return 'あア';
  }
  if (tags.contains('korean')) return '가나';
  if (tags.contains('chinese')) return '永字';
  return 'Aa';
}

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
  final tagSet = controller.tagsOf(f, c.ws);
  final tags = f.script ?? tagSet.take(2).join(' ');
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
      : nativeFontSample(f, tagSet, list: true);
  final cardSample = liveText.isNotEmpty
      ? liveText
      : nativeFontSample(f, tagSet, list: false);
  return RepaintBoundary(
    child: ShelfTile(
      ShelfItem(
        f.family,
        f.family,
        label: f.script ?? '',
        about: f.sample ?? '',
      ),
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
      art: (_) => _FontSample(
        font: f,
        text: list ? listSample : cardSample,
        size: list ? 17 : 28,
        color: dockInk(sel, Grey.g95),
        list: list,
      ),
      says: '${f.family}  ·  $tags',
      marks: [
        if (usedBy case final u?) ...[
          SizedBox(width: Shape.s(6)),
          Chip(
            label: u,
            look: ChipLook.tag(sel ? null : WindowTokens.toneText),
          ),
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
    ),
  );
}

/// Renders one font sample and only listens to [fontFilesReady] until its own file settles,
/// preventing font-load completions from rebuilding the entire FontsShelf during scrolling.
class _FontSample extends StatefulWidget {
  const _FontSample({
    required this.font,
    required this.text,
    required this.size,
    required this.color,
    required this.list,
  });
  final FontFile font;
  final String text;
  final double size;
  final Color color;
  final bool list;

  @override
  State<_FontSample> createState() => _FontSampleState();
}

class _FontSampleState extends State<_FontSample> {
  bool _listening = false;

  void _syncListener() {
    final path = widget.font.path ?? '';
    final need = path.isNotEmpty && !isFontSettled(path);
    if (need == _listening) return;
    _listening = need;
    if (need) {
      fontFilesReady.addListener(_onReady);
    } else {
      fontFilesReady.removeListener(_onReady);
    }
  }

  void _onReady() {
    final path = widget.font.path ?? '';
    if (!isFontSettled(path)) return;
    _syncListener();
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _syncListener();
  }

  @override
  void didUpdateWidget(_FontSample old) {
    super.didUpdateWidget(old);
    if (old.font.path != widget.font.path) _syncListener();
  }

  @override
  void dispose() {
    if (_listening) fontFilesReady.removeListener(_onReady);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final style = fontFaceStyle(widget.font, widget.size, widget.color);
    _syncListener();
    final loading =
        widget.font.path != null && isFontLoading(widget.font.path!);
    final sample = widget.list
        ? FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(widget.text, maxLines: 1, style: style),
          )
        : Text(
            widget.text,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.fade,
            style: style,
          );
    return loading ? Opacity(opacity: 0.45, child: sample) : sample;
  }
}
