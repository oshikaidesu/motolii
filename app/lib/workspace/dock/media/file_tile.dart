// One file or folder in the Media shelf's contents: its picture and its tile.
import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/io/disk.dart'
    show readBytesOrNullAsync, readTextFileAsync;

import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/primitives/controls.dart'
    show Chip, ChipLook, Pressable;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/primitives/tile_loading.dart';
import 'package:motolii/workspace/dock/media/file_node.dart';
import 'package:motolii/workspace/dock/media/folder_navigation.dart';
import 'package:motolii/workspace/dock/media/media_commands.dart';
import 'package:motolii/workspace/dock/media/media_controller.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/shelf_looks.dart';
import 'package:motolii/workspace/dock/common/shelf_tile.dart';
import 'package:motolii/workspace/dock/common/tile_colors.dart';
import 'package:motolii/storage/media/picture_files.dart' show imageFile;
import 'package:motolii/workspace/state/media/media_service.dart'
    show
        VideoPreviewSprite,
        WaveformEnvelope,
        mediaVideoPreviewSprite,
        mediaWaveformEnvelope;
import 'package:motolii/workspace/state/media/shelf_reads.dart' show ShelfItem;

/// A file's thumbnail if it is media, otherwise a flat tile with its kind's mark.
class FileArt extends StatefulWidget {
  /// The picture of the file [n].
  const FileArt(
    this.n,
    this.media, {
    super.key,
    this.step = 0,
    this.selected = false,
  });

  /// The file or folder shown.
  final FileNode n;

  /// Asks the engine for a video's thumbnails.
  final MediaController media;

  /// For a video, which of eight thumbnails to show.
  final int step;

  /// Whether the enclosing tile is currently selected.
  final bool selected;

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
          color: widget.selected ? Grey.g91 : Grey.g63,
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

/// Shared VSync ticker driving 16fps sprite playback across visible video tiles without Timer.periodic.
class _SpritePlaybackClock {
  static final tick = ValueNotifier<int>(0);
  static Ticker? _ticker;
  static int _users = 0;
  static int _lastStep = -1;

  static bool get _isTestBinding =>
      WidgetsBinding.instance.runtimeType.toString().contains('Test');

  static void join(VoidCallback listener) {
    tick.addListener(listener);
    if (_users++ == 0 && !_isTestBinding) {
      _lastStep = -1;
      _ticker = Ticker(_onTick)..start();
    }
  }

  static void leave(VoidCallback listener) {
    tick.removeListener(listener);
    if (--_users <= 0) {
      _users = 0;
      _ticker?.stop();
      _ticker?.dispose();
      _ticker = null;
      _lastStep = -1;
    }
  }

  static void _onTick(Duration elapsed) {
    final hidden = switch (WidgetsBinding.instance.lifecycleState) {
      AppLifecycleState.hidden || AppLifecycleState.paused => true,
      _ => false,
    };
    if (hidden) return;
    // 16fps = 62,500 us per frame step.
    final step = elapsed.inMicroseconds ~/ 62500;
    if (step != _lastStep) {
      _lastStep = step;
      tick.value = step;
    }
  }
}

class _SpriteImageEntry {
  _SpriteImageEntry(this.image);
  final ui.Image image;
  int refs = 0;
  bool evicted = false;
}

/// Shared LRU cache of decoded video preview sprite sheets (max 24 entries, shared by FileTile & FileFooter).
class _SpriteImageCache {
  static const _maxEntries = 24;
  static final _entries = <String, _SpriteImageEntry>{};
  static final _inFlight = <String, Future<_SpriteImageEntry?>>{};

  static Future<_SpriteImageEntry?> acquire(String path) async {
    if (_entries.remove(path) case final hit?) {
      _entries[path] = hit;
      hit.refs++;
      return hit;
    }
    final pending = _inFlight[path] ??= _decode(path);
    final entry = await pending;
    if (entry == null) return null;
    entry.refs++;
    return entry;
  }

  static void release(String path, _SpriteImageEntry entry) {
    entry.refs = math.max(0, entry.refs - 1);
    if (entry.evicted && entry.refs == 0) {
      entry.image.dispose();
      return;
    }
    _evictIfNeeded();
  }

  static Future<_SpriteImageEntry?> _decode(String path) async {
    try {
      final bytes = await readBytesOrNullAsync(path);
      if (bytes == null || bytes.isEmpty) return null;
      final codec = await ui.instantiateImageCodec(bytes);
      try {
        final frame = await codec.getNextFrame();
        final entry = _SpriteImageEntry(frame.image);
        _entries[path] = entry;
        _evictIfNeeded();
        return entry;
      } finally {
        codec.dispose();
      }
    } catch (error, stack) {
      developer.log(
        'failed to decode video sprite $path: $error',
        name: 'motolii.media',
        error: error,
        stackTrace: stack,
      );
      return null;
    } finally {
      _inFlight.remove(path);
    }
  }

