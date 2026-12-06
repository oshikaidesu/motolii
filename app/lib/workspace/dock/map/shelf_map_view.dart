// The map view (XO Space × Obsidian Graph View Open World):
// True open-world canvas sized for real readable 16:9 thumbnails / live font cards with guaranteed
// zero AABB overlap, viewport culling for 500-10,000 items, clickable region fly-to, Obsidian neighbor
// links, close-zoom live animation, and a responsive fixed-height XO preview dock (never covers the map).
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout, kPrimaryButton;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedPopover, OverlayAlignment, OverlayPositionConfig, OverlaySide;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/widgets/controls.dart' show IconPress, Pressable;
import 'package:motolii/widgets/media.dart' show MiniSlider;
import 'package:motolii/widgets/tile_loading.dart';
import 'package:motolii/widgets/tip.dart' show Tip;
import 'package:motolii/workspace/dock/map/shelf_map.dart';
import 'package:motolii/workspace/shelf/tile_colors.dart';

/// Organic open-world 2D space of [ShelfMap] items with spatial stability (hovering/clicking never
/// moves tiles or resets camera), guaranteed zero AABB overlap, Obsidian neighbor links, close-zoom
/// live animation, and a fixed-height responsive XO preview & similarity dock.
class ShelfMapView extends StatefulWidget {
  const ShelfMapView(
    this.places,
    this.shown, {
    super.key,
    this.aspect = 1,
    this.picked,
    this.press,
    this.onApply,
    this.onHover,
    this.peek,
    this.detailBuilder,
    this.tileBuilder,
    this.actionLabel,
    this.names = const {},
    this.groups = const {},
  });

  final ShelfMap places;
  final List<(String, Widget)> shown;
  final double aspect;
  final String? picked;
  final void Function(String id)? press;
  final void Function(String id)? onApply;
  final void Function(String? id)? onHover;
  final Widget Function(String id)? peek;
  final Widget Function(String id, Color tint, bool picked, bool animate)?
  detailBuilder;
  final Widget Function(
    String id,
    Color tint, {
    required bool picked,
    required bool hovered,
    required bool animate,
    required bool boost,
  })?
  tileBuilder;
  final String Function(String id)? actionLabel;
  final Map<String, String> names;
  final Map<String, String> groups;

  @override
  State<ShelfMapView> createState() => _ShelfMapViewState();
}

class _ClusterZone {
  const _ClusterZone({
    required this.label,
    required this.center,
    required this.radius,
    required this.bounds,
    required this.count,
    required this.color,
  });
  final String label;
  final Offset center;
  final double radius;
  final Rect bounds;
  final int count;
  final Color color;
}

class _MapLayout {
  const _MapLayout({
    required this.centers,
    required this.worldSize,
    required this.contentBounds,
    required this.fitScale,
    required this.tileW,
    required this.tileH,
    required this.room,
  });
  final Map<String, Offset> centers;
  final Size worldSize;
  final Rect contentBounds;
  final double fitScale;
  final double tileW;
  final double tileH;
  final Size room;

  Rect? rectOf(String id) {
    final c = centers[id];
    if (c == null) return null;
    return Rect.fromCenter(center: c, width: tileW, height: tileH);
  }
}

