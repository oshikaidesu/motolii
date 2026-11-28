// The map view (XO Space × Obsidian Graph View): organic constellation of items at their embedding positions,
// clickable cluster islands, Obsidian neighbor links, viewport-culled zoom LOD, and a fixed XO live-preview bar.
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedPopover, OverlayAlignment, OverlayPositionConfig, OverlaySide;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/app_glyphs.dart';
import 'package:motolii/widgets/controls.dart' show IconPress, Pressable;
import 'package:motolii/widgets/media.dart' show MiniSlider;
import 'package:motolii/widgets/tip.dart' show Tip;
import 'package:motolii/workspace/dock/map/shelf_map.dart';
import 'package:motolii/workspace/dock/map/spread.dart';
import 'package:motolii/workspace/shelf/tile_colors.dart';

/// Organic 2D space of [ShelfMap] items with spatial stability (clicking/hovering never moves
/// nodes or resets camera), Obsidian-style neighbor links + semantic zoom LOD, and an unobstructed
/// fixed-height XO live-preview & similarity dock below the canvas.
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
    this.actionLabel,
    this.names = const {},
    this.groups = const {},
  });

  final ShelfMap places;
  final List<(String, Widget)> shown;
  final double aspect;
  final String? picked;
  final void Function(String id)? press;

  /// Invoked on double-click or action button press for [id].
  final void Function(String id)? onApply;

  /// Invoked when the hovered node changes (null when leaving).
  final void Function(String? id)? onHover;

  /// Renders a crisp preview inside the fixed XO bottom dock (never covers the map).
  final Widget Function(String id)? peek;

  /// Optional crisp zoomed-in tile builder (e.g. live vector font text instead of low-res dot bitmap).
  final Widget Function(String id, Color tint, bool picked)? detailBuilder;

  /// Label for the bottom dock's quick action button when [onApply] is provided.
  final String Function(String id)? actionLabel;

  final Map<String, String> names;

  /// Optional category / cluster label per item id (e.g. "Blur", "Glitch", "Japanese", "Serif").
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
    required this.tileW,
    required this.tileH,
    required this.dotRadius,
    required this.room,
  });
  final Map<String, Offset> centers;
  final double tileW;
  final double tileH;
  final double dotRadius;
  final Size room;

  Rect? rectOf(String id) {
    final c = centers[id];
    if (c == null) return null;
    return Rect.fromCenter(center: c, width: tileW, height: tileH);
  }
}