  static void _evictIfNeeded() {
    while (_entries.length > _maxEntries) {
      String? victimKey;
      for (final e in _entries.entries) {
        if (e.value.refs == 0) {
          victimKey = e.key;
          break;
        }
      }
      victimKey ??= _entries.keys.first;
      final victim = _entries.remove(victimKey);
      if (victim != null) {
        victim.evicted = true;
        if (victim.refs == 0) victim.image.dispose();
      }
    }
  }
}

/// Muted auto-playing video preview drawn from a single cached 16fps JPEG sprite sheet
/// via a shared VSync ticker (pauses off-screen, while scrolling, or in hidden tabs).
class AutoPlayFileArt extends StatefulWidget {
  const AutoPlayFileArt(this.n, this.media, {super.key, this.playing = true});
  final FileNode n;
  final MediaController media;
  final bool playing;

  @override
  State<AutoPlayFileArt> createState() => _AutoPlayFileArtState();
}

class _AutoPlayFileArtState extends State<AutoPlayFileArt> {
  VideoPreviewSprite? _sprite;
  _SpriteImageEntry? _imageEntry;
  String? _loadedId;
  int _frameIndex = 0;
  int _phaseOffset = 0;
  bool _tickerEnabled = true;
  bool _scrolling = false;
  bool _clockAttached = false;
  ValueNotifier<bool>? _scrollNotifier;

  @override
  void initState() {
    super.initState();
    _phaseOffset = widget.n.id.hashCode.abs() % 48;
    _syncLoad();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    final nextNotifier = Scrollable.maybeOf(context)
        ?.position
        .isScrollingNotifier;
    if (!identical(_scrollNotifier, nextNotifier)) {
      _scrollNotifier?.removeListener(_onScrollChanged);
      _scrollNotifier = nextNotifier;
      _scrolling = nextNotifier?.value ?? false;
      _scrollNotifier?.addListener(_onScrollChanged);
    }
    _syncClock();
  }

  void _onScrollChanged() {
    final now = _scrollNotifier?.value ?? false;
    if (_scrolling != now) {
      _scrolling = now;
      _syncClock();
    }
  }

  void _releaseImage() {
    final entry = _imageEntry;
    final sprite = _sprite;
    _imageEntry = null;
    if (entry != null && sprite != null) {
      _SpriteImageCache.release(sprite.path, entry);
    }
  }

  void _syncLoad() {
    final isVideo = widget.n.disk && widget.n.g == AppGlyphs.video;
    if (!isVideo || !widget.playing) {
      _syncClock();
      return;
    }
    if (_loadedId == widget.n.id) {
      _syncClock();
      return;
    }
    _releaseImage();
    _loadedId = widget.n.id;
    _sprite = null;
    _frameIndex = 0;
    _phaseOffset = widget.n.id.hashCode.abs() % 48;
    final targetId = widget.n.id;
    mediaVideoPreviewSprite(targetId).then((sprite) async {
      if (!mounted || _loadedId != targetId || sprite == null) return;
      final entry = await _SpriteImageCache.acquire(sprite.path);
      if (!mounted || _loadedId != targetId) {
        if (entry != null) _SpriteImageCache.release(sprite.path, entry);
        return;
      }
      if (entry == null) return;
      _releaseImage();
      setState(() {
        _sprite = sprite;
        _imageEntry = entry;
        _frameIndex = _phaseOffset % sprite.frameCount;
      });
      _syncClock();
    });
  }

  void _syncClock() {
    final shouldTick =
        widget.playing &&
        _tickerEnabled &&
        !_scrolling &&
        _sprite != null &&
        _sprite!.frameCount > 1 &&
        _imageEntry != null;
    if (shouldTick == _clockAttached) return;
    _clockAttached = shouldTick;
    if (shouldTick) {
      _SpritePlaybackClock.join(_onClockTick);
    } else {
      _SpritePlaybackClock.leave(_onClockTick);
    }
  }

  bool _inSight() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return false;
    final tileRect = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    final scrollableBox =
        Scrollable.maybeOf(context)?.context.findRenderObject() as RenderBox?;
    if (scrollableBox != null &&
        scrollableBox.attached &&
        scrollableBox.hasSize) {
      final viewRect = MatrixUtils.transformRect(
        scrollableBox.getTransformTo(null),
        Offset.zero & scrollableBox.size,
      );
      return tileRect.overlaps(viewRect);
    }
    final screen = MediaQuery.maybeSizeOf(context);
    if (screen != null) {
      return tileRect.overlaps(Offset.zero & screen);
    }
    return true;
  }

