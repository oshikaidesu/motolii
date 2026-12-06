// One file or folder in the Media shelf's contents: its picture and its tile.
import 'package:motolii/workspace/shelf/shelf_looks.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/disk.dart' show imageFile, readTextFileAsync;
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/widgets/glyphs.dart' show Glyph;
import 'package:motolii/widgets/controls.dart' show Chip, ChipLook, Pressable;
import 'package:motolii/widgets/tile_loading.dart';
import 'package:motolii/workspace/dock/media/file_node.dart';
import 'package:motolii/workspace/dock/media/folder_navigation.dart';
import 'package:motolii/workspace/dock/media/media_commands.dart';
import 'package:motolii/workspace/dock/media/media_controller.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/shelf/shelf_tile.dart';
import 'package:motolii/workspace/state/media/shelf_reads.dart' show ShelfItem;
import 'package:motolii/workspace/shelf/tile_colors.dart';

/// A file's thumbnail if it is media, otherwise a flat tile with its kind's mark.
class FileArt extends StatefulWidget {
  /// The picture of the file [n].
  const FileArt(this.n, this.media, {super.key, this.step = 0});

  /// The file or folder shown.
  final FileNode n;

  /// Asks the engine for a video's thumbnails.
  final MediaController media;

  /// For a video, which of eight thumbnails to show.
  final int step;

  @override
  State<FileArt> createState() => _FileArtState();
}

class _FileArtState extends State<FileArt> {
  Future<String?>? _thumbFuture;
  Future<String?>? _svgFuture;
  String? _lastThumbPath;
  bool _everPainted = false;

  void _refreshFutures({bool reset = false}) {
    final n = widget.n;
    if (reset) {
      _lastThumbPath = null;
      _everPainted = false;
    }
    if (n.disk && n.g == AppGlyphs.video) {
      final fut = widget.media.thumbnailAt(n.id, widget.step, 8);
      _thumbFuture = fut;
      fut.then((path) {
        if (mounted && identical(_thumbFuture, fut) && path != null) {
          _lastThumbPath = path;
        }
      });
      _svgFuture = null;
    } else if (n.disk &&
        n.g == AppGlyphs.image &&
        n.id.toLowerCase().endsWith('.svg')) {
      _svgFuture = readTextFileAsync(n.id);
      _thumbFuture = null;
    } else {
      _thumbFuture = null;
      _svgFuture = null;
    }
  }

  @override
  void initState() {
    super.initState();
    _refreshFutures(reset: true);
  }

  @override
  void didUpdateWidget(FileArt oldWidget) {
    super.didUpdateWidget(oldWidget);
    final fileChanged =
        oldWidget.n.id != widget.n.id ||
        oldWidget.n.g != widget.n.g ||
        oldWidget.n.disk != widget.n.disk ||
        !identical(oldWidget.media, widget.media);
    if (fileChanged || oldWidget.step != widget.step) {
      _refreshFutures(reset: fileChanged);
    }
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.n;
    if (n.disk && (n.g == AppGlyphs.video || n.g == AppGlyphs.image)) {
      // A video shows a thumbnail made by the engine and a photo is read by Flutter. Other files get a flat tile.
      final flat = Container(
        color: WindowTokens.well,
        alignment: Alignment.center,
        child: dockBadge(n.g, Grey.g63, size: Shape.z(26)),
      );
      if (n.g == AppGlyphs.video) {
        return FutureBuilder<String?>(
          future: _thumbFuture,
          builder: (context, made) {
            final path = made.data ?? _lastThumbPath;
            if (path == null) {
              if (made.connectionState != ConnectionState.done) {
                return const TileLoading(glyph: AppGlyphs.video, glyphSize: 26);
              }
              return flat;
            }
            return ColoredBox(
              color: WindowTokens.well,
              child: Image(
                image: imageFile(path, cacheWidth: 240),
                fit: BoxFit.contain,
                gaplessPlayback: true,
                filterQuality: FilterQuality.low,
                frameBuilder: (_, child, frame, wasSync) {
                  if (wasSync || frame != null) {
                    _everPainted = true;
                    return child;
                  }
                  return _everPainted
                      ? child
                      : const TileLoading(
                          glyph: AppGlyphs.video,
                          glyphSize: 26,
                        );
                },
              ),
            );
          },
        );
      }
      if (n.id.toLowerCase().endsWith('.svg')) {
        return FutureBuilder<String?>(
          future: _svgFuture,
          builder: (context, snap) {
            final svg = snap.data;
            if (svg != null && svg.trim().isNotEmpty) {
              return ColoredBox(
                color: WindowTokens.well,
                child: Padding(
                  padding: EdgeInsets.all(Shape.s(6)),
                  child: SvgPicture.string(svg, fit: BoxFit.contain),
                ),
              );
            }
            return flat;
          },
        );
      }
      final photo = RegExp(
        r'\.(png|jpe?g|webp|gif|bmp)$',
        caseSensitive: false,
      ).hasMatch(n.id);
      return photo
          ? ColoredBox(
              color: WindowTokens.well,
              child: Image(
                image: imageFile(n.id, cacheWidth: 240),
                fit: BoxFit.contain,
                frameBuilder: (_, child, frame, wasSync) =>
                    wasSync || frame != null
                    ? child
                    : const TileLoading(glyph: AppGlyphs.image, glyphSize: 26),
                errorBuilder: (_, _, _) => flat,
              ),
            )
          : flat;
    }
    return switch (n.g) {
      AppGlyphs.font => Container(
        color: WindowTokens.toneText,
        alignment: Alignment.center,
        child: Text(
          'Aa',
          style: TextStyles.title(
            WindowTokens.onAccent,
          ).copyWith(fontSize: TextStyles.px(18), fontWeight: FontWeight.w700),
        ),
      ),
      AppGlyphs.folder => Container(
        color: WindowTokens.well,
        alignment: Alignment.center,
        child: Glyph(
          AppGlyphs.folder,
          size: Shape.z(26),
          color: WindowTokens.accentInk,
        ),
      ),
      _ => Container(
        color: WindowTokens.well,
        alignment: Alignment.center,
        child: dockBadge(
          n.g,
          n.g == AppGlyphs.comp ? WindowTokens.accent : Grey.g63,
          size: Shape.z(26),
        ),
      ),
    };
  }
}

