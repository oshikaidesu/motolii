// A tile's moving image: played forward and back on a shared 12 fps clock while
// playing (12 fps when hovered/boosted, staggered 6 fps in background), otherwise its still.
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:motolii/storage/disk.dart';
import 'package:motolii/widgets/tile_loading.dart';
import 'package:motolii/workspace/state/tiles/effect_tiles.dart';

/// One VSync-aligned 12 fps clock for moving tiles, matching the 1/12s capture interval.
class _Beat {
  static const _interval = Duration(microseconds: 83333);
  static final beat = ValueNotifier<int>(0);
  static int _users = 0;
  static Ticker? _ticker;
  static Duration _lastStep = Duration.zero;

  static void join() {
    if (_users++ == 0) {
      _lastStep = Duration.zero;
      _ticker = Ticker((elapsed) {
        if (elapsed - _lastStep >= _interval) {
          _lastStep = elapsed;
          beat.value++;
        }
      })..start();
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

/// Cached still + frame ImageProviders for a tile so 12 fps ticks never allocate
/// new File/FileImage/ResizeImage instances.
class _TileProviders {
  _TileProviders(this.file, this.animated)
    : still = imageFile(file, cacheWidth: EffectTiles.readWide),
      frames = animated
          ? List<ImageProvider>.generate(
              EffectTiles.moments.length,
              (k) => imageFile(
                EffectTiles.frame(file, k),
                cacheWidth: EffectTiles.readWide,
              ),
              growable: false,
            )
          : const [];

  final String file;
  final bool animated;
  final ImageProvider still;
  final List<ImageProvider> frames;
}

/// A tile's image. An animated one plays forward and back on the shared clock
/// while [playing], otherwise its still is shown. [boost] runs at full 12 fps
/// (e.g. hovered/selected); non-boosted tiles run staggered at 6 fps to halve repaint load.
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

  static final _stamps = <String, DateTime?>{};
  static final _animated = <String, bool>{};
  static final _providers = <String, _TileProviders>{};
  static const _maxProviderCache = 384;

  /// Drops cached file metadata and providers when a tile is re-rendered on disk.
  static void invalidate([String? file]) {
    if (file == null) {
      _stamps.clear();
      _animated.clear();
      _providers.clear();
    } else {
      _stamps.remove(file);
      _animated.remove(file);
      _providers.remove(file);
    }
  }

  static DateTime? _stampOf(String file) {
    EffectTiles.onInvalidate ??= TileMoving.invalidate;
    return _stamps.putIfAbsent(file, () => modifiedOf(file));
  }

  static bool _hasFrames(String file) {
    EffectTiles.onInvalidate ??= TileMoving.invalidate;
    return _animated.putIfAbsent(
      file,
      () => existsFile(EffectTiles.frame(file, EffectTiles.moments.length - 1)),
    );
  }

  static _TileProviders _providersOf(String file) {
    final hit = _providers.remove(file);
    if (hit != null) {
      _providers[file] = hit;
      return hit;
    }
    final created = _TileProviders(file, _hasFrames(file));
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
  static final _way = [
    for (var k = 0; k < EffectTiles.moments.length; k++) k,
    for (var k = EffectTiles.moments.length - 2; k > 0; k--) k,
  ];
  int? _step;
  DateTime? _stamp;
  late _TileProviders _bundle;
  bool _clocked = false;
  bool _awake = true;
  bool _everPainted = false;
  bool _scrolling = false;
  bool _visible = true;
  int _visChecks = 0;
  int _phase = 0;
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
    _phase = widget.file.hashCode & 1;
    final go = widget.playing && _awake && _bundle.animated;
    if (go == _clocked) return;
    _clocked = go;
    if (go) {
      _Beat.join();
      _Beat.beat.addListener(_next);
    } else {
      _Beat.beat.removeListener(_next);
      _Beat.leave();
      _step = null;
    }
  }

  void _next() {
    if (!mounted || _scrolling) return;
    final tick = _Beat.beat.value;
    // Non-boosted background tiles tick staggered at 6 fps (halves repaint & decode load).
    if (!widget.boost && (tick & 1) != _phase) return;
    // Re-check viewport visibility periodically rather than walking RenderObjects every tick.
    if (_visChecks == 0 || (_visChecks % 10) == 0) {
      _visible = _inSight();
    }
    _visChecks++;
    if (!_visible) return;
    setState(() => _step = ((_step ?? EffectTiles.still) + 1) % _way.length);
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
      _step = null;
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
      _Beat.beat.removeListener(_next);
      _Beat.leave();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final provider = _step == null || !_bundle.animated
        ? _bundle.still
        : _bundle.frames[_way[_step!]];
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
