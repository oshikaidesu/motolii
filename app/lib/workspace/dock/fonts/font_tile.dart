// One font on the Fonts shelf, set in its own face with engine-authoritative specimens and scroll-deferred loading.
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Chip, ChipLook;
import 'package:motolii/widgets/painting/font_files.dart';
import 'package:motolii/workspace/dock/common/star_button.dart';
import 'package:motolii/workspace/dock/fonts/font_commands.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/shelf_looks.dart';
import 'package:motolii/workspace/dock/common/shelf_tile.dart';
import 'package:motolii/workspace/dock/common/tile_colors.dart';
import 'package:motolii/workspace/state/media/shelf_reads.dart' show ShelfItem;

/// The text style that sets text in the font [f], from its file.
/// When [deferLoad] is true (during fast scrolling), avoids queuing new disk reads.
TextStyle fontFaceStyle(
  FontFile f,
  double size,
  Color c, {
  bool deferLoad = false,
}) => TextStyle(
  fontFamily: f.path == null
      ? f.family
      : (fontFileFamily(f.path!, deferLoad: deferLoad) ?? f.family),
  fontFamilyFallback: [
    f.family,
    TextStyles.sans,
    'Noto Sans JP',
    '.AppleSystemUIFont',
  ],
  fontSize: size,
  color: TextStyles.ink(c),
  height: 1.15,
  decoration: TextDecoration.none,
);

/// Short specimen derived from a script's full sample line for compact cards and map cells.
String _shortSample(String sample) {
  final trimmed = sample.trim();
  if (trimmed.isEmpty) return trimmed;
  final words = trimmed.split(RegExp(r'\s+'));
  if (words.length >= 2) {
    final pair = '${words[0]} ${words[1]}';
    return pair.runes.length <= 14 ? pair : words[0];
  }
  final runes = trimmed.runes.take(6).toList();
  return String.fromCharCodes(runes);
}

/// Native script sample text based strictly on engine-detected [FontFile.script] and [FontFile.sample].
String nativeFontSample(FontFile f, Set<String> tags, {required bool list}) {
  if (f.script == 'Japanese') {
    return list ? 'あア永 表現 Aa 12' : 'あア永';
  }
  final sample = f.sample;
  if (sample != null && sample.isNotEmpty) {
    return list ? sample : _shortSample(sample);
  }
  return list ? fontSampleLine : 'Motion';
}

/// Dedicated character-class specimen shown on every row while editing a composite font slot.
String? slotFontSample(String? charClass, {required bool list}) =>
    switch (charClass) {
      'kanji' => list ? '表現設計 永' : '表現設計',
      'hiragana' => list ? 'あいうえお とかな' : 'あいうえお',
      'katakana' => list ? 'モーション カタカナ' : 'モーション',
      'latin' => list ? 'Aa Bb Motolii' : 'Aa Bb',
      'digit' => list ? '0123456789 24:00' : '012345',
      _ => null,
    };

/// Zoom factor for Fonts shelf specimens derived from [ShelfMemory.fxTileSize]
/// (50..180, default 76 -> 1.0x).
double fontZoomScale(double tileSize) {
  final clamped = tileSize.clamp(50.0, 180.0);
  if (clamped <= 76.0) {
    return 1.0 - ((76.0 - clamped) / 26.0) * 0.22;
  }
  return 1.0 + ((clamped - 76.0) / 104.0) * 0.85;
}

/// Builds the zoomed [ShelfLook] for the Fonts shelf without altering default metrics at 76px.
ShelfLook fontShelfLook(double tileSize) {
  final base = shelfLooks['Fonts']!;
  final s = fontZoomScale(tileSize);
  if ((s - 1.0).abs() < 0.001) return base;
  final rowScale = 0.35 + 0.65 * s;
  return ShelfLook(
    base.form,
    cell: (base.cell * (0.4 + 0.6 * s)).roundToDouble(),
    sized: base.sized,
    min: base.min,
    aspect: base.aspect,
    height: ((base.height ?? 96) * rowScale).roundToDouble(),
    row: (base.row * rowScale).roundToDouble(),
    rowArt: base.rowArt,
    rowGap: base.rowGap,
    top: base.top,
    eased: base.eased,
  );
}

