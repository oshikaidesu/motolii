// A tile's moving image: played forward and back on a shared VSync-aligned clock
// while playing (24 fps for 32-frame caches, 12 fps for 16-frame caches), otherwise its still.
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:motolii/storage/io/disk.dart';
import 'package:motolii/widgets/primitives/tile_loading.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_tiles.dart';
import 'package:motolii/storage/media/picture_files.dart' show imageFile;

/// Shared VSync ticker exposing raw elapsed time so tiles compute drift-free
/// frame steps directly from `elapsed` without interval accumulation jitter.
class _Beat {
  static final elapsed = ValueNotifier<Duration>(Duration.zero);
  static int _users = 0;
  static Ticker? _ticker;

  static void join() {
    if (_users++ == 0) {
      elapsed.value = Duration.zero;
      _ticker = Ticker((d) => elapsed.value = d)..start();
    }
  }

  static void leave() {
    if (--_users <= 0) {
      _users = 0;
      _ticker?.stop();
      _ticker?.dispose();
      _ticker = null;
    }
  }
}

/// Cached still + frame ImageProviders for a tile so playback ticks never allocate
/// new File/FileImage/ResizeImage instances.
class _TileProviders {
  _TileProviders(this.file, this.frameCount)
    : still = imageFile(file, cacheWidth: EffectTiles.readWide),
      frames = frameCount > 1
          ? List<ImageProvider>.generate(
              frameCount,
              (k) => imageFile(
                EffectTiles.frame(file, k),
                cacheWidth: EffectTiles.readWide,
              ),
              growable: false,
            )
          : const [];

  final String file;
  final int frameCount;
  bool get animated => frameCount > 1;
  final ImageProvider still;
  final List<ImageProvider> frames;
}

/// A tile's image. An animated one plays forward and back on the shared VSync clock
/// while [playing], otherwise its still is shown. Phase offsets spread repaints across
/// 3 VSync buckets so 1/3 of visible tiles update per tick.
class TileMoving extends StatefulWidget {
  const TileMoving(
    this.file, {
    super.key,
    required this.playing,
    this.boost = false,
  });
  final String file;
  final bool playing;
  final bool boost;

  static const _legacyFrameCount = 16;
  static final _stamps = <String, DateTime?>{};
  static final _frameCounts = <String, int>{};
  static final _providers = <String, _TileProviders>{};
  static const _maxProviderCache = 384;

  /// Chooses 24 fps for 24+ frame caches and 12 fps for legacy 16-frame caches (~1.33s loop).
  static int targetFpsFor(int frameCount) => frameCount >= 24 ? 24 : 12;

  /// Deterministic 3-bucket phase offset in microseconds to spread tile repaints across VSyncs.
  static int phaseOffsetUsFor(String file, int targetFps) =>
      (file.hashCode.abs() % 3) * (1000000 ~/ (targetFps * 3));

  /// Drift-free VSync step computed directly from ticker [elapsed] and [phaseOffsetUs].
  static int stepForElapsed(
    Duration elapsed, {
    required int targetFps,
    required int phaseOffsetUs,
  }) => ((elapsed.inMicroseconds + phaseOffsetUs) * targetFps) ~/ 1000000;

  /// Maps a monotonic [step] onto a ping-pong frame index in `0 .. frameCount - 1`.
  static int pingPongFrame(int step, int frameCount) {
    if (frameCount <= 1) return 0;
    final cycle = (frameCount - 1) * 2;
    final pos = step % cycle;
    return pos < frameCount ? pos : cycle - pos;
  }

  /// Drops cached file metadata and providers when a tile is re-rendered on disk.
  static void invalidate([String? file]) {
    if (file == null) {
      _stamps.clear();
      _frameCounts.clear();
      _providers.clear();
    } else {
      _stamps.remove(file);
      _frameCounts.remove(file);
      _providers.remove(file);
    }
  }

  static DateTime? _stampOf(String file) {
    EffectTiles.onInvalidate ??= TileMoving.invalidate;
    return _stamps.putIfAbsent(file, () => modifiedOf(file));
  }

  static int _frameCountOf(String file) {
    EffectTiles.onInvalidate ??= TileMoving.invalidate;
    return _frameCounts.putIfAbsent(file, () {
      final full = EffectTiles.moments.length;
      if (full > 1 && existsFile(EffectTiles.frame(file, full - 1))) {
        return full;
      }
      if (full != _legacyFrameCount &&
          existsFile(EffectTiles.frame(file, _legacyFrameCount - 1))) {
        return _legacyFrameCount;
      }
      return 0;
    });
  }

  static _TileProviders _providersOf(String file) {
    final hit = _providers.remove(file);
    if (hit != null) {
      _providers[file] = hit;
      return hit;
    }
    final created = _TileProviders(file, _frameCountOf(file));
    _providers[file] = created;
    if (_providers.length > _maxProviderCache) {
      _providers.remove(_providers.keys.first);
    }
    return created;
  }

  @override
  State<TileMoving> createState() => TileMovingState();
}

