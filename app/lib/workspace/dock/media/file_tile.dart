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
import 'package:motolii/workspace/state/media/media_service.dart'
    show mediaVideoLoopFrames, mediaWaveformPeaks;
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
      AppGlyphs.audio when n.disk => _AudioWaveformArt(n.id),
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

/// Muted auto-playing video preview using a cached 10 fps opening frame strip
/// (smooth continuous motion with zero GStreamer polling spikes).
class AutoPlayFileArt extends StatefulWidget {
  const AutoPlayFileArt(this.n, this.media, {super.key, this.playing = true});
  final FileNode n;
  final MediaController media;
  final bool playing;

  @override
  State<AutoPlayFileArt> createState() => _AutoPlayFileArtState();
}

class _AutoPlayFileArtState extends State<AutoPlayFileArt> {
  List<ImageProvider> _frames = const [];
  int _idx = 0;
  Timer? _clock;
  String? _loadedId;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  void _sync() {
    final isVideo = widget.n.disk && widget.n.g == AppGlyphs.video;
    if (!isVideo || !widget.playing) {
      _clock?.cancel();
      _clock = null;
      return;
    }
    if (_loadedId != widget.n.id) {
      _loadedId = widget.n.id;
      _frames = const [];
      _idx = 0;
      mediaVideoLoopFrames(widget.n.id).then((paths) {
        if (!mounted || _loadedId != widget.n.id || paths.isEmpty) return;
        setState(() {
          _frames = [for (final p in paths) imageFile(p, cacheWidth: 240)];
          _idx = 0;
        });
        _startClock();
      });
    } else if (_frames.length > 1) {
      _startClock();
    }
  }

  void _startClock() {
    _clock?.cancel();
    if (!widget.playing || _frames.length <= 1) return;
    _clock = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!mounted || _frames.isEmpty) return;
      if (Scrollable.recommendDeferredLoadingForContext(context)) return;
      setState(() => _idx = (_idx + 1) % _frames.length);
    });
  }

  @override
  void didUpdateWidget(AutoPlayFileArt old) {
    super.didUpdateWidget(old);
    if (old.n.id != widget.n.id || old.playing != widget.playing) {
      _sync();
    }
  }

  @override
  void dispose() {
    _clock?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_frames.isNotEmpty && widget.playing) {
      return RepaintBoundary(
        child: ColoredBox(
          color: WindowTokens.well,
          child: Image(
            image: _frames[_idx % _frames.length],
            fit: BoxFit.contain,
            gaplessPlayback: true,
            filterQuality: FilterQuality.low,
          ),
        ),
      );
    }
    return FileArt(widget.n, widget.media);
  }
}

/// Renders a crisp audio waveform thumbnail for disk audio files in Media.
class _AudioWaveformArt extends StatefulWidget {
  const _AudioWaveformArt(this.file);
  final String file;

  @override
  State<_AudioWaveformArt> createState() => _AudioWaveformArtState();
}

class _AudioWaveformArtState extends State<_AudioWaveformArt> {
  Future<List<double>>? _future;

  @override
  void initState() {
    super.initState();
    _future = mediaWaveformPeaks(widget.file);
  }

  @override
  void didUpdateWidget(_AudioWaveformArt old) {
    super.didUpdateWidget(old);
    if (old.file != widget.file) {
      _future = mediaWaveformPeaks(widget.file);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<double>>(
    future: _future,
    builder: (context, snap) {
      final peaks = snap.data;
      if (peaks == null || peaks.isEmpty) {
        return Container(
          color: WindowTokens.well,
          alignment: Alignment.center,
          child: dockBadge(
            AppGlyphs.audio,
            WindowTokens.toneAudio.withValues(alpha: 0.72),
            size: Shape.z(22),
          ),
        );
      }
      return RepaintBoundary(
        child: Container(
          color: WindowTokens.well,
          padding: EdgeInsets.symmetric(
            horizontal: Shape.s(8),
            vertical: Shape.s(8),
          ),
          child: CustomPaint(
            painter: _WaveformBarsPainter(peaks, WindowTokens.toneAudio),
            size: Size.infinite,
          ),
        ),
      );
    },
  );
}

class _WaveformBarsPainter extends CustomPainter {
  const _WaveformBarsPainter(this.peaks, this.color);
  final List<double> peaks;
  final Color color;

  @override
  void paint(Canvas c, Size s) {
    if (peaks.isEmpty || s.isEmpty) return;
    final n = peaks.length;
    final step = s.width / n;
    final barW = math.max(1.2, step * 0.62);
    final cy = s.height / 2;
    final paint = Paint()..color = color.withValues(alpha: 0.85);
    final midLine = Paint()
      ..color = color.withValues(alpha: 0.22)
      ..strokeWidth = 1;
    c.drawLine(Offset(0, cy), Offset(s.width, cy), midLine);
    for (var i = 0; i < n; i++) {
      final h = math.max(2.0, peaks[i] * s.height * 0.88);
      final x = i * step + (step - barW) / 2;
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, cy - h / 2, barW, h),
          Radius.circular(barW / 2),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_WaveformBarsPainter old) =>
      !identical(old.peaks, peaks) || old.color != color;
}

/// Holds the state of a video tile. Plays smooth 10 fps muted opening motion when
/// hovered or selected without burning CPU on idle tiles.
class _FileTileState extends State<FileTile> {
  bool _hovered = false;

  FileNode get n => widget.n;
  bool get _film => n.disk && n.g == AppGlyphs.video;

  @override
  void didUpdateWidget(FileTile old) {
    super.didUpdateWidget(old);
    if (old.n.id != widget.n.id || old.n.g != widget.n.g) {
      _hovered = false;
    }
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
      onHover: _film
          ? (h) {
              if (_hovered != h) setState(() => _hovered = h);
            }
          : null,
      art: (_) => _film
          ? AutoPlayFileArt(n, media, playing: _hovered || sel)
          : FileArt(n, media),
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
