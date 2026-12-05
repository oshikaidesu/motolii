// A tile's moving image: played forward and back at 12 fps while playing, otherwise its still.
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

/// A tile's image. An animated one plays forward and back at 12 fps (matching
/// capture cadence) while [playing], otherwise its still is shown.
class TileMoving extends StatefulWidget {
  const TileMoving(this.file, {super.key, required this.playing});
  final String file;
  final bool playing;

  static final _stamps = <String, DateTime?>{};
  static final _animated = <String, bool>{};

  /// Drops cached file metadata when a tile is re-rendered on disk.
  static void invalidate([String? file]) {
    if (file == null) {
      _stamps.clear();
      _animated.clear();
    } else {
      _stamps.remove(file);
      _animated.remove(file);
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
  bool _clocked = false;
  bool _awake = true;
  bool _everPainted = false;

  void _follow() {
    _stamp = TileMoving._stampOf(widget.file);
    final go = widget.playing && _awake && TileMoving._hasFrames(widget.file);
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
    if (!mounted) return;
    if (Scrollable.recommendDeferredLoadingForContext(context)) return;
    if (_inSight()) {
      setState(() => _step = ((_step ?? EffectTiles.still) + 1) % _way.length);
    }
  }

  /// Whether any part of it is visible, within both the shelf it scrolls in and the window. Tiles of a long shelf outside them stay still.
  bool _inSight() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    var r = box.localToGlobal(Offset.zero) & box.size;
    if (Scrollable.maybeOf(context)?.context.findRenderObject()
        case final RenderBox view when view.attached && view.hasSize) {
      r = r.intersect(view.localToGlobal(Offset.zero) & view.size);
    }
    r = r.intersect(Offset.zero & MediaQuery.sizeOf(context));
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
    _follow();
  }

  @override
  void didUpdateWidget(TileMoving oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file != widget.file) _everPainted = false;
    _follow();
  }

  @override
  void dispose() {
    if (_clocked) {
      _Beat.beat.removeListener(_next);
      _Beat.leave();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Image(
    key: ValueKey(_stamp),
    image: imageFile(
      _step == null
          ? widget.file
          : EffectTiles.frame(widget.file, _way[_step!]),
      cacheWidth: EffectTiles.readWide,
    ),
    fit: BoxFit.cover,
    gaplessPlayback: true,
    frameBuilder: (_, child, frame, wasSync) {
      if (wasSync || frame != null) {
        _everPainted = true;
        return child;
      }
      // Once painted, keep gaplessPlayback's previous frame instead of flashing TileLoading.
      return _everPainted ? child : const TileLoading();
    },
    errorBuilder: (_, _, _) => Image(
      image: imageFile(widget.file, cacheWidth: EffectTiles.readWide),
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => const SizedBox(),
    ),
  );
}