/// One file or folder of the open folder, as a tile or as a row of the list.
class FileTile extends StatefulWidget {
  /// The tile of [n] on the shelf [c]: a row when [list] is true.
  const FileTile(
    this.n,
    this.c,
    this.media, {
    super.key,
    required this.shown,
    this.list = false,
    this.where,
    this.onMenu,
  });

  /// The file or folder shown.
  final FileNode n;

  /// The shelf as it is built now.
  final ShelfContext c;

  /// What the shelf keeps between builds: the files picked, the folders read.
  final MediaController media;

  /// Everything the shelf lists, in the order shown: a Shift-click takes the files from the last one picked to this one.
  final List<FileNode> shown;

  /// Whether the shelf shows rows, not tiles.
  final bool list;

  /// The folder a search result sits in.
  final String? where;

  /// Called on right-click with the global pointer position.
  final ValueChanged<Offset>? onMenu;
  @override
  State<FileTile> createState() => _FileTileState();
}

/// Muted auto-playing video preview (cycles the opening frames continuously
/// for Media footer previews without needing a manual play click).
class AutoPlayFileArt extends StatefulWidget {
  const AutoPlayFileArt(this.n, this.media, {super.key});
  final FileNode n;
  final MediaController media;

  @override
  State<AutoPlayFileArt> createState() => _AutoPlayFileArtState();
}