  void _onClockTick() {
    if (!mounted || !widget.playing || !_tickerEnabled || _scrolling) return;
    final sprite = _sprite;
    if (sprite == null || sprite.frameCount <= 1 || _imageEntry == null) return;
    if (!_inSight()) return;
    final next =
        (_SpritePlaybackClock.tick.value + _phaseOffset) % sprite.frameCount;
    if (next != _frameIndex) {
      setState(() => _frameIndex = next);
    }
  }

  @override
  void didUpdateWidget(AutoPlayFileArt old) {
    super.didUpdateWidget(old);
    if (old.n.id != widget.n.id || old.playing != widget.playing) {
      _syncLoad();
    }
  }

  @override
  void dispose() {
    if (_clockAttached) {
      _SpritePlaybackClock.leave(_onClockTick);
      _clockAttached = false;
    }
    _scrollNotifier?.removeListener(_onScrollChanged);
    _scrollNotifier = null;
    _releaseImage();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sprite = _sprite;
    final entry = _imageEntry;
    if (sprite != null && entry != null && widget.playing) {
      return RepaintBoundary(
        child: ColoredBox(
          color: WindowTokens.well,
          child: CustomPaint(
            painter: _SpriteSheetPainter(
              image: entry.image,
              sprite: sprite,
              frameIndex: _frameIndex % sprite.frameCount,
            ),
            size: Size.infinite,
          ),
        ),
      );
    }
    return FileArt(widget.n, widget.media);
  }
}

class _SpriteSheetPainter extends CustomPainter {
  const _SpriteSheetPainter({
    required this.image,
    required this.sprite,
    required this.frameIndex,
  });

  final ui.Image image;
  final VideoPreviewSprite sprite;
  final int frameIndex;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final col = frameIndex % sprite.cols;
    final row = frameIndex ~/ sprite.cols;
    final srcLeft = (col * sprite.frameWidth).toDouble();
    final srcTop = (row * sprite.frameHeight).toDouble();
    final srcW = math.min(
      sprite.frameWidth.toDouble(),
      math.max(0.0, image.width - srcLeft),
    );
    final srcH = math.min(
      sprite.frameHeight.toDouble(),
      math.max(0.0, image.height - srcTop),
    );
    if (srcW <= 0 || srcH <= 0) return;

    final fitted = applyBoxFit(BoxFit.contain, Size(srcW, srcH), size);
    final dst = Alignment.center.inscribe(
      fitted.destination,
      Offset.zero & size,
    );
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(srcLeft, srcTop, srcW, srcH),
      dst,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  @override
  bool shouldRepaint(_SpriteSheetPainter old) =>
      !identical(old.image, image) ||
      old.frameIndex != frameIndex ||
      old.sprite != sprite;
}

/// Pure stateless renderer for dual-layer audio waveforms across all tile, list-row, and footer sizes.
class AudioWaveformView extends StatelessWidget {
  const AudioWaveformView({
    super.key,
    this.envelope,
    this.loading = false,
    this.color,
  });

  final WaveformEnvelope? envelope;
  final bool loading;
  final Color? color;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final w = box.maxWidth.isFinite ? box.maxWidth : 120.0;
      final h = box.maxHeight.isFinite ? box.maxHeight : 64.0;
      final glyphSize = (math.min(w, h) * 0.45).clamp(12.0, 24.0);
      if (loading) {
        return TileLoading(glyph: AppGlyphs.audio, glyphSize: glyphSize);
      }
      final env = envelope;
      if (env == null || env.peaks.isEmpty) {
        return Container(
          color: WindowTokens.well,
          alignment: Alignment.center,
          child: Glyph(AppGlyphs.audio, size: glyphSize, color: Grey.g44),
        );
      }
      final padX = (w * 0.06).clamp(2.0, 8.0);
      final padY = (h * 0.12).clamp(2.0, 8.0);
      final innerW = math.max(1.0, w - padX * 2);
      final targetBars = math.min(
        env.peaks.length,
        math.max(8, (innerW / 2.6).floor()),
      );
      final sampled = _downsampleEnvelope(env, targetBars);
      return RepaintBoundary(
        child: Container(
          color: WindowTokens.well,
          padding: EdgeInsets.symmetric(horizontal: padX, vertical: padY),
          child: CustomPaint(
            painter: _WaveformBarsPainter(
              sampled,
              color ?? WindowTokens.toneAudio,
            ),
            size: Size.infinite,
          ),
        ),
      );
    },
  );
}