class TileMovingState extends State<TileMoving> {
  int? _frameIndex;
  int? _lastBeatStep;
  DateTime? _stamp;
  late _TileProviders _bundle;
  bool _clocked = false;
  bool _awake = true;
  bool _everPainted = false;
  bool _scrolling = false;
  bool _visible = true;
  int _visChecks = 0;
  int _targetFps = 24;
  int _phaseOffsetUs = 0;
  ScrollPosition? _scrollPos;
  RenderBox? _scrollBox;
  Size _windowSize = Size.zero;

  void _attachScroll(ScrollableState? scrollable) {
    final nextPos = scrollable?.position;
    _scrollBox = scrollable?.context.findRenderObject() as RenderBox?;
    if (identical(nextPos, _scrollPos)) return;
    _scrollPos?.isScrollingNotifier.removeListener(_onScrollState);
    _scrollPos = nextPos;
    _scrolling = _scrollPos?.isScrollingNotifier.value ?? false;
    _scrollPos?.isScrollingNotifier.addListener(_onScrollState);
  }

  void _onScrollState() {
    final now = _scrollPos?.isScrollingNotifier.value ?? false;
    if (now == _scrolling) return;
    _scrolling = now;
    if (!now && mounted) {
      // Re-check visibility once scroll settles so newly revealed tiles start immediately.
      _visChecks = 0;
      _visible = _inSight();
    }
  }

  void _follow() {
    _stamp = TileMoving._stampOf(widget.file);
    _bundle = TileMoving._providersOf(widget.file);
    _targetFps = TileMoving.targetFpsFor(_bundle.frameCount);
    _phaseOffsetUs = TileMoving.phaseOffsetUsFor(widget.file, _targetFps);
    final go = widget.playing && _awake && _bundle.animated;
    if (go == _clocked) return;
    _clocked = go;
    if (go) {
      _lastBeatStep = null;
      _Beat.join();
      _Beat.elapsed.addListener(_next);
    } else {
      _Beat.elapsed.removeListener(_next);
      _Beat.leave();
      _frameIndex = null;
      _lastBeatStep = null;
    }
  }

  void _next() {
    if (!mounted || _scrolling) return;
    final nextStep = TileMoving.stepForElapsed(
      _Beat.elapsed.value,
      targetFps: _targetFps,
      phaseOffsetUs: _phaseOffsetUs,
    );
    if (nextStep == _lastBeatStep) return;
    _lastBeatStep = nextStep;
    // Re-check viewport visibility periodically rather than walking RenderObjects every tick.
    if (_visChecks == 0 || (_visChecks % 10) == 0) {
      _visible = _inSight();
    }
    _visChecks++;
    if (!_visible) return;
    final startOffset = _bundle.frameCount >= EffectTiles.moments.length
        ? EffectTiles.still
        : (_bundle.frameCount * 5) ~/ 8;
    setState(
      () => _frameIndex = TileMoving.pingPongFrame(
        startOffset + nextStep,
        _bundle.frameCount,
      ),
    );
  }

  /// Whether any part of this tile is visible within its scroll viewport and window.
  bool _inSight() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    var r = box.localToGlobal(Offset.zero) & box.size;
    final view = _scrollBox;
    if (view != null && view.attached && view.hasSize) {
      r = r.intersect(view.localToGlobal(Offset.zero) & view.size);
    }
    if (!_windowSize.isEmpty) {
      r = r.intersect(Offset.zero & _windowSize);
    }
    return r.width > 0 && r.height > 0;
  }

  @override
  void initState() {
    super.initState();
    _follow();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _awake = TickerMode.valuesOf(context).enabled;
    _windowSize = MediaQuery.sizeOf(context);
    _attachScroll(Scrollable.maybeOf(context));
    _visChecks = 0;
    _follow();
  }

  @override
  void didUpdateWidget(TileMoving oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file != widget.file) {
      _everPainted = false;
      _frameIndex = null;
      _lastBeatStep = null;
      _visChecks = 0;
    }
    _follow();
  }

  @override
  void dispose() {
    _scrollPos?.isScrollingNotifier.removeListener(_onScrollState);
    _scrollPos = null;
    _scrollBox = null;
    if (_clocked) {
      _Beat.elapsed.removeListener(_next);
      _Beat.leave();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final idx = _frameIndex;
    final provider =
        idx == null || !_bundle.animated || idx >= _bundle.frames.length
        ? _bundle.still
        : _bundle.frames[idx];
    return RepaintBoundary(
      child: Image(
        key: ValueKey(_stamp),
        image: provider,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        filterQuality: FilterQuality.low,
        frameBuilder: (_, child, frame, wasSync) {
          if (wasSync || frame != null) {
            _everPainted = true;
            return child;
          }
          // Once painted, keep gaplessPlayback's previous frame instead of flashing TileLoading.
          return _everPainted ? child : const TileLoading();
        },
        errorBuilder: (_, _, _) => Image(
          image: _bundle.still,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.low,
          errorBuilder: (_, _, _) => const SizedBox(),
        ),
      ),
    );
  }
}
