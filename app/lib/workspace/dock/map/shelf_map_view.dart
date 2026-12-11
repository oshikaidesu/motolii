// Open-world 2D similarity map view with viewport culling, clickable biome fly-to,
// O(1) spatial-grid hit testing, targeted per-tile hover updates, and a fixed-height preview dock.
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout, kPrimaryButton;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show NakedPopover, OverlayAlignment, OverlayPositionConfig, OverlaySide;

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/widgets/primitives/tile_loading.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/tip.dart' show Tip;
import 'package:motolii/workspace/dock/map/map_layout.dart';
import 'package:motolii/workspace/dock/map/map_painter.dart';
import 'package:motolii/workspace/dock/map/map_preview_dock.dart';
import 'package:motolii/workspace/dock/map/shelf_map.dart';
import 'package:motolii/workspace/dock/common/tile_colors.dart';
import 'package:motolii/widgets/primitives/mini_slider.dart';

/// Organic open-world 2D space of [ShelfMap] items with spatial stability, zero AABB overlap,
/// neighbor links, close-zoom live animation, and a responsive preview & similarity dock.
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

/// Dispatches hover transitions to only the previously-hovered and newly-hovered tile (at most 2)
/// while keeping a shared [over] notifier for the painter and preview dock.
class _MapHoverController {
  final ValueNotifier<String?> over = ValueNotifier<String?>(null);
  final Map<String, Set<VoidCallback>> _tileListeners = {};

  bool isHovered(String id) => over.value == id;

  void addTileListener(String id, VoidCallback listener) {
    (_tileListeners[id] ??= <VoidCallback>{}).add(listener);
  }

  void removeTileListener(String id, VoidCallback listener) {
    final set = _tileListeners[id];
    if (set == null) return;
    set.remove(listener);
    if (set.isEmpty) _tileListeners.remove(id);
  }

  void setOver(String? next) {
    final prev = over.value;
    if (prev == next) return;
    over.value = next;
    if (prev != null) _notifyTile(prev);
    if (next != null) _notifyTile(next);
  }

  void _notifyTile(String id) {
    final set = _tileListeners[id];
    if (set == null) return;
    for (final listener in List<VoidCallback>.of(set)) {
      listener();
    }
  }

  void dispose() {
    _tileListeners.clear();
    over.dispose();
  }
}