class _ShelfMapViewState extends State<ShelfMapView>
    with SingleTickerProviderStateMixin {
  final _keys = FocusNode(debugLabel: 'ws-map');
  final _view = TransformationController();
  final _over = ValueNotifier<String?>(null);
  final _forcesMenu = MenuController();

  late final AnimationController _cameraAnim =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 240),
      )..addListener(() {
        final tween = _cameraTween;
        if (tween != null) {
          _view.value = tween.evaluate(
            CurvedAnimation(parent: _cameraAnim, curve: Curves.easeOutCubic),
          );
        }
      });
  Matrix4Tween? _cameraTween;

  String? _from;
  final _seen = <String>[];
  int _at = -1;

  bool _showLabels = true;
  double _nodeScale = 1.0;

  // Cached similarity neighbors per anchor id so hover/build never re-sorts repeatedly.
  Map<String, Offset>? _neighborsForAt;
  final _neighborCache = <String, List<String>>{};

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
    if (widget.picked != old.picked) _saw(widget.picked);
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
    _over.removeListener(_notifyHover);
    _cameraAnim.dispose();
    _keys.dispose();
    _view.dispose();
    _over.dispose();
    super.dispose();
  }

  String get _name => widget.places.name;

  void _step(List<String> list, int by) {
    final i = list.indexOf(widget.picked ?? '');
    if (i < 0 || widget.press == null) return;
    widget.press!(list[(i + by).clamp(0, list.length - 1)]);
  }

  double get _currentScale => _view.value.getMaxScaleOnAxis().clamp(0.6, 14.0);

  void _animateTo(Matrix4 target) {
    _cameraAnim.stop();
    _cameraTween = Matrix4Tween(begin: _view.value.clone(), end: target);
    _cameraAnim.forward(from: 0);
  }

  void _zoomBy(double factor, Size room) {
    _cameraAnim.stop();
    final cur = _currentScale;
    final next = (cur * factor).clamp(1.0, 12.0);
    if ((next - cur).abs() < 1e-3) return;
    if (next <= 1.01) {
      _view.value = Matrix4.identity();
      return;
    }
    final cx = room.width / 2;
    final cy = room.height / 2;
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

  void _resetZoom() {
    _cameraAnim.stop();
    _view.value = Matrix4.identity();
  }

  /// Smoothly frames [bounds] inside [room] when the user clicks a cluster island pill.
  void _focusRect(Rect bounds, Size room) {
    if (room.isEmpty || bounds.isEmpty) return;
    final padded = bounds.inflate(24);
    final sx = room.width / math.max(40.0, padded.width);
    final sy = room.height / math.max(40.0, padded.height);
    final scale = (math.min(sx, sy) * 0.84).clamp(1.6, 6.5);
    final tx = room.width / 2 - padded.center.dx * scale;
    final ty = room.height / 2 - padded.center.dy * scale;
    final target = Matrix4.identity()
      ..storage[0] = scale
      ..storage[5] = scale
      ..storage[12] = tx
      ..storage[13] = ty;
    _animateTo(target);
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

  _MapLayout _computeLayout(Map<String, Offset> at, Size room) {
    final r = mapTileRadius;
    final a = widget.aspect;
    final side = 2 * r / math.sqrt(1 + a * a);
    var box = Rect.fromCenter(center: at.values.first, width: 0, height: 0);
    for (final p in at.values) {
      box = box.expandToInclude(
        Rect.fromCenter(center: p, width: 0, height: 0),
      );
    }
    box = box.inflate(r * 1.4);
    final s =
        math.min(
          room.width / math.max(1.0, box.width),
          room.height / math.max(1.0, box.height),
        ) *
        0.92;
    final left = (room.width - box.width * s) / 2 - box.left * s;
    final top = (room.height - box.height * s) / 2 - box.top * s;
    final centers = <String, Offset>{
      for (final MapEntry(key: id, value: p) in at.entries)
        id: Offset(left + p.dx * s, top + p.dy * s),
    };
    // Derive tile size from actual local spacing so real thumbnails & fonts fill the open world
    // cleanly without overlapping or shrinking to tiny 10px dots.
    final pts = centers.values.toList();
    var spacing = side * s;
    if (pts.length >= 2) {
      final step = math.max(1, pts.length ~/ 64);
      final nearest = <double>[];
      for (var i = 0; i < pts.length; i += step) {
        var best = double.infinity;
        final pi = pts[i];
        for (var j = 0; j < pts.length; j++) {
          if (i == j) continue;
          final d2 = (pi - pts[j]).distanceSquared;
          if (d2 < best && d2 > 1e-4) best = d2;
        }
        if (best.isFinite) nearest.add(math.sqrt(best));
      }
      if (nearest.isNotEmpty) {
        nearest.sort();
        spacing = nearest[nearest.length ~/ 2];
      }
    }
    final diag = math.max(12.0, spacing * 0.84 * _nodeScale);
    final baseH = diag / math.sqrt(1 + a * a);
    final tileW = (baseH * a).clamp(10.0, 96.0);
    final tileH = baseH.clamp(8.0, 72.0);
    final dotRadius = (spacing * 0.28 * _nodeScale).clamp(3.2, 10.0);
    return _MapLayout(
      centers: centers,
      tileW: tileW,
      tileH: tileH,
      dotRadius: dotRadius,
      room: room,
    );
  }

  /// Computes spatial cluster zones (centroid + radius + bounding rect) for visible categories.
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
    final zones = <_ClusterZone>[];
    for (final MapEntry(key: label, value: pts) in byGroup.entries) {
      if (pts.length < 3) continue;
      final xs = [for (final p in pts) p.$2.dx]..sort();
      final ys = [for (final p in pts) p.$2.dy]..sort();
      final center = Offset(xs[xs.length ~/ 2], ys[ys.length ~/ 2]);
      final dists = [for (final p in pts) (p.$2 - center).distance]..sort();
      final rad = math.max(28.0, dists[(dists.length * 0.68).floor()]);
      // Inner 80% bounds so flying to a cluster isn't skewed by one far outlier.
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
    final kept = <_ClusterZone>[];
    for (final z in zones) {
      final overlaps = kept.any((k) => (k.center - z.center).distance < 64.0);
      if (!overlaps) kept.add(z);
      if (kept.length >= 16) break;
    }
    return kept;
  }

  /// Fast nearest-node hit-test in world space (gives XO's effortless magnetic sweeping feel).
  String? _hitTest(Offset localPos, _MapLayout layout, Set<String> shownIds) {
    final inv = Matrix4.tryInvert(_view.value);
    if (inv == null) return null;
    final world = MatrixUtils.transformPoint(inv, localPos);
    final scale = _currentScale;
    final maxDist = math.max(layout.dotRadius * 1.9, 15.0 / scale);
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
            return Center(
              child: Text(
                widget.places.laying.value
                    ? 'Laying out the map…'
                    : 'Nothing on the map yet',
                style: TextStyles.label(Grey.g63),
              ),
            );
          }
          final tiles = {for (final (id, tile) in widget.shown) id: tile};
          final shownIds = tiles.keys.toSet();
          final sw = Shape.z(32) * widget.aspect.clamp(1.0, 1.8);
          final gap = Shape.s(4);
          final availSim = math.max(80.0, box.maxWidth - Shape.z(210));
          final k = math.max(
            3,
            math.min(8, ((availSim - 3 * Shape.z(20)) / (sw + gap)).floor()),
          );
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
                    // Fixed-height XO preview & similarity dock: hovering/clicking never resizes the map.
                    _xoDock(list, tiles, palette, sw, gap),
                  ],
                ),
              ),
            ),
          );
        },
      );
    },
  );

  Widget _map(
    Map<String, Offset> at,
    Map<String, Widget> tiles,
    Set<String> shownIds,
    Map<String, Color> palette,
    Size room,
  ) {
    final layout = _computeLayout(at, room);
    final zones = _showLabels
        ? _computeZones(layout, shownIds, palette)
        : const <_ClusterZone>[];
    final margin = EdgeInsets.symmetric(
      horizontal: room.width * 0.55,
      vertical: room.height * 0.55,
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
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTapUp: (d) {
                final hit = _hitTest(d.localPosition, layout, shownIds);
                if (hit != null) {
                  _from = hit;
                  widget.press?.call(hit);
                }
              },
              onDoubleTapDown: (d) {
                final hit = _hitTest(d.localPosition, layout, shownIds);
                if (hit != null) {
                  _from = hit;
                  if (widget.onApply != null) {
                    widget.onApply!(hit);
                  } else {
                    widget.press?.call(hit);
                  }
                }
              },
              child: InteractiveViewer(
                key: ValueKey('ws-map-$_name'),
                transformationController: _view,
                boundaryMargin: margin,
                minScale: 0.75,
                maxScale: 12.0,
                child: SizedBox.fromSize(
                  size: room,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      // Pass 1: GPU-single-pass XO constellation + Obsidian neighbor links for ALL 500–2000 items.
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _ConstellationPainter(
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
                      // Pass 2: Viewport-culled crisp detail cards ONLY when zoomed in (20–60 visible items max).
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
            Positioned.fill(child: _clusterLabelsOverlay(zones, room)),
          Positioned(
            top: Shape.s(6),
            right: Shape.s(6),
            child: _controls(room),
          ),
          Positioned(
            left: Shape.s(8),
            bottom: Shape.s(6),
            child: IgnorePointer(
              child: ValueListenableBuilder<Matrix4>(
                valueListenable: _view,
                builder: (_, _, _) => Container(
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
                    '${shownIds.length} of ${at.length} · Click region to zoom · Scroll to zoom · Drag to pan',
                    style: TextStyles.micro(Grey.g63),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Renders real interactive tiles (effect thumbnails / live vector font specimens) for every
  /// item currently visible in the viewport whenever tiles are large enough to read (>= 18px) and
  /// count stays smooth (<= 140 visible). Only drops to micro-card satellite mode when 500+ items
  /// are zoomed all the way out simultaneously.
  Widget _culledDetailLayer(
    _MapLayout layout,
    Map<String, Widget> tiles,
    Set<String> shownIds,
    Map<String, Color> palette,
  ) => ValueListenableBuilder<Matrix4>(
    valueListenable: _view,
    builder: (context, mat, _) {
      final scale = mat.getMaxScaleOnAxis().clamp(0.5, 14.0);
      final screenW = layout.tileW * scale;
      final screenH = layout.tileH * scale;
      if (screenW < 18.0 && screenH < 14.0) {
        return const SizedBox.shrink();
      }
      final inv = Matrix4.tryInvert(mat);
      if (inv == null) return const SizedBox.shrink();
      final vis = MatrixUtils.transformRect(
        inv,
        Offset.zero & layout.room,
      ).inflate(math.max(layout.tileW, layout.tileH));

      final visible = <(String, Rect)>[];
      for (final id in shownIds) {
        final r = layout.rectOf(id);
        if (r == null || !r.overlaps(vis)) continue;
        visible.add((id, r));
        if (visible.length > 140) return const SizedBox.shrink();
      }
      if (visible.isEmpty) return const SizedBox.shrink();
      final showNames = screenW >= 36.0 || scale >= 2.0;
      final labelH = showNames ? (11.0 / scale).clamp(3.0, 12.0) : 0.0;

      return Stack(
        clipBehavior: Clip.none,
        children: [
          for (final (id, rect) in visible)
            Positioned.fromRect(
              key: ValueKey('ws-map-$_name-$id'),
              rect: Rect.fromLTWH(
                rect.left,
                rect.top,
                rect.width,
                rect.height + labelH,
              ),
              child: _detailTile(
                id,
                tiles[id]!,
                palette[id] ?? WindowTokens.accent,
                scale: scale,
                showName: showNames,
              ),
            ),
        ],
      );
    },
  );

  Widget _detailTile(
    String id,
    Widget fallbackTile,
    Color tint, {
    required double scale,
    required bool showName,
  }) {
    final isPicked = widget.picked == id;
    final content =
        widget.detailBuilder?.call(id, tint, isPicked) ?? fallbackTile;
    return MouseRegion(
      onEnter: (_) => _over.value = id,
      onExit: (_) => _over.value == id ? _over.value = null : null,
      child: Listener(
        onPointerDown: (_) => _from = id,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  borderRadius: Shape.round(2.5 / scale),
                  border: Border.all(
                    color: isPicked
                        ? WindowTokens.accent
                        : tint.withValues(alpha: 0.45),
                    width: (isPicked ? 2.0 : 0.8) / scale,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: Shape.round(2.5 / scale),
                  child: content,
                ),
              ),
            ),
            if (showName)
              Padding(
                padding: EdgeInsets.only(top: (1.5 / scale).clamp(0.4, 2.0)),
                child: Text(
                  widget.names[id] ?? id.split('/').last,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: TextStyles.micro(isPicked ? Grey.g100 : Grey.g76)
                      .copyWith(
                        fontSize: (9.5 / scale).clamp(2.4, 10.5),
                        height: 1.05,
                        fontWeight: isPicked
                            ? FontWeight.w700
                            : FontWeight.w500,
                      ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Clickable cluster island pills: clicking smoothly flies the camera into that island.
  Widget _clusterLabelsOverlay(
    List<_ClusterZone> zones,
    Size room,
  ) => ValueListenableBuilder<Matrix4>(
    valueListenable: _view,
    builder: (context, mat, _) {
      final zoom = mat.getMaxScaleOnAxis().clamp(0.75, 12.0);
      final fade = zoom <= 2.2
          ? 1.0
          : (1.0 - (zoom - 2.2) * 0.25).clamp(0.35, 1.0);
      return Stack(
        children: [
          for (final z in zones)
            () {
              final anchor = Offset(z.center.dx, z.center.dy - z.radius * 0.72);
              final p = MatrixUtils.transformPoint(mat, anchor);
              if (p.dx < -40 ||
                  p.dx > room.width + 40 ||
                  p.dy < -20 ||
                  p.dy > room.height + 20) {
                return const SizedBox.shrink();
              }
              return Positioned(
                left: (p.dx - 46).clamp(4.0, math.max(4.0, room.width - 108)),
                top: (p.dy - 10).clamp(4.0, math.max(4.0, room.height - 24)),
                child: Opacity(
                  opacity: fade,
                  child: Pressable(
                    key: ValueKey('ws-map-$_name-island-${z.label}'),
                    cursor: SystemMouseCursors.click,
                    onTap: () => _focusRect(z.bounds, room),
                    builder: (_, hot) => Container(
                      padding: EdgeInsets.symmetric(
                        horizontal: Shape.s(6),
                        vertical: Shape.s(2),
                      ),
                      decoration: BoxDecoration(
                        color: (hot ? WindowTokens.raised : WindowTokens.body)
                            .withValues(alpha: 0.9),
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

  Widget _controls(Size room) => Column(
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
              onTap: () => _zoomBy(0.72, room),
            ),
            ValueListenableBuilder<Matrix4>(
              valueListenable: _view,
              builder: (_, _, _) => _MiniToolButton(
                key: ValueKey('ws-map-$_name-zoom-fit'),
                label: _currentScale <= 1.02
                    ? 'Fit'
                    : '${(_currentScale * 100).round()}%',
                onTap: _resetZoom,
              ),
            ),
            _MiniToolButton(
              key: ValueKey('ws-map-$_name-zoom-in'),
              label: '+',
              onTap: () => _zoomBy(1.4, room),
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
                      Text('Node size', style: TextStyles.label(Grey.g76)),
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
  /// Always occupies a constant height so hovering or clicking NEVER shifts the map canvas.
  Widget _xoDock(
    List<String> list,
    Map<String, Widget> tiles,
    Map<String, Color> palette,
    double sw,
    double gap,
  ) {
    final i = list.indexOf(widget.picked ?? '');
    Widget arrow(String key, int by) => Transform.flip(
      flipX: by < 0,
      child: IconPress(
        dockMark(AppGlyphs.chevron),
        key: ValueKey('ws-map-$_name-$key'),
        tip: by < 0 ? 'Previous' : 'Next',
        onTap: () => _step(list, by),
      ),
    );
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
          // Left: live XO preview of hovered (or picked) item without ever obstructing the map.
          Expanded(
            flex: 5,
            child: ValueListenableBuilder<String?>(
              valueListenable: _over,
              builder: (context, over, _) {
                final id = (over != null && tiles.containsKey(over))
                    ? over
                    : (widget.picked != null &&
                          tiles.containsKey(widget.picked))
                    ? widget.picked
                    : null;
                if (id == null) {
                  return Row(
                    children: [
                      Text(
                        'Sweep over dots to preview · Click to pick · Double-click to apply',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyles.micro(Grey.g56),
                      ),
                    ],
                  );
                }
                final tint = palette[id] ?? WindowTokens.accent;
                final group = widget.groups[id];
                final previewW = (Shape.z(44) * widget.aspect).clamp(
                  Shape.z(44),
                  Shape.z(92),
                );
                return Row(
                  children: [
                    ClipRRect(
                      borderRadius: Shape.round(4),
                      child: Container(
                        width: previewW,
                        height: Shape.z(44),
                        decoration: BoxDecoration(
                          color: WindowTokens.well,
                          border: Border.all(
                            color: tint.withValues(alpha: 0.55),
                          ),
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
            ),
          ),
          if (list.length > 1) ...[
            Container(
              width: 1,
              height: Shape.z(32),
              margin: EdgeInsets.symmetric(horizontal: Shape.s(6)),
              color: WindowTokens.line,
            ),
            Expanded(
              flex: 4,
              child: Row(
                children: [
                  arrow('prev', -1),
                  Flexible(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final id in list)
                            Padding(
                              padding: EdgeInsets.only(right: gap),
                              child: MouseRegion(
                                onEnter: (_) => _over.value = id,
                                onExit: (_) => _over.value == id
                                    ? _over.value = null
                                    : null,
                                child: GestureDetector(
                                  onTap: () => widget.press?.call(id),
                                  onDoubleTap: () => widget.onApply?.call(id),
                                  child: SizedBox(
                                    key: ValueKey('ws-alike-$_name-$id'),
                                    width: sw,
                                    height: math.min(
                                      Shape.z(40),
                                      sw / widget.aspect,
                                    ),
                                    child: ClipRRect(
                                      borderRadius: Shape.round(3),
                                      child: tiles[id],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  arrow('next', 1),
                  IconPress(
                    dockMark(AppGlyphs.reload),
                    key: ValueKey('ws-map-$_name-refresh'),
                    tip: 'Re-center similar list',
                    on: i > 0,
                    onTap: () => setState(() => _from = widget.picked),
                  ),
                ],
              ),
            ),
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

/// GPU single-pass painter for XO constellation dots, soft island halos, and Obsidian neighbor links.
class _ConstellationPainter extends CustomPainter {
  _ConstellationPainter({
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
    final scale = view.value.getMaxScaleOnAxis().clamp(0.5, 14.0);
    final screenW = layout.tileW * scale;
    final screenH = layout.tileH * scale;
    final inv = Matrix4.tryInvert(view.value);
    var visibleCount = shownIds.length;
    if (inv != null && (screenW >= 18.0 || screenH >= 14.0)) {
      final vis = MatrixUtils.transformRect(
        inv,
        Offset.zero & layout.room,
      ).inflate(math.max(layout.tileW, layout.tileH));
      var c = 0;
      for (final id in shownIds) {
        final r = layout.rectOf(id);
        if (r != null && r.overlaps(vis)) {
          c++;
          if (c > 140) break;
        }
      }
      visibleCount = c;
    }
    final detailMode =
        (screenW >= 18.0 || screenH >= 14.0) && visibleCount <= 140;

    // 1. Wide, softly overlapping open-world biome atmospheres (seamless continent, not isolated islands).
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

    // 2. Obsidian-style neighbor links connecting active item to its closest similar items across the open world.
    if (active != null && layout.centers[active] != null) {
      final origin = layout.centers[active]!;
      final linePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = (1.25 / scale).clamp(0.3, 1.5);
      for (var i = 0; i < neighbors.length; i++) {
        final target = layout.centers[neighbors[i]];
        if (target == null) continue;
        final strength = 1.0 - (i / math.max(1, neighbors.length)) * 0.55;
        final tint = palette[active] ?? WindowTokens.accent;
        linePaint.color = tint.withValues(alpha: 0.62 * strength);
        canvas.drawLine(origin, target, linePaint);
      }
    }

    // 3. Background filtered-out stars & satellite-zoom micro-tiles (aspect-matched rounded cards, not plain circles).
    final tilePaint = Paint()..style = PaintingStyle.fill;
    final ringPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = (1.4 / scale).clamp(0.35, 1.8);
    final hasFocus = hovered != null && shownIds.contains(hovered);

    for (final MapEntry(key: id, value: center) in layout.centers.entries) {
      final col = palette[id] ?? Grey.g63;
      if (!shownIds.contains(id)) {
        tilePaint.color = col.withValues(alpha: 0.14);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: center,
              width: math.max(4.0, layout.tileW * 0.45),
              height: math.max(3.0, layout.tileH * 0.45),
            ),
            Radius.circular(1.5 / scale),
          ),
          tilePaint,
        );
        continue;
      }
      final isActive = id == active;
      final isPicked = id == picked;
      final isNeighbor = neighborSet.contains(id);
      if (detailMode) {
        // Real thumbnail/font cards are mounted above; paint subtle aura behind active & similar neighbors.
        if (isActive || isPicked || isNeighbor) {
          final r = Rect.fromCenter(
            center: center,
            width: layout.tileW + (6 / scale),
            height: layout.tileH + (6 / scale),
          );
          tilePaint.color = (isPicked ? WindowTokens.accent : col).withValues(
            alpha: isActive || isPicked ? 0.28 : 0.14,
          );
          canvas.drawRRect(
            RRect.fromRectAndRadius(r, Radius.circular(4 / scale)),
            tilePaint,
          );
        }
        continue;
      }
      // Satellite view (500+ items all in viewport at once): crisp aspect-matched glowing micro-tiles.
      final alpha = isActive || isPicked
          ? 1.0
          : isNeighbor
          ? 0.94
          : hasFocus
          ? 0.48
          : 0.86;
      final mult = isActive
          ? 1.24
          : isPicked || isNeighbor
          ? 1.08
          : 1.0;
      final rect = Rect.fromCenter(
        center: center,
        width: math.max(5.0, layout.tileW * mult),
        height: math.max(4.0, layout.tileH * mult),
      );
      final rad = Radius.circular((2.5 / scale).clamp(1.0, 4.0));
      if (isActive || isPicked) {
        tilePaint.color = (isPicked ? WindowTokens.accent : col).withValues(
          alpha: 0.26,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect.inflate(3.5 / scale), rad),
          tilePaint,
        );
      }
      tilePaint.color = col.withValues(alpha: alpha);
      canvas.drawRRect(RRect.fromRectAndRadius(rect, rad), tilePaint);
      if (isPicked || isActive) {
        ringPaint.color = isPicked ? WindowTokens.accent : Grey.g95;
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect.inflate(1.0 / scale), rad),
          ringPaint,
        );
      }
    }

    // 4. Crisp unobtrusive tag below hovered/picked node when in satellite view.
    if (!detailMode && active != null && layout.centers[active] != null) {
      final label = names[active] ?? active.split('/').last;
      final fontSize = (10.0 / scale).clamp(2.5, 11.0);
      final tp = TextPainter(
        text: TextSpan(
          text: label,
          style: TextStyles.micro(Grey.g95)
              .copyWith(fontSize: fontSize, fontWeight: FontWeight.w600),
        ),
        maxLines: 1,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 160 / scale);
      final c = layout.centers[active]!;
      final pos = Offset(
        c.dx - tp.width / 2,
        c.dy + layout.tileH * 0.65 + (4 / scale),
      );
      final padX = 4.0 / scale;
      final padY = 1.5 / scale;
      final bgRect = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          pos.dx - padX,
          pos.dy - padY,
          tp.width + padX * 2,
          tp.height + padY * 2,
        ),
        Radius.circular(3 / scale),
      );
      canvas.drawRRect(
        bgRect,
        Paint()..color = WindowTokens.body.withValues(alpha: 0.88),
      );
      tp.paint(canvas, pos);
    }
  }

  @override
  bool shouldRepaint(_ConstellationPainter old) =>
      old.layout != layout ||
      old.shownIds.length != shownIds.length ||
      old.picked != picked ||
      old.zones.length != zones.length;
}