WaveformEnvelope _downsampleEnvelope(WaveformEnvelope src, int count) {
  final n = src.peaks.length;
  if (count >= n || count <= 0) return src;
  final peaks = List<double>.filled(count, 0.0);
  final rms = List<double>.filled(count, 0.0);
  final hasRms = src.rms.length == n;
  for (var b = 0; b < count; b++) {
    final start = (b * n) ~/ count;
    final end = math.max(start + 1, ((b + 1) * n) ~/ count);
    var p = 0.0;
    var r = 0.0;
    for (var i = start; i < end && i < n; i++) {
      if (src.peaks[i] > p) p = src.peaks[i];
      if (hasRms && src.rms[i] > r) r = src.rms[i];
    }
    peaks[b] = p;
    rms[b] = hasRms ? math.min(p, r) : p * 0.65;
  }
  return (peaks: peaks, rms: rms);
}

/// Renders a crisp dual-layer audio waveform thumbnail for disk audio files in Media.
class _AudioWaveformArt extends StatefulWidget {
  const _AudioWaveformArt(this.file);
  final String file;

  @override
  State<_AudioWaveformArt> createState() => _AudioWaveformArtState();
}

class _AudioWaveformArtState extends State<_AudioWaveformArt> {
  Future<WaveformEnvelope>? _future;

  @override
  void initState() {
    super.initState();
    _future = mediaWaveformEnvelope(widget.file);
  }

  @override
  void didUpdateWidget(_AudioWaveformArt old) {
    super.didUpdateWidget(old);
    if (old.file != widget.file) {
      _future = mediaWaveformEnvelope(widget.file);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<WaveformEnvelope>(
    future: _future,
    builder: (context, snap) => AudioWaveformView(
      loading: snap.connectionState != ConnectionState.done,
      envelope: snap.data,
    ),
  );
}

class _WaveformBarsPainter extends CustomPainter {
  const _WaveformBarsPainter(this.envelope, this.color);
  final WaveformEnvelope envelope;
  final Color color;

  @override
  void paint(Canvas c, Size s) {
    final peaks = envelope.peaks;
    if (peaks.isEmpty || s.isEmpty) return;
    final rms = envelope.rms;
    final hasRms = rms.length == peaks.length;
    final n = peaks.length;
    final step = s.width / n;
    final barW = (step * 0.62).clamp(1.2, 3.0);
    final radius = Radius.circular(barW / 2);
    final cy = s.height / 2;

    c.drawLine(
      Offset(0, cy),
      Offset(s.width, cy),
      Paint()
        ..color = color.withValues(alpha: 0.14)
        ..strokeWidth = 0.5,
    );

    final peakPaint = Paint()..color = color.withValues(alpha: 0.38);
    final rmsPaint = Paint()..color = color.withValues(alpha: 0.90);

    for (var i = 0; i < n; i++) {
      final x = i * step + (step - barW) / 2;
      final peakH = math.max(2.0, peaks[i].clamp(0.0, 1.0) * s.height * 0.92);
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, cy - peakH / 2, barW, peakH),
          radius,
        ),
        peakPaint,
      );
      final rv = hasRms ? rms[i].clamp(0.0, peaks[i]) : peaks[i] * 0.65;
      final rmsH = math.max(1.5, rv * s.height * 0.92);
      c.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, cy - rmsH / 2, barW, rmsH),
          radius,
        ),
        rmsPaint,
      );
    }
  }

  @override
  bool shouldRepaint(_WaveformBarsPainter old) =>
      !identical(old.envelope, envelope) || old.color != color;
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

class _FileTileState extends State<FileTile> {
  bool _pendingReveal = false;

  FileNode get n => widget.n;
  bool get _film => n.disk && n.g == AppGlyphs.video;

  @override
  void didUpdateWidget(FileTile old) {
    super.didUpdateWidget(old);
    if (old.n.id != widget.n.id || old.n.g != widget.n.g) {
      _pendingReveal = false;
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

  void _scheduleRevealIfFooterOpen(bool selected, ShelfContext c) {
    if (!_pendingReveal) return;
    if (!selected) {
      _pendingReveal = false;
      return;
    }
    if (!c.mem.footOpen) return;
    _pendingReveal = false;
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

  @override
  Widget build(BuildContext context) {
    final c = widget.c,
        media = widget.media,
        list = widget.list,
        sel = media.picked.isEmpty
            ? c.sel == n.id
            : media.picked.contains(n.id),
        t = mediaTypeOf(n.g);
    _scheduleRevealIfFooterOpen(sel, c);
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
        if (!n.folder) _pendingReveal = true;
        openNode(n, c, media, widget.shown);
      },
      onMenu: widget.onMenu,
      onApply: can && !n.folder
          ? () => MediaCommands(c, media).placeFile(n)
          : null, // Double-click or drag to the canvas places the file.
      art: (_) => _film
          ? AutoPlayFileArt(n, media, playing: true)
          : FileArt(n, media, selected: sel),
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