/// One font as a tile of the Fonts shelf: a row (narrow) or a card (wide), its sample set in its own face.
Widget fontTile(
  FontFile f,
  ShelfContext c,
  FontsController controller, {
  required bool list,
  required FontCommands commands,
  required bool onText,
  required bool picked,
  ShelfLook? look,
  double zoomScale = 1.0,
  String? activeClass,
  String liveText = '',
  bool previewLayerText = false,
  List<String> slotMarks = const [],
  String? usedBy,
  Widget? naming,
  ValueChanged<Offset>? onMenu,
}) {
  final star = c.starred(f.family);
  final tagSet = controller.tagsOf(f, c.ws);
  final meta = f.script ?? displayFontMetaTags(tagSet).join(' ');
  final sampleText =
      slotFontSample(activeClass, list: list) ??
      (previewLayerText && liveText.isNotEmpty
          ? liveText
          : nativeFontSample(f, tagSet, list: list));
  final sampleSize = (list ? 16.0 : 26.0) * zoomScale;

  return RepaintBoundary(
    child: ShelfTile(
      ShelfItem(
        f.family,
        f.family,
        label: f.script ?? '',
        about: f.sample ?? '',
      ),
      look ?? shelfLooks['Fonts']!,
      list: list,
      picked: picked,
      picks: false,
      naming: naming,
      onMenu: onMenu,
      // Single-click applies on a text layer (or assigns a pending composite slot);
      // otherwise selects for footer preview and double-click places a new text layer.
      onApply:
          onText ||
              (activeClass != null && activeClass.isNotEmpty) ||
              f.path == null
          ? null
          : () => commands.addIn(f.path!),
      onTap: () {
        c.pick(f.family);
        if (onText || (activeClass != null && activeClass.isNotEmpty)) {
          commands.setFont(f);
        }
      },
      art: (_) => _FontSample(
        font: f,
        text: sampleText,
        size: sampleSize,
        color: dockInk(picked, Grey.g95),
      ),
      says: meta.isEmpty ? f.family : '${f.family}  ·  $meta',
      marks: [
        for (final slotLabel in slotMarks) ...[
          SizedBox(width: Shape.s(4)),
          Chip(
            label: slotLabel,
            look: ChipLook.tag(
              picked ? WindowTokens.onAccent : WindowTokens.accentInk,
            ),
          ),
        ],
        if (usedBy != null && slotMarks.isEmpty) ...[
          SizedBox(width: Shape.s(6)),
          Chip(
            label: usedBy,
            look: ChipLook.tag(
              picked ? WindowTokens.onAccent : WindowTokens.toneText,
            ),
          ),
        ],
      ],
      after: (h) => [
        if (star || h || picked)
          StarButton(
            on: star,
            ink: picked ? WindowTokens.onAccent : null,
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

/// Renders one font sample in a single layout pass, deferring disk loads during fast scroll
/// and cancelling queued loads when scrolled off-screen.
class _FontSample extends StatefulWidget {
  const _FontSample({
    required this.font,
    required this.text,
    required this.size,
    required this.color,
  });
  final FontFile font;
  final String text;
  final double size;
  final Color color;

  @override
  State<_FontSample> createState() => _FontSampleState();
}

class _FontSampleState extends State<_FontSample> {
  bool _listening = false;
  ValueListenable<bool>? _scrolling;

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

  void _watchScrollEnd(BuildContext context) {
    final next = Scrollable.maybeOf(context)?.position.isScrollingNotifier;
    if (identical(_scrolling, next)) return;
    _scrolling?.removeListener(_onScrollChanged);
    _scrolling = next;
    _scrolling?.addListener(_onScrollChanged);
  }

  void _clearScrollWatch() {
    _scrolling?.removeListener(_onScrollChanged);
    _scrolling = null;
  }

  void _onScrollChanged() {
    if (_scrolling?.value == false && mounted) {
      _clearScrollWatch();
      setState(() {});
    }
  }

  void _onReady() {
    final path = widget.font.path ?? '';
    if (!isFontSettled(path)) return;
    _syncListener();
    _clearScrollWatch();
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
    if (old.font.path != widget.font.path) {
      final oldPath = old.font.path ?? '';
      if (oldPath.isNotEmpty) cancelQueuedFontFile(oldPath);
      _clearScrollWatch();
      _syncListener();
    }
  }

  @override
  void dispose() {
    if (_listening) fontFilesReady.removeListener(_onReady);
    _clearScrollWatch();
    final path = widget.font.path ?? '';
    if (path.isNotEmpty) cancelQueuedFontFile(path);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final path = widget.font.path ?? '';
    final defer =
        path.isNotEmpty &&
        !isFontSettled(path) &&
        Scrollable.recommendDeferredLoadingForContext(context);
    if (defer) {
      _watchScrollEnd(context);
    } else {
      _clearScrollWatch();
    }
    final style = fontFaceStyle(
      widget.font,
      widget.size,
      widget.color,
      deferLoad: defer,
    );
    _syncListener();
    final loading = path.isNotEmpty && isFontLoading(path);
    final sample = Text(
      widget.text,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.fade,
      style: style,
    );
    return loading ? Opacity(opacity: 0.45, child: sample) : sample;
  }
}