class _AutoPlayFileArtState extends State<AutoPlayFileArt> {
  int _step = 0;
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _clock?.cancel();
    if (widget.n.disk && widget.n.g == AppGlyphs.video) {
      _clock = Timer.periodic(const Duration(milliseconds: 300), (_) {
        if (mounted) setState(() => _step = (_step + 1) % 8);
      });
    }
  }

  @override
  void didUpdateWidget(AutoPlayFileArt old) {
    super.didUpdateWidget(old);
    if (old.n.id != widget.n.id) {
      _step = 0;
      _start();
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FileArt(widget.n, widget.media, step: _step);
}

/// Holds the state of a video tile. Visible video tiles auto-play muted opening frames
/// continuously; moving the pointer across the tile scrubs directly across frames.
class _FileTileState extends State<FileTile> {
  int _step = 0;
  bool _scrubbing = false;
  Timer? _clock;

  FileNode get n => widget.n;
  bool get _film => n.disk && n.g == AppGlyphs.video;

  @override
  void initState() {
    super.initState();
    _syncAutoPlay();
  }

  @override
  void didUpdateWidget(FileTile old) {
    super.didUpdateWidget(old);
    if (old.n.id != widget.n.id || old.n.g != widget.n.g) {
      _step = 0;
      _syncAutoPlay();
    }
  }

  void _syncAutoPlay() {
    _clock?.cancel();
    _clock = null;
    if (!_film) return;
    // Cycle muted preview frames cleanly; pauses while pointer scrubs or shelf scrolls.
    _clock = Timer.periodic(const Duration(milliseconds: 360), (_) {
      if (!mounted || _scrubbing) return;
      if (Scrollable.recommendDeferredLoadingForContext(context)) return;
      setState(() => _step = (_step + 1) % 8);
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  // A vector image is named by its file extension, so a .json file is a Lottie.
  String _badge(MediaType t) {
    if (t != MediaType.image ||
        !n.disk ||
        RegExp(r'\.(png|jpe?g|webp)$', caseSensitive: false).hasMatch(n.id)) {
      return t.badge;
    }
    final end = n.id.split('.').last.toLowerCase();
    return end == 'json' ? 'LOTTIE' : end.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c,
        media = widget.media,
        list = widget.list,
        sel = media.picked.isEmpty
            ? c.sel == n.id
            : media.picked.contains(n.id),
        t = mediaTypeOf(n.g);
    final can = media.kindOf(n.id).isNotEmpty,
        meta = widget.where == null
            ? media.metaOf(n)
            : '${widget.where} · ${media.metaOf(n)}';
    return ShelfTile(
      ShelfItem(n.id, n.name, label: kindLabelOf(n), about: meta),
      shelfLooks['Media']!,
      key: ValueKey('browser:file:${n.id}'),
      list: list,
      picked: sel,
      bold: sel || n.folder,
      ink: list ? null : (n.folder ? Grey.g91 : Grey.g76),
      says: meta,
      onTap: () {
        openNode(n, c, media, widget.shown);
        // When selecting a bottom tile opens FileFooter and shrinks the grid viewport,
        // scroll the clicked tile smoothly above the footer so it is never hidden.
        if (!n.folder) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            Scrollable.ensureVisible(
              context,
              alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
            );
          });
        }
      },
      onMenu: widget.onMenu,
      onApply: can && !n.folder
          ? () => MediaCommands(c, media).placeFile(n)
          : null, // Double-click or drag to the canvas places the file.
      onMove: _film
          ? (at) {
              _scrubbing = true;
              final w = (context.size?.width ?? 1) * 1.0,
                  k = (at.dx / math.max(1, w) * 8).floor().clamp(0, 7);
              if (k != _step) setState(() => _step = k);
            }
          : null,
      onHover: (h) {
        if (!_film) return;
        if (!h) _scrubbing = false;
      },
      art: (_) => FileArt(n, media, step: _step),
      over: (h) => [
        if (t != null && (h || sel))
          Positioned(
            left: 3,
            top: 3,
            child: Chip(
              label: _badge(t),
              look: ChipLook.tag(t.hue, edge: true),
            ),
          ),
        // An SVG comes in as editable path shapes by default; this switches it
        // to come in as a picture, and back. The mark shows which it is: a
        // shape for paths, a picture for a picture. It stays shown in picture
        // mode, so the one that is not the default is visible without hovering.
        if (MediaController.isSvg(n.id) &&
            (h || sel || media.svgAsPicture.contains(n.id)))
          Positioned(
            right: 3,
            top: 3,
            child: Pressable(
              onTap: () => setState(() {
                if (!media.svgAsPicture.add(n.id)) {
                  media.svgAsPicture.remove(n.id);
                }
              }),
              builder: (_, _) => Container(
                width: Shape.z(16),
                height: Shape.z(16),
                decoration: BoxDecoration(
                  color: WindowTokens.scrim,
                  borderRadius: Shape.round(8),
                ),
                child: Center(
                  child: dockBadge(
                    media.svgAsPicture.contains(n.id)
                        ? AppGlyphs.image
                        : AppGlyphs.shape,
                    DarkGrey.g100,
                    size: Shape.z(10),
                  ),
                ),
              ),
            ),
          ),
        if (n.folder && media.listed(n))
          Positioned(
            right: 4,
            bottom: 3,
            child: Text(
              '${media.kidsOf(n).length}',
              style: TextStyles.value(Grey.g63)
                  .copyWith(fontSize: TextStyles.px(10)),
            ),
          ),
        if (media.filesUsed[n.id] != null)
          Positioned(
            right: 3,
            bottom: 3,
            child: dockBadge(
              AppGlyphs.link,
              WindowTokens.accent,
              size: Shape.z(14),
            ),
          ),
      ],
      after: (_) => [
        if (media.filesUsed[n.id] != null) ...[
          dockBadge(AppGlyphs.link, WindowTokens.accent, size: Shape.z(14)),
          SizedBox(width: Shape.s(6)),
        ],
      ],
    );
  }
}