class _ShelfMapViewState extends State<ShelfMapView>
    with SingleTickerProviderStateMixin {
  static const _similarCount = 14;
  static const _tapSlop = 6.0;

  final _keys = FocusNode(debugLabel: 'ws-map');
  final _view = TransformationController();
  final _hover = _MapHoverController();
  final _interacting = ValueNotifier<bool>(false);
  final _similarScroll = ScrollController();
  final _forcesMenu = MenuController();

  late Listenable _placesListenable = _makePlacesListenable();
  late final Listenable _culledListenable = Listenable.merge([
    _view,
    _interacting,
  ]);
  late final Listenable _painterRepaint = Listenable.merge([
    _hover.over,
    _view,
  ]);

  String? _lastAlikeTapId;
  DateTime? _lastAlikeTapAt;
  String? _lastMapTapId;
  DateTime? _lastMapTapAt;
  Offset? _mapDownPos;
  int? _mapDownPointer;

  List<String> _lastSimilarList = const [];
  double _lastSimilarStep = 0;

  late final AnimationController _cameraAnim =
      AnimationController(vsync: this, duration: Motion.spatialSlowDur)
        ..addListener(() {
          final tween = _cameraTween;
          if (tween != null) {
            _view.value = tween.transform(
              Motion.spatialSlowCurve.transform(_cameraAnim.value),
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
  bool _cameraInitScheduled = false;
  MapLayoutData? _pendingCameraLayout;
  double? _scheduledAspect;

  Map<String, Offset>? _neighborsForAt;
  int _neighborsForShownSig = -1;
  final _neighborCache = <String, List<String>>{};

  Map<String, Offset>? _layoutForAt;
  Size _layoutForRoom = Size.zero;
  double _layoutForScale = -1;
  double _layoutForAspect = -1;
  MapLayoutData? _cachedLayout;

  Listenable _makePlacesListenable() =>
      Listenable.merge([widget.places.places, widget.places.laying]);

  @override
  void initState() {
    super.initState();
    _saw(widget.picked);
    _hover.over.addListener(_notifyHover);
  }

  void _notifyHover() {
    widget.onHover?.call(_hover.over.value);
  }

  @override
  void didUpdateWidget(ShelfMapView old) {
    super.didUpdateWidget(old);
    if (widget.places != old.places) {
      _cameraAnim.stop();
      _placesListenable = _makePlacesListenable();
      _cameraInitialized = false;
      _cameraInitScheduled = false;
      _pendingCameraLayout = null;
      _scheduledAspect = null;
      _cachedLayout = null;
      _layoutForAt = null;
      _neighborsForAt = null;
      _neighborsForShownSig = -1;
      _neighborCache.clear();
      _from = null;
      _seen.clear();
      _at = -1;
      _hover.setOver(null);
      _saw(widget.picked);
    } else if (widget.picked != old.picked) {
      _saw(widget.picked);
      _scheduleScrollSimilarToPicked();
    }
  }

  void _scheduleRoomAspect(double aspect) {
    if (!aspect.isFinite || aspect <= 0) return;
    if (_scheduledAspect != null && (aspect - _scheduledAspect!).abs() < 0.05) {
      return;
    }
    _scheduledAspect = aspect;
    final targetPlaces = widget.places;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || widget.places != targetPlaces) return;
      targetPlaces.roomIs(aspect);
    });
  }

  void _scheduleInitialCamera(MapLayoutData layout) {
    if (_cameraInitialized) return;
    _pendingCameraLayout = layout;
    if (_cameraInitScheduled) return;
    _cameraInitScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _cameraInitScheduled = false;
      if (!mounted || _cameraInitialized) return;
      final pending = _pendingCameraLayout;
      _pendingCameraLayout = null;
      if (pending != null) _applyInitialCamera(pending);
    });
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
    if (_hover.over.value != null) widget.onHover?.call(null);
    _hover.over.removeListener(_notifyHover);
    _cameraAnim.dispose();
    _keys.dispose();
    _view.dispose();
    _hover.dispose();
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

  Matrix4 _matrixForFit(MapLayoutData layout) {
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

  void _zoomBy(double factor, MapLayoutData layout) {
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

  void _resetZoom(MapLayoutData layout) {
    _cameraAnim.stop();
    _view.value = _matrixForFit(layout);
  }

  void _focusRect(Rect bounds, MapLayoutData layout) {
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
    int shownSig,
  ) {
    if (!identical(_neighborsForAt, at) || _neighborsForShownSig != shownSig) {
      _neighborsForAt = at;
      _neighborsForShownSig = shownSig;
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

  MapLayoutData _computeLayout(Map<String, Offset> at, Size room) {
    if (_cachedLayout != null &&
        identical(_layoutForAt, at) &&
        _layoutForRoom == room &&
        _layoutForScale == _nodeScale &&
        _layoutForAspect == widget.aspect) {
      return _cachedLayout!;
    }
    final result = computeMapLayout(
      at,
      room,
      aspect: widget.aspect,
      nodeScale: _nodeScale,
    );
    _layoutForAt = at;
    _layoutForRoom = room;
    _layoutForScale = _nodeScale;
    _layoutForAspect = widget.aspect;
    return _cachedLayout = result;
  }

  String? _hitTest(
    Offset localPos,
    MapLayoutData layout,
    Set<String> shownIds,
  ) {
    final inv = Matrix4.tryInvert(_view.value);
    if (inv == null) return null;
    final world = MatrixUtils.transformPoint(inv, localPos);
    return layout.hitTestWorld(world, shownIds, scale: _currentScale);
  }

  void _applyInitialCamera(MapLayoutData layout) {
    if (_cameraInitialized) return;
    _cameraInitialized = true;
    if (layout.fitScale >= 0.48) {
      _view.value = _matrixForFit(layout);
    } else {
      final rawAnchor =
          (widget.picked != null ? layout.centers[widget.picked] : null) ??
          layout.contentBounds.center;
      final startScale = layout.room.width < 460 ? 0.96 : 1.0;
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
        _scheduleRoomAspect(box.maxWidth / box.maxHeight);
      }
      return ListenableBuilder(
        listenable: _placesListenable,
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
          final shownSig = Object.hash(
            shownIds.length,
            Object.hashAllUnordered(shownIds),
          );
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
          final portrait = box.maxWidth < 520;
          final simTileH = portrait ? Shape.z(24) : Shape.z(36);
          final simTileW = (simTileH * widget.aspect).clamp(Shape.z(26), sw);
          _lastSimilarList = list;
          _lastSimilarStep = simTileW + gap;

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
                            shownSig,
                            palette,
                            Size(roomBox.maxWidth, roomBox.maxHeight),
                          ),
                        ),
                      ),
                      MapPreviewDock(
                        name: _name,
                        list: list,
                        tiles: tiles,
                        palette: palette,
                        names: widget.names,
                        groups: widget.groups,
                        aspect: widget.aspect,
                        picked: widget.picked,
                        over: _hover.over,
                        similarScroll: _similarScroll,
                        simTileW: simTileW,
                        simTileH: simTileH,
                        gap: gap,
                        portrait: portrait,
                        peek: widget.peek,
                        onApply: widget.onApply,
                        actionLabel: widget.actionLabel,
                        onStep: (by) => _step(list, by),
                        onHoverEnter: (id) => _hover.setOver(id),
                        onHoverExit: (id) {
                          if (_hover.isHovered(id)) _hover.setOver(null);
                        },
                        onSimilarTap: _handleSimilarTap,
                        onRecenter: () => setState(() => _from = widget.picked),
                        buildTileContent: (id, fallback, tint, isPicked) =>
                            _buildTileContent(
                              id,
                              fallback,
                              tint,
                              picked: isPicked,
                              hovered: false,
                              animate: false,
                              boost: false,
                            ),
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

  void _handleSimilarTap(String id) {
    final now = DateTime.now();
    final dbl =
        widget.onApply != null &&
        _lastAlikeTapId == id &&
        _lastAlikeTapAt != null &&
        now.difference(_lastAlikeTapAt!) <= kDoubleTapTimeout;
    if (dbl) {
      _lastAlikeTapId = null;
      _lastAlikeTapAt = null;
      widget.onApply!(id);
      return;
    }
    _lastAlikeTapId = id;
    _lastAlikeTapAt = now;
    widget.press?.call(id);
  }

  void _handleMapTap(
    Offset localPos,
    MapLayoutData layout,
    Set<String> shownIds,
  ) {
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
    int shownSig,
    Map<String, Color> palette,
    Size room,
  ) {
    final layout = _computeLayout(at, room);
    _scheduleInitialCamera(layout);
    final zones = _showLabels
        ? computeClusterZones(layout, shownIds, widget.groups, palette)
        : const <ClusterZone>[];
    final margin = EdgeInsets.symmetric(
      horizontal: room.width * 0.75,
      vertical: room.height * 0.75,
    );

    return ClipRect(
      child: Stack(
        children: [
          const Positioned.fill(child: CustomPaint(painter: MapGridPainter())),
          MouseRegion(
            onEnter: (e) =>
                _hover.setOver(_hitTest(e.localPosition, layout, shownIds)),
            onHover: (e) =>
                _hover.setOver(_hitTest(e.localPosition, layout, shownIds)),
            onExit: (_) => _hover.setOver(null),
            // Raw Listener bypasses InteractiveViewer's ScaleGestureRecognizer arena so
            // short pointer taps (< 6px) resolve immediately with zero dead clicks.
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
                      Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: OpenWorldPainter(
                              layout: layout,
                              shownIds: shownIds,
                              shownSig: shownSig,
                              palette: palette,
                              zones: zones,
                              picked: widget.picked,
                              over: _hover.over,
                              view: _view,
                              repaint: _painterRepaint,
                              neighborsOf: (id) =>
                                  _neighborsOf(id, at, shownIds, shownSig),
                            ),
                          ),
                        ),
                      ),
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
                  shownIds.length == at.length
                      ? '${shownIds.length}'
                      : '${shownIds.length} / ${at.length}',
                  style: TextStyles.micro(Grey.g63),
                ),
              ),
            ),
          ),
        ],
      ),
    ).withHints(const [
      ActionHint.lmb('select'),
      ActionHint.dblClick('apply'),
      ActionHint.drag('pan'),
      ActionHint.scroll('zoom'),
    ]);
  }

  Widget _culledDetailLayer(
    MapLayoutData layout,
    Map<String, Widget> tiles,
    Set<String> shownIds,
    Map<String, Color> palette,
  ) => ListenableBuilder(
    listenable: _culledListenable,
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
        return ValueListenableBuilder<String?>(
          valueListenable: _hover.over,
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
  }) => _MapDetailTile(
    id: id,
    hover: _hover,
    isPicked: widget.picked == id,
    tint: tint,
    scale: scale,
    aspect: widget.aspect,
    showName: showName,
    ambientAnimate: ambientAnimate,
    displayName: widget.names[id] ?? id.split('/').last,
    buildContent: (hovered, animate, boost) => _buildTileContent(
      id,
      fallbackTile,
      tint,
      picked: widget.picked == id,
      hovered: hovered,
      animate: animate,
      boost: boost,
    ),
  );

  Widget _regionLabelsOverlay(
    List<ClusterZone> zones,
    MapLayoutData layout,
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

  Widget _controls(MapLayoutData layout) => Column(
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
            MiniToolButton(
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
                return MiniToolButton(
                  key: ValueKey('ws-map-$_name-zoom-fit'),
                  label: atFit ? 'Fit' : '$pct%',
                  onTap: () => _resetZoom(layout),
                );
              },
            ),
            MiniToolButton(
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
              MiniToolButton(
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
}

class _MapDetailTile extends StatefulWidget {
  const _MapDetailTile({
    required this.id,
    required this.hover,
    required this.isPicked,
    required this.tint,
    required this.scale,
    required this.aspect,
    required this.showName,
    required this.ambientAnimate,
    required this.displayName,
    required this.buildContent,
  });

  final String id;
  final _MapHoverController hover;
  final bool isPicked;
  final Color tint;
  final double scale;
  final double aspect;
  final bool showName;
  final bool ambientAnimate;
  final String displayName;
  final Widget Function(bool hovered, bool animate, bool boost) buildContent;

  @override
  State<_MapDetailTile> createState() => _MapDetailTileState();
}

class _MapDetailTileState extends State<_MapDetailTile> {
  void _onHoverChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.hover.addTileListener(widget.id, _onHoverChanged);
  }

  @override
  void didUpdateWidget(_MapDetailTile old) {
    super.didUpdateWidget(old);
    if (old.hover != widget.hover || old.id != widget.id) {
      old.hover.removeTileListener(old.id, _onHoverChanged);
      widget.hover.addTileListener(widget.id, _onHoverChanged);
    }
  }

  @override
  void dispose() {
    widget.hover.removeTileListener(widget.id, _onHoverChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isPicked = widget.isPicked;
    final isHovered = widget.hover.isHovered(widget.id);
    final boost = isPicked || isHovered;
    final animate = boost || widget.ambientAnimate;
    final scale = widget.scale;
    final content = widget.buildContent(isHovered, animate, boost);
    final borderColor = isPicked
        ? WindowTokens.accent
        : isHovered
        ? Grey.g95.withValues(alpha: 0.85)
        : widget.tint.withValues(alpha: 0.42);
    final borderWidth = isPicked
        ? 2.2
        : isHovered
        ? 1.6
        : 0.9;
    return MouseRegion(
      onEnter: (_) => widget.hover.setOver(widget.id),
      onExit: (_) {
        if (widget.hover.isHovered(widget.id)) widget.hover.setOver(null);
      },
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: Shape.round((4.0 / scale).clamp(1.5, 6.0)),
          border: Border.all(color: borderColor, width: borderWidth / scale),
        ),
        child: ClipRRect(
          borderRadius: Shape.round((4.0 / scale).clamp(1.5, 6.0)),
          child: widget.aspect >= 2.2
              // Wide text/font cards stack specimen above family name so text never overlaps.
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: content),
                    if (widget.showName)
                      Container(
                        color: WindowTokens.body.withValues(alpha: 0.75),
                        padding: EdgeInsets.symmetric(
                          horizontal: (4.0 / scale).clamp(1.5, 5.0),
                          vertical: (1.5 / scale).clamp(0.8, 2.5),
                        ),
                        child: Text(
                          widget.displayName,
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
                    if (widget.showName)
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
                            widget.displayName,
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
      ),
    );
  }
}