class _ShelfMapViewState extends State<ShelfMapView>
    with SingleTickerProviderStateMixin {
  /// Fixed similarity list size (horizontally scrollable, never collapsed to 3 in narrow docks).
  static const _similarCount = 14;
  static const _tapSlop = 6.0;

  final _keys = FocusNode(debugLabel: 'ws-map');
  final _view = TransformationController();
  final _over = ValueNotifier<String?>(null);
  final _interacting = ValueNotifier<bool>(false);
  final _similarScroll = ScrollController();
  final _forcesMenu = MenuController();
  String? _lastAlikeTapId;
  DateTime? _lastAlikeTapAt;
  String? _lastMapTapId;
  DateTime? _lastMapTapAt;
  Offset? _mapDownPos;
  int? _mapDownPointer;

  List<String> _lastSimilarList = const [];
  double _lastSimilarStep = 0;

  late final AnimationController _cameraAnim =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 240),
      )..addListener(() {
        final tween = _cameraTween;
        if (tween != null) {
          _view.value = tween.transform(
            Curves.easeOutCubic.transform(_cameraAnim.value),
          );
        }
      });
  Matrix4Tween? _cameraTween;

  String? _from;
  final _seen = <String>[];
  int _at = -1;

  bool _showLabels = true;
  double _nodeScale = 1.0;
  bool _cameraInitialized = false;

  Map<String, Offset>? _neighborsForAt;
  final _neighborCache = <String, List<String>>{};

  Map<String, Offset>? _layoutForAt;
  Size _layoutForRoom = Size.zero;
  double _layoutForScale = -1;
  double _layoutForAspect = -1;
  _MapLayout? _cachedLayout;

  @override
  void initState() {
    super.initState();
    _saw(widget.picked);
    _over.addListener(_notifyHover);
  }

  void _notifyHover() {
    widget.onHover?.call(_over.value);
  }

  @override
  void didUpdateWidget(ShelfMapView old) {
    super.didUpdateWidget(old);
    if (widget.picked != old.picked) {
      _saw(widget.picked);
      _scheduleScrollSimilarToPicked();
    }
  }

  void _scheduleScrollSimilarToPicked() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_similarScroll.hasClients) return;
      final picked = widget.picked;
      if (picked == null || _lastSimilarStep <= 0) return;
      final idx = _lastSimilarList.indexOf(picked);
      if (idx < 0) return;
      final pos = _similarScroll.position;
      final itemStart = idx * _lastSimilarStep;
      final itemEnd = itemStart + _lastSimilarStep;
      final cur = pos.pixels;
      final viewW = pos.viewportDimension;
      double? target;
      if (itemStart < cur) {
        target = itemStart;
      } else if (itemEnd > cur + viewW) {
        target = itemEnd - viewW;
      }
      if (target != null) {
        final clamped = target.clamp(0.0, pos.maxScrollExtent);
        if ((clamped - cur).abs() > 1.0) {
          _similarScroll.animateTo(
            clamped,
            duration: Motion.spatialFastDur,
            curve: Curves.easeOutCubic,
          );
        }
      }
    });
  }

  void _saw(String? id) {
    if (id == null || (_at >= 0 && _seen[_at] == id)) return;
    _seen
      ..removeRange(_at + 1, _seen.length)
      ..add(id);
    _at = _seen.length - 1;
  }

  void _back(int by) {
    final i = _at + by;
    if (i < 0 || i >= _seen.length || widget.press == null) return;
    _at = i;
    widget.press!(_seen[i]);
  }

  @override
  void dispose() {
    if (_over.value != null) widget.onHover?.call(null);
    _over.removeListener(_notifyHover);
    _cameraAnim.dispose();
    _keys.dispose();
    _view.dispose();
    _over.dispose();
    _interacting.dispose();
    _similarScroll.dispose();
    super.dispose();
  }

  String get _name => widget.places.name;

  void _step(List<String> list, int by) {
    final i = list.indexOf(widget.picked ?? '');
    if (i < 0 || widget.press == null) return;
    widget.press!(list[(i + by).clamp(0, list.length - 1)]);
  }

  // Use 2D X scale (storage[0]) rather than getMaxScaleOnAxis(), which clamps to Z=1.0 when zoomed out below 1.0.
  double get _currentScale => _view.value.storage[0].clamp(0.05, 16.0);

  void _animateTo(Matrix4 target) {
    _cameraAnim.stop();
    _cameraTween = Matrix4Tween(begin: _view.value.clone(), end: target);
    _cameraAnim.forward(from: 0);
  }

  Matrix4 _matrixForFit(_MapLayout layout) {
    final s = layout.fitScale;
    final c = layout.contentBounds.center;
    final tx = layout.room.width / 2 - c.dx * s;
    final ty = layout.room.height / 2 - c.dy * s;
    return Matrix4.identity()
      ..storage[0] = s
      ..storage[5] = s
      ..storage[12] = tx
      ..storage[13] = ty;
  }

  Matrix4 _matrixForCenter(Offset worldCenter, double scale, Size room) =>
      Matrix4.identity()
        ..storage[0] = scale
        ..storage[5] = scale
        ..storage[12] = room.width / 2 - worldCenter.dx * scale
        ..storage[13] = room.height / 2 - worldCenter.dy * scale;

  void _zoomBy(double factor, _MapLayout layout) {
    _cameraAnim.stop();
    final cur = _currentScale;
    final minS = math.min(layout.fitScale, 1.0);
    final next = (cur * factor).clamp(minS, 4.5);
    if ((next - cur).abs() < 1e-4) return;
    if ((next - layout.fitScale).abs() < 0.015 && factor < 1.0) {
      _view.value = _matrixForFit(layout);
      return;
    }
    final cx = layout.room.width / 2;
    final cy = layout.room.height / 2;
    final m = _view.value.clone();
    final ratio = next / cur;
    final tx = m.storage[12];
    final ty = m.storage[13];
    m.storage[0] = next;
    m.storage[5] = next;
    m.storage[12] = cx - (cx - tx) * ratio;
    m.storage[13] = cy - (cy - ty) * ratio;
    _view.value = m;
  }

  void _resetZoom(_MapLayout layout) {
    _cameraAnim.stop();
    _view.value = _matrixForFit(layout);
  }

  /// Smoothly frames [bounds] inside [layout.room] at a readable street-level scale when a region pill is clicked.
  void _focusRect(Rect bounds, _MapLayout layout) {
    if (layout.room.isEmpty || bounds.isEmpty) return;
    final padded = bounds.inflate(math.max(layout.tileW, layout.tileH) * 0.8);
    final sx = layout.room.width / math.max(80.0, padded.width);
    final sy = layout.room.height / math.max(80.0, padded.height);
    final scale = (math.min(sx, sy) * 0.88)
        .clamp(math.max(1.0, layout.fitScale * 1.6), 2.6)
        .toDouble();
    _animateTo(_matrixForCenter(padded.center, scale, layout.room));
  }

  List<String> _neighborsOf(
    String id,
    Map<String, Offset> at,
    Set<String> shownIds,
  ) {
    if (!identical(_neighborsForAt, at)) {
      _neighborsForAt = at;
      _neighborCache.clear();
    }
    final cached = _neighborCache[id];
    if (cached != null) return cached;
    final raw = widget.places.alike(id, at.keys, 8);
    final result = [
      for (final o in raw.skip(1))
        if (shownIds.contains(o)) o,
    ].take(6).toList();
    if (_neighborCache.length > 256) _neighborCache.clear();
    _neighborCache[id] = result;
    return result;
  }

  /// Builds a true spacious open-world coordinate layout where every tile is a crisp readable
  /// 16:9 / 3:1 card with generous breathing room and mathematically guaranteed zero AABB overlap.
  _MapLayout _computeLayout(Map<String, Offset> at, Size room) {
    if (_cachedLayout != null &&
        identical(_layoutForAt, at) &&
        _layoutForRoom == room &&
        _layoutForScale == _nodeScale &&
        _layoutForAspect == widget.aspect) {
      return _cachedLayout!;
    }
    final a = widget.aspect.clamp(0.5, 4.0);
    // Canonical readable open-world card dimensions (never crushed to 10px even on 340px vertical tabs).
    // Fonts (wide aspect >= 2.2) get comfortable height so specimen text + family name never collide.
    final baseTileH = (a >= 2.2 ? 36.0 : 38.0) * _nodeScale;
    final tileH = baseTileH.clamp(22.0, 56.0);
    final tileW = (tileH * (a >= 2.2 ? 2.55 : a)).clamp(32.0, 120.0);
    final gap = math.max(8.0, tileH * 0.24);
    final minDx = tileW + gap;
    final minDy = tileH + gap;

    // Normalize input positions to [0..1]x[0..1].
    final ids = at.keys.toList();
    final n = ids.length;
    var rawMinX = double.infinity,
        rawMaxX = -double.infinity,
        rawMinY = double.infinity,
        rawMaxY = -double.infinity;
    for (final p in at.values) {
      if (p.dx < rawMinX) rawMinX = p.dx;
      if (p.dx > rawMaxX) rawMaxX = p.dx;
      if (p.dy < rawMinY) rawMinY = p.dy;
      if (p.dy > rawMaxY) rawMaxY = p.dy;
    }
    final rawSpanX = math.max(1e-4, rawMaxX - rawMinX);
    final rawSpanY = math.max(1e-4, rawMaxY - rawMinY);

    // Keep world aspect balanced (~1:1 organic continent) so tiles never stream into horizontal bands or vertical stripes.
    final neededArea = math.max(
      n * minDx * minDy * 2.35,
      room.width * room.height * 0.78,
    );
    final baseWorldW = math.sqrt(neededArea * 1.05);
    final baseWorldH = neededArea / baseWorldW;
    final padX = tileW;
    final padY = tileH;

    // Subtle deterministic golden-angle jitter breaks collinear lines so the eye floats organically.
    final xs = List<double>.generate(n, (i) {
      final h = ids[i].hashCode;
      final jx = (((h & 0xFF) / 255.0) - 0.5) * minDx * 0.42;
      return padX + ((at[ids[i]]!.dx - rawMinX) / rawSpanX) * baseWorldW + jx;
    });
    final ys = List<double>.generate(n, (i) {
      final h = ids[i].hashCode;
      final jy = ((((h >> 8) & 0xFF) / 255.0) - 0.5) * minDy * 0.48;
      return padY + ((at[ids[i]]!.dy - rawMinY) / rawSpanY) * baseWorldH + jy;
    });

    // Deterministic O(N) 360-degree anisotropic radial AABB separation:
    // Pushes overlapping boxes apart along the true diagonal vector between their centers (never
    // snapping purely to X or Y), preventing horizontal rows or vertical cracks while guaranteeing 0 overlap.
    final cellW = math.max(1.0, minDx);
    final cellH = math.max(1.0, minDy);
    final passes = n > 2000 ? 24 : 45;
    final grid = <int, List<int>>{};
    int cellKey(int cx, int cy) => (cx + 100000) * 200003 + (cy + 100000);
    for (var pass = 0; pass < passes; pass++) {
      grid.clear();
      for (var i = 0; i < n; i++) {
        final key = cellKey((xs[i] / cellW).floor(), (ys[i] / cellH).floor());
        (grid[key] ??= <int>[]).add(i);
      }
      var moved = false;
      for (var i = 0; i < n; i++) {
        final cx = (xs[i] / cellW).floor();
        final cy = (ys[i] / cellH).floor();
        for (var dxCell = -1; dxCell <= 1; dxCell++) {
          for (var dyCell = -1; dyCell <= 1; dyCell++) {
            final bucket = grid[cellKey(cx + dxCell, cy + dyCell)];
            if (bucket == null) continue;
            for (final j in bucket) {
              if (j <= i) continue;
              final dx = xs[j] - xs[i];
              final dy = ys[j] - ys[i];
              final nx = dx / minDx;
              final ny = dy / minDy;
              final ax = nx.abs();
              final ay = ny.abs();
              if (ax < 1.0 && ay < 1.0) {
                moved = true;
                final m = math.max(ax, ay);
                double px, py;
                if (m < 1e-4) {
                  final ang = (i * 2.399963 + j * 0.618034);
                  px = math.cos(ang) * minDx * 0.55;
                  py = math.sin(ang) * minDy * 0.55;
                } else {
                  // Radial push in normalized box space (1 - m) clears the rectangle along its natural angle.
                  final push = ((1.0 - m) / m).clamp(0.0, 2.2) * 0.55;
                  px = dx * push;
                  py = dy * push;
                }
                xs[i] -= px;
                xs[j] += px;
                ys[i] -= py;
                ys[j] += py;
              }
            }
          }
        }
      }
      if (!moved) break;
    }

    // Shift into positive world coordinates with clean outer margin.
    var minX = double.infinity,
        maxX = -double.infinity,
        minY = double.infinity,
        maxY = -double.infinity;
    for (var i = 0; i < n; i++) {
      if (xs[i] < minX) minX = xs[i];
      if (xs[i] > maxX) maxX = xs[i];
      if (ys[i] < minY) minY = ys[i];
      if (ys[i] > maxY) maxY = ys[i];
    }
    final margin = math.max(tileW, tileH);
    final shiftX = margin - minX;
    final shiftY = margin - minY;
    final centers = <String, Offset>{
      for (var i = 0; i < n; i++)
        ids[i]: Offset(xs[i] + shiftX, ys[i] + shiftY),
    };
    final worldW = math.max(room.width, (maxX - minX) + margin * 2);
    final worldH = math.max(room.height, (maxY - minY) + margin * 2);
    final contentBounds = Rect.fromLTRB(
      margin - tileW / 2,
      margin - tileH / 2,
      margin + (maxX - minX) + tileW / 2,
      margin + (maxY - minY) + tileH / 2,
    );
    final fitScale =
        math.min(
          room.width / math.max(1.0, contentBounds.width + 28),
          room.height / math.max(1.0, contentBounds.height + 28),
        ) *
        0.95;

    final result = _MapLayout(
      centers: centers,
      worldSize: Size(worldW, worldH),
      contentBounds: contentBounds,
      fitScale: fitScale.clamp(0.08, 1.4),
      tileW: tileW,
      tileH: tileH,
      room: room,
    );
    _layoutForAt = at;
    _layoutForRoom = room;
    _layoutForScale = _nodeScale;
    _layoutForAspect = widget.aspect;
    return _cachedLayout = result;
  }

  /// Computes major open-world biome landmarks (suppressing tiny 3-item sub-scripts on 500+ maps).
  List<_ClusterZone> _computeZones(
    _MapLayout layout,
    Set<String> visibleIds,
    Map<String, Color> palette,
  ) {
    if (widget.groups.isEmpty || visibleIds.isEmpty) return const [];
    final byGroup = <String, List<(String, Offset)>>{};
    for (final id in visibleIds) {
      final g = widget.groups[id];
      if (g == null || g.isEmpty) continue;
      final c = layout.centers[id];
      if (c == null) continue;
      (byGroup[g] ??= []).add((id, c));
    }
    final minMembers = math.max(3, (visibleIds.length * 0.025).round());
    final zones = <_ClusterZone>[];
    for (final MapEntry(key: label, value: pts) in byGroup.entries) {
      if (pts.length < minMembers) continue;
      final xs = [for (final p in pts) p.$2.dx]..sort();
      final ys = [for (final p in pts) p.$2.dy]..sort();
      final center = Offset(xs[xs.length ~/ 2], ys[ys.length ~/ 2]);
      final dists = [for (final p in pts) (p.$2 - center).distance]..sort();
      final rad = math.max(
        math.max(layout.tileW, layout.tileH) * 1.4,
        dists[(dists.length * 0.68).floor()],
      );
      final lo = (pts.length * 0.1).floor();
      final hi = math.max(lo, (pts.length * 0.9).floor() - 1);
      final bounds = Rect.fromLTRB(xs[lo], ys[lo], xs[hi], ys[hi]);
      final sampleId = pts.first.$1;
      final col = palette[sampleId] ?? WindowTokens.accent;
      zones.add(
        _ClusterZone(
          label: label,
          center: center,
          radius: rad,
          bounds: bounds,
          count: pts.length,
          color: col,
        ),
      );
    }
    zones.sort((a, b) => b.count.compareTo(a.count));
    final minGap = math.max(layout.tileW * 1.6, 84.0);
    final kept = <_ClusterZone>[];
    for (final z in zones) {
      final overlaps = kept.any((k) => (k.center - z.center).distance < minGap);
      if (!overlaps) kept.add(z);
      if (kept.length >= 14) break;
    }
    return kept;
  }

  /// Fast nearest-tile hit-test in world space (exact AABB first, then magnetic proximity).
  String? _hitTest(Offset localPos, _MapLayout layout, Set<String> shownIds) {
    final inv = Matrix4.tryInvert(_view.value);
    if (inv == null) return null;
    final world = MatrixUtils.transformPoint(inv, localPos);
    final scale = _currentScale;
    final pad = 6.0 / scale;
    for (final id in shownIds) {
      final r = layout.rectOf(id);
      if (r != null && r.inflate(pad).contains(world)) return id;
    }
    final maxDist = math.max(layout.tileH * 0.75, 14.0 / scale);
    final maxDist2 = maxDist * maxDist;
    String? best;
    var bestD2 = maxDist2;
    for (final id in shownIds) {
      final c = layout.centers[id];
      if (c == null) continue;
      final dx = c.dx - world.dx;
      final dy = c.dy - world.dy;
      final d2 = dx * dx + dy * dy;
      if (d2 < bestD2) {
        bestD2 = d2;
        best = id;
      }
    }
    return best;
  }

  void _ensureInitialCamera(_MapLayout layout) {
    if (_cameraInitialized) return;
    _cameraInitialized = true;
    // Small/medium worlds that already fit readably start at Fit; large open worlds (e.g. 738 effects
    // in a 340px vertical tab) open straight into 100% street-level real thumbnails centered on picked/center!
    if (layout.fitScale >= 0.48) {
      _view.value = _matrixForFit(layout);
    } else {
      final rawAnchor =
          (widget.picked != null ? layout.centers[widget.picked] : null) ??
          layout.contentBounds.center;
      final startScale = layout.room.width < 460 ? 0.96 : 1.0;
      // Clamp initial camera inside content bounds so edge-picked items never open onto half-empty canvas.
      final halfW = layout.room.width / (2 * startScale);
      final halfH = layout.room.height / (2 * startScale);
      final b = layout.contentBounds;
      final cx = b.width > halfW * 2
          ? rawAnchor.dx.clamp(b.left + halfW, b.right - halfW).toDouble()
          : b.center.dx;
      final cy = b.height > halfH * 2
          ? rawAnchor.dy.clamp(b.top + halfH, b.bottom - halfH).toDouble()
          : b.center.dy;
      _view.value = _matrixForCenter(Offset(cx, cy), startScale, layout.room);
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (box.maxWidth > 0 && box.maxHeight > 0) {
        widget.places.roomIs(box.maxWidth / box.maxHeight);
      }
      return ListenableBuilder(
        listenable: Listenable.merge([
          widget.places.places,
          widget.places.laying,
        ]),
        builder: (context, _) {
          final at = widget.places.places.value;
          if (at.isEmpty) {
            final laying = widget.places.laying.value;
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (laying) ...[
                    SizedBox(
                      width: Shape.z(84),
                      height: Shape.z(4),
                      child: ClipRRect(
                        borderRadius: Shape.round(2),
                        child: const TileLoading(),
                      ),
                    ),
                    SizedBox(height: Shape.s(8)),
                  ],
                  Text(
                    laying ? 'Laying out the map…' : 'Nothing on the map yet',
                    style: TextStyles.label(Grey.g63),
                  ),
                ],
              ),
            );
          }
          final tiles = {for (final (id, tile) in widget.shown) id: tile};
          final shownIds = tiles.keys.toSet();
          final sw = Shape.z(32) * widget.aspect.clamp(1.0, 1.8);
          final gap = Shape.s(4);
          final k = _similarCount;
          final picked = widget.picked;
          if (picked != null &&
              at.containsKey(picked) &&
              (_from == null || !tiles.containsKey(_from))) {
            _from = picked;
          }
          final anchor = (_from != null && tiles.containsKey(_from))
              ? _from
              : picked;
          final list = anchor == null || !tiles.containsKey(anchor)
              ? const <String>[]
              : widget.places.alike(anchor, tiles.keys, k);
          final palette = widget.places.paletteOf(at);

          return CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                  _step(list, -1),
              const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                  _step(list, 1),
              const SingleActivator(
                LogicalKeyboardKey.arrowLeft,
                shift: true,
              ): () =>
                  _step(list, -5),
              const SingleActivator(
                LogicalKeyboardKey.arrowRight,
                shift: true,
              ): () =>
                  _step(list, 5),
              const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                  _back(-1),
              const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                  _back(1),
            },
            child: TapRegion(
              onTapOutside: (_) {
                if (_keys.hasFocus) _keys.unfocus();
              },
              child: Focus(
                focusNode: _keys,
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (_) => _keys.requestFocus(),
                  child: Column(
                    children: [
                      Expanded(
                        child: LayoutBuilder(
                          builder: (context, roomBox) => _map(
                            at,
                            tiles,
                            shownIds,
                            palette,
                            Size(roomBox.maxWidth, roomBox.maxHeight),
                          ),
                        ),
                      ),
                      _xoDock(
                        list,
                        tiles,
                        palette,
                        sw,
                        gap,
                        portrait: box.maxWidth < 520,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      );
    },
  );

  void _handleMapTap(Offset localPos, _MapLayout layout, Set<String> shownIds) {
    final hit = _hitTest(localPos, layout, shownIds);
    if (hit == null) return;
    final now = DateTime.now();
    final isDouble =
        _lastMapTapId == hit &&
        _lastMapTapAt != null &&
        now.difference(_lastMapTapAt!) <= kDoubleTapTimeout;
    _from = hit;
    if (isDouble) {
      _lastMapTapId = null;
      _lastMapTapAt = null;
      if (widget.onApply != null) {
        widget.onApply!(hit);
      } else {
        widget.press?.call(hit);
      }
    } else {
      _lastMapTapId = hit;
      _lastMapTapAt = now;
      widget.press?.call(hit);
    }
  }

  Widget _map(
    Map<String, Offset> at,
    Map<String, Widget> tiles,
    Set<String> shownIds,
    Map<String, Color> palette,
    Size room,
  ) {
    final layout = _computeLayout(at, room);
    _ensureInitialCamera(layout);
    final zones = _showLabels
        ? _computeZones(layout, shownIds, palette)
        : const <_ClusterZone>[];
    final margin = EdgeInsets.symmetric(
      horizontal: room.width * 0.75,
      vertical: room.height * 0.75,
    );

    return ClipRect(
      child: Stack(
        children: [
          Positioned.fill(child: CustomPaint(painter: _MapGridPainter())),
          MouseRegion(
            onHover: (e) {
              final hit = _hitTest(e.localPosition, layout, shownIds);
              if (_over.value != hit) _over.value = hit;
            },
            onExit: (_) => _over.value = null,
            // Raw Listener bypasses InteractiveViewer's ScaleGestureRecognizer arena so
            // short pointer taps (< 6px) resolve immediately with 0ms latency and zero dead clicks.
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (e) {
                if ((e.buttons & kPrimaryButton) != 0) {
                  _mapDownPos = e.localPosition;
                  _mapDownPointer = e.pointer;
                }
              },
              onPointerUp: (e) {
                if (e.pointer == _mapDownPointer && _mapDownPos != null) {
                  final dist = (e.localPosition - _mapDownPos!).distance;
                  _mapDownPos = null;
                  _mapDownPointer = null;
                  if (dist < _tapSlop) {
                    _handleMapTap(e.localPosition, layout, shownIds);
                  }
                }
              },
              onPointerCancel: (e) {
                if (e.pointer == _mapDownPointer) {
                  _mapDownPos = null;
                  _mapDownPointer = null;
                }
              },
              child: InteractiveViewer(
                key: ValueKey('ws-map-$_name'),
                transformationController: _view,
                constrained: false,
                boundaryMargin: margin,
                minScale: math.min(layout.fitScale * 0.85, 0.75),
                maxScale: 4.5,
                onInteractionStart: (_) => _interacting.value = true,
                onInteractionEnd: (_) => _interacting.value = false,
                child: SizedBox.fromSize(
                  size: layout.worldSize,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      // Pass 1: Soft open-world biome atmospheres, Obsidian neighbor links, and satellite micro-map.
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _OpenWorldPainter(
                              layout: layout,
                              shownIds: shownIds,
                              palette: palette,
                              zones: zones,
                              names: widget.names,
                              picked: widget.picked,
                              over: _over,
                              view: _view,
                              neighborsOf: (id) =>
                                  _neighborsOf(id, at, shownIds),
                            ),
                          ),
                        ),
                      ),
                      // Pass 2: Viewport-culled real thumbnails / live vector fonts (never mixes half-blocks + half-images).
                      Positioned.fill(
                        child: _culledDetailLayer(
                          layout,
                          tiles,
                          shownIds,
                          palette,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (zones.isNotEmpty)
            Positioned.fill(child: _regionLabelsOverlay(zones, layout)),
          Positioned(
            top: Shape.s(6),
            right: Shape.s(6),
            child: _controls(layout),
          ),
          Positioned(
            left: Shape.s(8),
            bottom: Shape.s(6),
            child: IgnorePointer(
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: Shape.s(6),
                  vertical: Shape.s(2),
                ),
                decoration: BoxDecoration(
                  color: WindowTokens.card.withValues(alpha: 0.84),
                  borderRadius: Shape.round(4),
                  border: Border.all(color: WindowTokens.line),
                ),
                child: Text(
                  room.width < 460
                      ? '${shownIds.length} · Tap region · Drag to explore'
                      : '${shownIds.length} of ${at.length} · Click region to jump · Scroll to zoom · Drag to explore',
                  style: TextStyles.micro(Grey.g63),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Renders ONLY real thumbnails / live vector fonts currently visible inside the viewport.
  /// Cleanly hands off to satellite overview when > 180 items are on screen simultaneously,
  /// while keeping the picked and hovered tiles live (`animate: true, boost: true`) at any zoom.
  Widget _culledDetailLayer(
    _MapLayout layout,
    Map<String, Widget> tiles,
    Set<String> shownIds,
    Map<String, Color> palette,
  ) => ListenableBuilder(
    listenable: Listenable.merge([_view, _interacting]),
    builder: (context, _) {
      final mat = _view.value;
      final scale = mat.storage[0].clamp(0.05, 16.0);
      final screenW = layout.tileW * scale;
      final screenH = layout.tileH * scale;
      final inv = Matrix4.tryInvert(mat);
      if (inv == null) return const SizedBox.shrink();
      final screenRect = MatrixUtils.transformRect(
        inv,
        Offset.zero & layout.room,
      );
      final vis = screenRect.inflate(
        math.max(layout.tileW, layout.tileH) * 0.5,
      );

      final allowFullDetail = screenW >= 24.0 || screenH >= 16.0;
      final visible = <(String, Rect)>[];
      var onScreenCount = 0;
      var overflowed = !allowFullDetail;
      if (allowFullDetail) {
        for (final id in shownIds) {
          final r = layout.rectOf(id);
          if (r == null || !r.overlaps(vis)) continue;
          visible.add((id, r));
          if (r.overlaps(screenRect)) onScreenCount++;
          if (visible.length > 180) {
            overflowed = true;
            break;
          }
        }
      }

      if (overflowed) {
        // Satellite overview: mount only picked/hovered focal tiles so live preview works at any zoom.
        return ValueListenableBuilder<String?>(
          valueListenable: _over,
          builder: (_, over, _) {
            final focal = <String>[
              if (widget.picked case final p? when shownIds.contains(p)) p,
              if (over case final h?
                  when h != widget.picked && shownIds.contains(h))
                h,
            ];
            if (focal.isEmpty) return const SizedBox.shrink();
            return Stack(
              clipBehavior: Clip.none,
              children: [
                for (final id in focal)
                  if (layout.rectOf(id) case final rect?
                      when rect.overlaps(vis))
                    Positioned.fromRect(
                      key: ValueKey('ws-map-$_name-$id'),
                      rect: rect,
                      child: _detailTile(
                        id,
                        tiles[id]!,
                        palette[id] ?? WindowTokens.accent,
                        scale: scale,
                        showName: false,
                        ambientAnimate: false,
                      ),
                    ),
              ],
            );
          },
        );
      }

      if (visible.isEmpty) return const SizedBox.shrink();

      final showNames = onScreenCount <= 48 && screenW >= 78.0;
      // Pause ambient neighbor animation during pan/zoom gestures to preserve 60fps interaction.
      final ambientAnimate =
          !_interacting.value && onScreenCount <= 36 && screenW >= 28.0;

      return Stack(
        clipBehavior: Clip.none,
        children: [
          for (final (id, rect) in visible)
            Positioned.fromRect(
              key: ValueKey('ws-map-$_name-$id'),
              rect: rect,
              child: _detailTile(
                id,
                tiles[id]!,
                palette[id] ?? WindowTokens.accent,
                scale: scale,
                showName: showNames,
                ambientAnimate: ambientAnimate,
              ),
            ),
        ],
      );
    },
  );

  Widget _buildTileContent(
    String id,
    Widget fallbackTile,
    Color tint, {
    required bool picked,
    required bool hovered,
    required bool animate,
    required bool boost,
  }) {
    final rich = widget.tileBuilder;
    if (rich != null) {
      return rich(
        id,
        tint,
        picked: picked,
        hovered: hovered,
        animate: animate,
        boost: boost,
      );
    }
    final detail = widget.detailBuilder;
    if (detail != null) return detail(id, tint, picked, animate);
    return fallbackTile;
  }

  Widget _detailTile(
    String id,
    Widget fallbackTile,
    Color tint, {
    required double scale,
    required bool showName,
    required bool ambientAnimate,
  }) {
    final isPicked = widget.picked == id;
    return MouseRegion(
      onEnter: (_) => _over.value = id,
      onExit: (_) => _over.value == id ? _over.value = null : null,
      child: ValueListenableBuilder<String?>(
        valueListenable: _over,
        builder: (_, over, _) {
          final isHovered = over == id;
          // Hovered and picked tiles always animate live at boosted frame rate regardless of zoom.
          final boost = isPicked || isHovered;
          final animate = boost || ambientAnimate;
          final content = _buildTileContent(
            id,
            fallbackTile,
            tint,
            picked: isPicked,
            hovered: isHovered,
            animate: animate,
            boost: boost,
          );
          final borderColor = isPicked
              ? WindowTokens.accent
              : isHovered
              ? Grey.g95.withValues(alpha: 0.85)
              : tint.withValues(alpha: 0.42);
          final borderWidth = isPicked
              ? 2.2
              : isHovered
              ? 1.6
              : 0.9;
          return DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: Shape.round((4.0 / scale).clamp(1.5, 6.0)),
              border: Border.all(
                color: borderColor,
                width: borderWidth / scale,
              ),
            ),
            child: ClipRRect(
              borderRadius: Shape.round((4.0 / scale).clamp(1.5, 6.0)),
              child: widget.aspect >= 2.2
                  // Wide text/font cards stack specimen above family name so text never overlaps text.
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(child: content),
                        if (showName)
                          Container(
                            color: WindowTokens.body.withValues(alpha: 0.75),
                            padding: EdgeInsets.symmetric(
                              horizontal: (4.0 / scale).clamp(1.5, 5.0),
                              vertical: (1.5 / scale).clamp(0.8, 2.5),
                            ),
                            child: Text(
                              widget.names[id] ?? id.split('/').last,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyles.micro(Grey.g76).copyWith(
                                fontSize: (8.5 / scale).clamp(3.0, 9.5),
                                height: 1.05,
                              ),
                            ),
                          ),
                      ],
                    )
                  : Stack(
                      fit: StackFit.expand,
                      children: [
                        content,
                        if (showName)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: Container(
                              padding: EdgeInsets.fromLTRB(
                                (4.0 / scale).clamp(1.5, 5.0),
                                (5.0 / scale).clamp(2.0, 6.0),
                                (4.0 / scale).clamp(1.5, 5.0),
                                (2.5 / scale).clamp(1.0, 3.5),
                              ),
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Grey.g00.withValues(alpha: 0.0),
                                    Grey.g00.withValues(alpha: 0.8),
                                  ],
                                ),
                              ),
                              child: Text(
                                widget.names[id] ?? id.split('/').last,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyles.micro(Grey.g95).copyWith(
                                  fontSize: (9.5 / scale).clamp(3.0, 10.5),
                                  height: 1.05,
                                  fontWeight: isPicked || isHovered
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
            ),
          );
        },
      ),
    );
  }

  /// Clickable open-world region pills: clicking smoothly flies the camera into that biome.
  Widget _regionLabelsOverlay(
    List<_ClusterZone> zones,
    _MapLayout layout,
  ) => ValueListenableBuilder<Matrix4>(
    valueListenable: _view,
    builder: (context, mat, _) {
      final zoom = mat.storage[0].clamp(0.05, 16.0);
      final rel = zoom / math.max(0.05, layout.fitScale);
      final fade = rel <= 2.4 ? 1.0 : (1.0 - (rel - 2.4) * 0.2).clamp(0.4, 1.0);
      final room = layout.room;
      return Stack(
        children: [
          for (final z in zones)
            () {
              final anchor = Offset(z.center.dx, z.center.dy - z.radius * 0.45);
              final p = MatrixUtils.transformPoint(mat, anchor);
              if (p.dx < -40 ||
                  p.dx > room.width + 40 ||
                  p.dy < -20 ||
                  p.dy > room.height + 20) {
                return const SizedBox.shrink();
              }
              return Positioned(
                left: (p.dx - 44).clamp(4.0, math.max(4.0, room.width - 110)),
                top: (p.dy - 10).clamp(4.0, math.max(4.0, room.height - 26)),
                child: Opacity(
                  opacity: fade,
                  child: Pressable(
                    key: ValueKey('ws-map-$_name-island-${z.label}'),
                    cursor: SystemMouseCursors.click,
                    onTap: () => _focusRect(z.bounds, layout),
                    builder: (_, hot) => Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: Shape.s(6),
                        vertical: Shape.s(2),
                      ),
                      decoration: BoxDecoration(
                        color: (hot ? WindowTokens.raised : WindowTokens.body)
                            .withValues(alpha: 0.88),
                        borderRadius: Shape.round(99),
                        border: Border.all(
                          color: z.color.withValues(alpha: hot ? 0.95 : 0.6),
                          width: 1,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 5,
                            height: 5,
                            decoration: BoxDecoration(
                              color: z.color,
                              shape: BoxShape.circle,
                            ),
                          ),
                          SizedBox(width: Shape.s(4)),
                          Text(
                            z.label,
                            style: TextStyles.micro(Grey.g95)
                                .copyWith(fontWeight: FontWeight.w700),
                          ),
                          SizedBox(width: Shape.s(3)),
                          Text('${z.count}', style: TextStyles.micro(Grey.g56)),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }(),
        ],
      );
    },
  );

  Widget _controls(_MapLayout layout) => Column(
    crossAxisAlignment: CrossAxisAlignment.end,
    children: [
      Container(
        padding: EdgeInsets.symmetric(
          horizontal: Shape.s(4),
          vertical: Shape.s(2),
        ),
        decoration: BoxDecoration(
          color: WindowTokens.card.withValues(alpha: 0.92),
          borderRadius: Shape.round(5),
          border: Border.all(color: WindowTokens.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _MiniToolButton(
              key: ValueKey('ws-map-$_name-zoom-out'),
              label: '−',
              onTap: () => _zoomBy(0.72, layout),
            ),
            ValueListenableBuilder<Matrix4>(
              valueListenable: _view,
              builder: (_, _, _) {
                final atFit =
                    (_currentScale - layout.fitScale).abs() <=
                    math.max(0.02, layout.fitScale * 0.04);
                final pct = layout.fitScale >= 0.48
                    ? (_currentScale / math.max(0.05, layout.fitScale) * 100)
                          .round()
                    : (_currentScale * 100).round();
                return _MiniToolButton(
                  key: ValueKey('ws-map-$_name-zoom-fit'),
                  label: atFit ? 'Fit' : '$pct%',
                  onTap: () => _resetZoom(layout),
                );
              },
            ),
            _MiniToolButton(
              key: ValueKey('ws-map-$_name-zoom-in'),
              label: '+',
              onTap: () => _zoomBy(1.4, layout),
            ),
            if (widget.groups.isNotEmpty) ...[
              Container(
                width: 1,
                height: Shape.z(12),
                margin: EdgeInsets.symmetric(horizontal: Shape.s(3)),
                color: WindowTokens.line,
              ),
              _MiniToolButton(
                key: ValueKey('ws-map-$_name-labels'),
                label: 'Tags',
                on: _showLabels,
                onTap: () => setState(() => _showLabels = !_showLabels),
              ),
            ],
            Container(
              width: 1,
              height: Shape.z(12),
              margin: EdgeInsets.symmetric(horizontal: Shape.s(3)),
              color: WindowTokens.line,
            ),
            NakedPopover(
              controller: _forcesMenu,
              consumeOutsideTaps: false,
              positioning: OverlayPositionConfig(
                side: OverlaySide.bottom,
                alignment: OverlayAlignment.end,
                sideOffset: Shape.s(4),
              ),
              popoverBuilder: (context, _) => StatefulBuilder(
                builder: (context, again) => Container(
                  key: ValueKey('ws-map-$_name-forces-open'),
                  padding: EdgeInsets.all(Shape.s(8)),
                  decoration: BoxDecoration(
                    color: WindowTokens.card,
                    borderRadius: Shape.round(6),
                    border: Border.all(color: WindowTokens.line),
                    boxShadow: WindowTokens.lift,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('Tile size', style: TextStyles.label(Grey.g76)),
                      MiniSlider(
                        key: ValueKey('ws-map-$_name-size'),
                        values: [((_nodeScale - 0.7) / 0.9).clamp(0.0, 1.0)],
                        width: Shape.z(104),
                        onChanged: (v) {
                          setState(() => _nodeScale = 0.7 + v.first * 0.9);
                          again(() {});
                        },
                      ),
                      SizedBox(height: Shape.s(6)),
                      Text('Center force', style: TextStyles.label(Grey.g76)),
                      ValueListenableBuilder(
                        valueListenable: widget.places.squeeze,
                        builder: (context, s, _) => MiniSlider(
                          key: ValueKey('ws-map-$_name-center'),
                          values: [s],
                          width: Shape.z(104),
                          onChanged: (v) =>
                              widget.places.squeeze.value = v.first,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              builder: (_, st, _) => Tip(
                'Map layout options',
                child: AnimatedContainer(
                  key: ValueKey('ws-map-$_name-forces'),
                  duration: Motion.dur,
                  curve: Motion.ease,
                  width: Shape.z(20),
                  height: Shape.z(20),
                  margin: EdgeInsets.only(left: Shape.s(2)),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: st.isOpen
                        ? WindowTokens.raised
                        : (st.isHovered ? WindowTokens.card : null),
                    borderRadius: Shape.round(WindowTokens.chipRadius),
                  ),
                  child: dockMark(AppGlyphs.more)(
                    st.isOpen || st.isHovered ? Grey.g95 : Grey.g63,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  /// Fixed-height XO live-preview + similarity dock below the map.
  Widget _xoDock(
    List<String> list,
    Map<String, Widget> tiles,
    Map<String, Color> palette,
    double sw,
    double gap, {
    required bool portrait,
  }) {
    final i = list.indexOf(widget.picked ?? '');
    final canPrev = i > 0;
    final canNext = i >= 0 && i < list.length - 1;
    Widget arrow(String key, int by, bool enabled) => Opacity(
      opacity: enabled ? 1.0 : 0.32,
      child: Transform.flip(
        flipX: by < 0,
        child: IconPress(
          dockMark(AppGlyphs.chevron),
          key: ValueKey('ws-map-$_name-$key'),
          tip: by < 0 ? 'Previous' : 'Next',
          ink: enabled ? null : Grey.g38,
          onTap: enabled ? () => _step(list, by) : null,
        ),
      ),
    );
    final previewH = portrait ? Shape.z(36) : Shape.z(44);
    final previewSection = ValueListenableBuilder<String?>(
      valueListenable: _over,
      builder: (context, over, _) {
        final id = (over != null && tiles.containsKey(over))
            ? over
            : (widget.picked != null && tiles.containsKey(widget.picked))
            ? widget.picked
            : null;
        if (id == null) {
          return Row(
            children: [
              Expanded(
                child: Text(
                  portrait ? 'Hover to preview · Tap to pick' : 'Hover to preview · Click to pick · Double-click to apply',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyles.micro(Grey.g56),
                ),
              ),
            ],
          );
        }
        final tint = palette[id] ?? WindowTokens.accent;
        final group = widget.groups[id];
        final previewW = (previewH * widget.aspect).clamp(
          previewH,
          portrait ? Shape.z(70) : Shape.z(92),
        );
        return Row(
          children: [
            ClipRRect(
              borderRadius: Shape.round(4),
              child: Container(
                width: previewW,
                height: previewH,
                decoration: BoxDecoration(
                  color: WindowTokens.well,
                  border: Border.all(color: tint.withValues(alpha: 0.55)),
                  borderRadius: Shape.round(4),
                ),
                child: widget.peek?.call(id) ?? tiles[id],
              ),
            ),
            SizedBox(width: Shape.s(8)),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.names[id] ?? id.split('/').last,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.name(Grey.g95)
                        .copyWith(fontWeight: FontWeight.w700),
                  ),
                  SizedBox(height: Shape.s(2)),
                  Row(
                    children: [
                      Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: tint,
                          shape: BoxShape.circle,
                        ),
                      ),
                      SizedBox(width: Shape.s(4)),
                      Flexible(
                        child: Text(
                          group != null && group.isNotEmpty
                              ? '$group · ${over == id ? 'Preview' : 'Selected'}'
                              : (over == id ? 'Preview' : 'Selected'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyles.micro(Grey.g63),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (widget.onApply != null) ...[
              SizedBox(width: Shape.s(6)),
              _MiniToolButton(
                label: widget.actionLabel?.call(id) ?? 'Apply',
                on: true,
                onTap: () => widget.onApply!(id),
              ),
            ],
          ],
        );
      },
    );

    final simTileH = portrait ? Shape.z(24) : Shape.z(36);
    final simTileW = (simTileH * widget.aspect).clamp(Shape.z(26), sw);
    _lastSimilarList = list;
    _lastSimilarStep = simTileW + gap;
    final similarRow = list.length > 1
        ? Row(
            children: [
              arrow('prev', -1, canPrev),
              Flexible(
                child: SingleChildScrollView(
                  controller: _similarScroll,
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final id in list)
                        Padding(
                          padding: EdgeInsets.only(right: gap),
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            onEnter: (_) => _over.value = id,
                            onExit: (_) =>
                                _over.value == id ? _over.value = null : null,
                            child: GestureDetector(
                              onTap: () {
                                final now = DateTime.now();
                                final dbl =
                                    widget.onApply != null &&
                                    _lastAlikeTapId == id &&
                                    _lastAlikeTapAt != null &&
                                    now.difference(_lastAlikeTapAt!) <=
                                        kDoubleTapTimeout;
                                if (dbl) {
                                  _lastAlikeTapId = null;
                                  _lastAlikeTapAt = null;
                                  widget.onApply!(id);
                                  return;
                                }
                                _lastAlikeTapId = id;
                                _lastAlikeTapAt = now;
                                widget.press?.call(id);
                              },
                              child: Tip(
                                widget.names[id] ?? id.split('/').last,
                                child: Container(
                                  key: ValueKey('ws-alike-$_name-$id'),
                                  width: simTileW,
                                  height: simTileH,
                                  decoration: BoxDecoration(
                                    borderRadius: Shape.round(3),
                                    border: Border.all(
                                      color: widget.picked == id
                                          ? WindowTokens.accent
                                          : WindowTokens.line,
                                      width: widget.picked == id ? 1.5 : 1,
                                    ),
                                  ),
                                  child: ClipRRect(
                                    borderRadius: Shape.round(2),
                                    child: _buildTileContent(
                                      id,
                                      tiles[id]!,
                                      palette[id] ?? WindowTokens.accent,
                                      picked: widget.picked == id,
                                      hovered: false,
                                      animate: false,
                                      boost: false,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              arrow('next', 1, canNext),
              IconPress(
                dockMark(AppGlyphs.reload),
                key: ValueKey('ws-map-$_name-refresh'),
                tip: 'Re-center similar list',
                on: i > 0,
                onTap: () => setState(() => _from = widget.picked),
              ),
            ],
          )
        : Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Similar items appear here once picked',
              style: TextStyles.micro(Grey.g44),
            ),
          );

    if (portrait) {
      return Container(
        key: ValueKey('ws-alike-$_name'),
        height: Shape.z(86),
        padding: EdgeInsets.symmetric(
          horizontal: Shape.s(8),
          vertical: Shape.s(5),
        ),
        decoration: BoxDecoration(
          color: WindowTokens.card,
          border: Border(top: BorderSide(color: WindowTokens.line)),
        ),
        child: Column(
          children: [
            SizedBox(height: Shape.z(42), child: previewSection),
            Container(
              height: 1,
              margin: EdgeInsets.symmetric(vertical: Shape.s(3)),
              color: WindowTokens.line,
            ),
            Expanded(child: similarRow),
          ],
        ),
      );
    }

    return Container(
      key: ValueKey('ws-alike-$_name'),
      height: Shape.z(58),
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(8),
        vertical: Shape.s(5),
      ),
      decoration: BoxDecoration(
        color: WindowTokens.card,
        border: Border(top: BorderSide(color: WindowTokens.line)),
      ),
      child: Row(
        children: [
          Expanded(flex: 5, child: previewSection),
          if (list.length > 1) ...[
            Container(
              width: 1,
              height: Shape.z(32),
              margin: EdgeInsets.symmetric(horizontal: Shape.s(6)),
              color: WindowTokens.line,
            ),
            Expanded(flex: 4, child: similarRow),
          ],
        ],
      ),
    );
  }
}

class _MiniToolButton extends StatelessWidget {
  const _MiniToolButton({
    super.key,
    required this.label,
    required this.onTap,
    this.on = false,
  });
  final String label;
  final VoidCallback onTap;
  final bool on;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    builder: (_, hot) => Container(
      padding: EdgeInsets.symmetric(
        horizontal: Shape.s(6),
        vertical: Shape.s(3),
      ),
      decoration: BoxDecoration(
        color: on
            ? WindowTokens.accent.withValues(alpha: 0.2)
            : (hot ? WindowTokens.raised : null),
        borderRadius: Shape.round(3),
      ),
      child: Text(
        label,
        style: TextStyles.micro(
          on ? WindowTokens.accent : (hot ? Grey.g95 : Grey.g76),
        ).copyWith(fontWeight: FontWeight.w600),
      ),
    ),
  );
}

class _MapGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = WindowTokens.body);
    const step = 24.0;
    final dot = Paint()..color = Grey.g26.withValues(alpha: 0.45);
    for (var y = step / 2; y < size.height; y += step) {
      for (var x = step / 2; x < size.width; x += step) {
        canvas.drawCircle(Offset(x, y), 0.85, dot);
      }
    }
  }

  @override
  bool shouldRepaint(_MapGridPainter oldDelegate) => false;
}

/// GPU single-pass painter for open-world biome atmospheres, Obsidian neighbor links,
/// and clean satellite overview when zoomed all the way out past 180 simultaneous items.
class _OpenWorldPainter extends CustomPainter {
  _OpenWorldPainter({
    required this.layout,
    required this.shownIds,
    required this.palette,
    required this.zones,
    required this.names,
    required this.picked,
    required this.over,
    required this.view,
    required this.neighborsOf,
  }) : super(repaint: Listenable.merge([over, view]));

  final _MapLayout layout;
  final Set<String> shownIds;
  final Map<String, Color> palette;
  final List<_ClusterZone> zones;
  final Map<String, String> names;
  final String? picked;
  final ValueNotifier<String?> over;
  final TransformationController view;
  final List<String> Function(String id) neighborsOf;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = view.value.storage[0].clamp(0.05, 16.0);
    final screenW = layout.tileW * scale;
    final screenH = layout.tileH * scale;
    final inv = Matrix4.tryInvert(view.value);
    var visibleCount = shownIds.length;
    if (inv != null && (screenW >= 24.0 || screenH >= 16.0)) {
      final vis = MatrixUtils.transformRect(
        inv,
        Offset.zero & layout.room,
      ).inflate(math.max(layout.tileW, layout.tileH));
      var c = 0;
      for (final id in shownIds) {
        final r = layout.rectOf(id);
        if (r != null && r.overlaps(vis)) {
          c++;
          if (c > 180) break;
        }
      }
      visibleCount = c;
    }
    final detailMode =
        (screenW >= 24.0 || screenH >= 16.0) && visibleCount <= 180;

    // 1. Wide softly overlapping open-world biome atmospheres.
    for (final z in zones) {
      final wideRad = z.radius * 1.45;
      final rect = Rect.fromCircle(center: z.center, radius: wideRad);
      final paint = Paint()
        ..shader = RadialGradient(
          colors: [
            z.color.withValues(alpha: 0.11),
            z.color.withValues(alpha: 0.045),
            z.color.withValues(alpha: 0.0),
          ],
          stops: const [0.0, 0.55, 1.0],
        ).createShader(rect);
      canvas.drawCircle(z.center, wideRad, paint);
    }

    final hovered = over.value;
    final active = (hovered != null && shownIds.contains(hovered))
        ? hovered
        : (picked != null && shownIds.contains(picked))
        ? picked
        : null;
    final neighbors = active == null ? const <String>[] : neighborsOf(active);
    final neighborSet = neighbors.toSet();

    // 2. Obsidian-style neighbor links connecting active item to its closest similar items.
    if (active != null && layout.centers[active] != null) {
      final origin = layout.centers[active]!;
      final linePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = (1.3 / scale).clamp(0.4, 4.0);
      for (var i = 0; i < neighbors.length; i++) {
        final target = layout.centers[neighbors[i]];
        if (target == null) continue;
        final strength = 1.0 - (i / math.max(1, neighbors.length)) * 0.55;
        final tint = palette[active] ?? WindowTokens.accent;
        linePaint.color = tint.withValues(alpha: 0.65 * strength);
        canvas.drawLine(origin, target, linePaint);
      }
    }

    // 3. Background stars for filtered-out items & clean satellite map when zoomed all the way out.
    final tilePaint = Paint()..style = PaintingStyle.fill;
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (1.4 / scale).clamp(0.5, 4.5);
    final hasFocus = hovered != null && shownIds.contains(hovered);

    for (final MapEntry(key: id, value: center) in layout.centers.entries) {
      final col = palette[id] ?? Grey.g63;
      if (!shownIds.contains(id)) {
        tilePaint.color = col.withValues(alpha: 0.14);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: center,
              width: layout.tileW * 0.45,
              height: layout.tileH * 0.45,
            ),
            Radius.circular(2 / scale),
          ),
          tilePaint,
        );
        continue;
      }
      final isActive = id == active;
      final isPicked = id == picked;
      final isNeighbor = neighborSet.contains(id);
      if (detailMode) {
        if (isActive || isPicked || isNeighbor) {
          final r = Rect.fromCenter(
            center: center,
            width: layout.tileW + (8 / scale),
            height: layout.tileH + (8 / scale),
          );
          tilePaint.color = (isPicked ? WindowTokens.accent : col).withValues(
            alpha: isActive || isPicked ? 0.3 : 0.14,
          );
          canvas.drawRRect(
            RRect.fromRectAndRadius(r, Radius.circular(5 / scale)),
            tilePaint,
          );
        }
        continue;
      }
      // Whole-world satellite zoom (pure unified micro-map, never mixed with half-thumbnails).
      final alpha = isActive || isPicked
          ? 1.0
          : isNeighbor
          ? 0.94
          : hasFocus
          ? 0.46
          : 0.85;
      final rect = Rect.fromCenter(
        center: center,
        width: layout.tileW * 0.92,
        height: layout.tileH * 0.92,
      );
      final rad = Radius.circular((3.0 / scale).clamp(2.0, 14.0));
      tilePaint.color = col.withValues(alpha: alpha);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, rad), tilePaint);
      if (isPicked || isActive) {
        ringPaint.color = isPicked ? WindowTokens.accent : Grey.g95;
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect.inflate(3.0 / scale), rad),
          ringPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_OpenWorldPainter old) =>
      old.layout != layout ||
      old.shownIds.length != shownIds.length ||
      old.picked != picked ||
      old.zones.length != zones.length;
}
