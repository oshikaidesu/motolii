// The stage's view: the composition centred on a dark surround, rulers and guides, overlays, the selection, the zoom
// HUD and the navigator, and the pan, zoom, hover, key handling and pointer gestures over them.
// It repaints only when the scene, the selection, the hover or the view changes. The pointer readout repaints the rulers alone.
import 'package:motolii/widgets/picks.dart' show clickKeys;
import 'package:motolii/workspace/stage/stage_previews.dart';
import 'package:motolii/workspace/stage/stage_trail.dart';
import 'package:motolii/workspace/stage/stage_desk.dart';
import 'package:motolii/workspace/stage/stage_pointer.dart';

import 'dart:async' show Timer;
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/storage/snapshot_files.dart';
import 'package:motolii/widgets/context_menu.dart';
import 'package:motolii/widgets/single_pointer.dart';
import 'package:motolii/widgets/two_finger_gestures.dart';
import 'package:motolii/workspace/commands/layer_menu.dart';
import 'package:motolii/workspace/edits/make_relation.dart';
import 'package:motolii/workspace/shelf/code_field.dart' show CodeField;
import 'package:motolii/workspace/stage/camera_gestures.dart';
import 'package:motolii/workspace/stage/draw_tools.dart';
import 'package:motolii/workspace/stage/hud.dart';
import 'package:motolii/workspace/stage/selection_handles.dart';
import 'package:motolii/workspace/stage/stage_context.dart';
import 'package:motolii/workspace/stage/stage_drag.dart';
import 'package:motolii/workspace/stage/stage_navigator.dart';
import 'package:motolii/workspace/stage/stage_tokens.dart';
import 'package:motolii/workspace/stage/stage_tool.dart';
import 'package:motolii/workspace/stage/pick_marks.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/stage/ruler_painter.dart';
import 'package:motolii/workspace/stage/view_painter.dart';
import 'package:motolii/workspace/state/art_scene.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/workspace_aspect.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection;

/// The stage viewport.
/// It draws the scene, handles pointer input for selecting, moving and drawing layers, and reports the pointer position.
class StageView extends StatefulWidget {
  const StageView({
    super.key,
    required this.scene,
    required this.selected,
    required this.zoom,
    this.zoomReset = 0,
    required this.grid,
    required this.safe,
    this.alpha = false,
    this.rulers = false,
    this.navigator = false,
    required this.cursor,
    this.onPoke,
    this.texture,
    this.tool = const StageTool(),
    this.snapshot,
  });

  /// The active tool and its options.
  final StageTool tool;

  /// The engine's image of the stage as a Flutter texture id. When null, the stand-in art is painted.
  final int? texture;

  /// A still image taken earlier, laid over the stage while it is shown.
  final String? snapshot;
  final ArtScene scene;
  final int? selected;
  final int zoom;
  final int zoomReset;
  final bool grid, safe, alpha, rulers, navigator;

  /// The pointer in composition px while it is over the viewport; the HUD and the rulers read it.
  final ValueNotifier<Offset?> cursor;
  final VoidCallback? onPoke;
  @override
  State<StageView> createState() => _StageViewState();
}

class _StageViewState extends State<StageView>
    with SingleTickerProviderStateMixin
    implements StageHandles, StageContext {
  @override
  WorkspaceController get workspace => WorkspaceScope.read(context);
  @override
  ArtScene get scene => widget.scene;
  @override
  int? get selected => widget.selected;
  @override
  StageTool get tool => widget.tool;
  @override
  List<double> get crop => _cropOf();

  // The drag in progress, the camera gestures that are carried on through it, and the strokes of the drawing tools.
  late final StageDrag _drag;
  late final CameraGestures _camera;
  late final DrawTools _draw;
  late final StagePointer pointer;
  late final desk = StageDesk(alive: () => mounted, rebuild: setState);
  late final trailOf = StageTrail(alive: () => mounted, rebuild: setState);

  void _rebuild() => setState(() {});

  Offset _pan = Offset.zero;
  double? _customScale;
  double? _targetScale;
  Offset? _zoomAnchor;
  late final Ticker _zoomTicker;
  Duration _lastTick = Duration.zero;
  int? _hover;
  Offset? _hoverLocal;
  StageViewport?
  _shown; // The view as last laid out, so handle positions match the screen.

  @override
  int? hitAt(Offset global) {
    final box = context.findRenderObject() as RenderBox?, v = _shown;
    return box == null || v == null
        ? null
        : _hitLocal(v, box.globalToLocal(global));
  }

  @override
  Map<String, Offset> get handles {
    final v = _shown,
        scene = widget.scene,
        b = ArtGeometry.boxOf(scene, widget.selected),
        l = scene.layer(widget.selected);
    if (v == null || b == null || l == null) return const {};
    final (form, round) = _formOf();
    return selectionHandles(
      v.toScreen,
      b,
      knob: l.kind != LayerKind.camera,
      form: form,
      round: round,
      crop: _cropOf(),
    );
  }

  /// The selected image's crop, as the share cut from each side, while it is being cropped; empty otherwise.
  List<double> _cropOf() {
    final ws = WorkspaceScope.read(context), t = widget.selected;
    if (!stageConnected(ws) ||
        t == null ||
        _cropping != widget.selected ||
        !_croppable(widget.selected)) {
      return const [];
    }
    final at = stageNow(ws);
    return [for (final n in cropSides) stageValue(ws, t, n, at) ?? 0];
  }

  /// Any placed, visible layer can be cropped — a photo, a video, text, a solid or a shape — as in Google Slides.
  /// Groups, particles, audio, the camera and the background are left out.
  bool _croppable(int? id) {
    if (id == null) return false;
    final l = widget.scene.layer(id);
    return l != null &&
        const {
          LayerKind.shape,
          LayerKind.text,
          LayerKind.image,
        }.contains(l.kind);
  }

  // Double-clicking a selected image starts cropping: bars appear on its sides until a click elsewhere or Enter.
  // Figma's Crop and Keynote's image editing work this way.
  int? _cropping;
  int? _tapped;
  Timer? _tapWait;
  bool _enter(KeyEvent e) {
    if (widget.tool.make == 'pen' &&
        _draw.penLast != null &&
        (e.logicalKey == LogicalKeyboardKey.shiftLeft ||
            e.logicalKey == LogicalKeyboardKey.shiftRight)) {
      setState(() {});
    }
    if (e is! KeyDownEvent) return false;
    // Ignored while the user is typing text or editing code.
    final focusContext = primaryFocus?.context;
    if (focusContext?.findAncestorWidgetOfExactType<EditableText>() != null ||
        focusContext?.findAncestorStateOfType<EditableTextState>() != null ||
        focusContext?.findAncestorWidgetOfExactType<CodeField>() != null) {
      return false;
    }
    // Escape cancels a drag or a drawing in progress (GESTURES key.4).
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      if (_draw.drawFrom != null ||
          _draw.brush != null ||
          _draw.lasso != null ||
          _drag.isPullingGuide ||
          _drag.held != null) {
        pointer.cancel();
        return true;
      }
      if (widget.tool.make == 'pen' && _draw.penLast != null) {
        _draw.endPenPath();
        WorkspaceScope.read(context).setView('stage.tool', 0);
        setState(() {});
        return true;
      }
      if (WorkspaceScope.read(context).viewOf('stage.pickTarget', false)) {
        WorkspaceScope.read(context).setView('stage.pickTarget', false);
        return true;
      }
      if (widget.tool.make == 'camera' && _camera.releaseIfLocked()) {
        return true;
      }
      if (_cropping != null) {
        setState(() => _cropping = null);
        return true;
      }
      return false;
    }
    if (e.logicalKey == LogicalKeyboardKey.enter &&
        widget.tool.make == 'pen' &&
        _draw.penLast != null) {
      _draw.endPenPath();
      WorkspaceScope.read(context).setView('stage.tool', 0);
      setState(() {});
      return true;
    }
    if (_cropping == null || e.logicalKey != LogicalKeyboardKey.enter) {
      return false;
    }
    setState(() => _cropping = null);
    return true;
  }

  @override
  void initState() {
    super.initState();
    _zoomTicker = createTicker(_onZoomTick);
    _drag = StageDrag(this)..addListener(_rebuild);
    _camera = CameraGestures(this, _drag)..addListener(_rebuild);
    _draw = DrawTools(this)..addListener(_rebuild);
    pointer = StagePointer(
      drag: _drag,
      camera: _camera,
      draw: _draw,
      tool: () => widget.tool,
      ws: () => WorkspaceScope.read(context),
      hit: _hitLocal,
      cursor: widget.cursor,
    );
    HardwareKeyboard.instance.addHandler(_enter);
  }

  /// The selected shape's kind and corner radius, for its handles.
  (String, double) _formOf() {
    final ws = WorkspaceScope.read(context), t = widget.selected;
    if (t == null || stageWord(ws, t, 'kind') != 'shape') return ('', 0);
    return (
      stageWord(ws, t, 'shape'),
      stageValue(ws, t, 'round', stageNow(ws)) ?? 0,
    );
  }

  @override
  void didUpdateWidget(StageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.zoom != widget.zoom ||
        oldWidget.zoomReset != widget.zoomReset) {
      _stopZoomAnim();
      _customScale = null;
      _pan = Offset.zero;
    }
    if (oldWidget.tool.make != widget.tool.make) {
      _draw.endPenPath(); // Another tool: the pen's next point starts a new shape.
      _cropping = null;
    } else if (oldWidget.selected != widget.selected) {
      _cropping = null;
      _draw.endPenPath();
    }
  }

  @override
  void dispose() {
    _zoomTicker.dispose();
    desk.release();
    _camera.dispose();
    _drag.dispose();
    _draw.dispose();
    _tapWait?.cancel();
    HardwareKeyboard.instance.removeHandler(_enter);
    super.dispose();
  }

  void _stopZoomAnim() {
    if (_zoomTicker.isActive) _zoomTicker.stop();
    _targetScale = null;
    _lastTick = Duration.zero;
  }

  double get _ruler => widget.rulers ? StageTokens.ruler : 0;

  void _applyZoom(StageViewport v, double nextScale, Offset anchor) {
    final clamped = nextScale.clamp(.05, 16.0);
    final nextPan = v.zoomPan(anchor, clamped);
    final nextV = StageViewport.of(
      Size(v.area.right, v.area.bottom),
      composition: ArtGeometry.comp,
      zoom: widget.zoom,
      customScale: clamped,
      pan: nextPan,
      ruler: _ruler,
      margin: StageTokens.fitMargin,
    );
    setState(() {
      _customScale = clamped;
      _pan = nextV.clampPan(nextPan);
    });
  }

  void _smoothZoomWheel(StageViewport v, Offset delta, Offset at) {
    final cur = _targetScale ?? _customScale ?? v.scale;
    _targetScale = (cur * math.exp(-delta.dy * .0024)).clamp(.05, 16.0);
    _zoomAnchor = at;
    _customScale ??= v.scale;
    if (!_zoomTicker.isActive) {
      _lastTick = Duration.zero;
      _zoomTicker.start();
    }
  }

  void _onZoomTick(Duration elapsed) {
    final v = _shown, target = _targetScale, anchor = _zoomAnchor;
    if (v == null || target == null || anchor == null) {
      return _stopZoomAnim();
    }
    final dt = _lastTick == Duration.zero
        ? .016
        : ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(.001, .05);
    _lastTick = elapsed;
    final cur = _customScale ?? v.scale;
    final alpha = 1 - math.exp(-dt * 24.0);
    final next = math.exp(
      math.log(cur) + (math.log(target) - math.log(cur)) * alpha,
    );
    final done = (next - target).abs() / target < .0015;
    _applyZoom(v, done ? target : next, anchor);
    if (done) _stopZoomAnim();
  }

  void _pinchZoom(StageViewport v, double ratio, Offset at) {
    if (widget.tool.make == 'camera') {
      _camera.dollyPinch(ratio);
      return;
    }
    _stopZoomAnim();
    _applyZoom(v, v.scale * ratio, at);
  }

  StageViewport _view(Size size) => StageViewport.of(
    size,
    composition: ArtGeometry.comp,
    zoom: widget.zoom,
    customScale: _customScale,
    pan: _pan,
    ruler: _ruler,
    margin: StageTokens.fitMargin,
  );

  int? _hitLocal(StageViewport v, Offset local) {
    final d = v.toComposition(local),
        id = ArtGeometry.hit(widget.scene, d),
        ws = WorkspaceScope.read(context);
    if (widget.tool.group && stageConnected(ws) && id != null) {
      return stageOutermost(ws, id);
    }
    return id;
  }

  int? _parentOf() {
    final ws = WorkspaceScope.read(context), t = widget.selected;
    final p = t == null ? 0 : stageParentOf(ws, t);
    return p > 0 ? p : null;
  }

  /// Pans by [by] (two-finger trackpad or middle-mouse drag). Smoothly detaches from Fit if panned.
  void _panBy(Offset by, StageViewport v) {
    _stopZoomAnim();
    setState(() {
      _customScale ??= v.scale;
      _pan = v.clampPan(_pan + by);
    });
  }

  /// Centers the viewport on composition coordinate [compPoint] (used by StageNavigator click/drag).
  void _panTo(Offset compPoint, StageViewport v) {
    final targetScreen = v.toScreen(compPoint);
    final delta = v.area.center - targetScreen;
    _panBy(delta, v);
  }

  bool _midPanning = false;

  final _menu = GlobalKey<ContextMenuState>();

  @override
  Widget build(BuildContext context) {
    final wsRoot = WorkspaceScope.read(context);
    final playing = WorkspaceScope.of(context, {
      WorkspaceAspect.playing,
    }).playing;
    return ValueListenableBuilder<bool>(
      valueListenable: wsRoot.live.scrubbing,
      builder: (context, scrubbing, _) {
        final quiet = scrubbing || playing;
        return LayoutBuilder(
          builder: (context, box) {
            final v = _shown = _view(box.biggest),
                scene = widget.scene,
                trail = trailOf.of(
                  WorkspaceScope.read(context),
                  widget.selected,
                );
            final wsNow = WorkspaceScope.read(context);
            final activeCam = stageCameraLayer(wsNow, widget.selected);
            final selectedIsCamera =
                widget.selected != null &&
                scene.layer(widget.selected)?.kind == LayerKind.camera;
            final pickingTarget =
                wsNow.viewOf('stage.pickTarget', false) && activeCam != null;
            final lockedTarget = activeCam == null
                ? null
                : cameraTargetOf(wsNow, activeCam);
            final camActive =
                (widget.tool.make == 'camera' ||
                    selectedIsCamera ||
                    pickingTarget) &&
                activeCam != null;
            final inCamView = camActive && !wsNow.freeEye;
            // What the stage paints around and over the preview: the one painter, once for all of it or once for each side of the engine's image.
            ViewPainter painter(ViewPart part, {bool marked = false}) =>
                ViewPainter(
                  scene,
                  v,
                  widget.selected,
                  _hover == widget.selected ? null : _hover,
                  grid: widget.grid,
                  safe: widget.safe,
                  alpha: widget.alpha,
                  part: part,
                  pivots: widget.tool.pivots,
                  met: _drag.met,
                  gaps: _drag.gaps,
                  hideGizmos: quiet,
                  keepCameraGizmos: playing && !scrubbing,
                  marked: marked,
                  trail: trail,
                  parent: _parentOf(),
                  grip: _drag.heldGrip,
                  form: _formOf(),
                  crop: _cropOf(),
                  cameraTarget: lockedTarget,
                  cameraMode: camActive,
                  cameraOrbiting: _drag.held?.by == 'orbit',
                  cameraHover:
                      (widget.tool.make == 'camera' && inCamView) ||
                          pickingTarget
                      ? _hover
                      : null,
                  falloffRing: _drag.falloffRing,
                );
            desk.follow(
              WorkspaceScope.read(context),
              v,
              dpr: MediaQuery.devicePixelRatioOf(context),
              textured: widget.texture != null,
            );
            desk.pick(
              quiet ||
                      (widget.tool.make == 'camera' && inCamView) ||
                      pickingTarget
                  ? null
                  : widget.selected,
              quiet ||
                      (widget.tool.make == 'camera' && inCamView) ||
                      pickingTarget
                  ? null
                  : _hover,
            );
            final stageCursor = pickingTarget
                ? (_hover != null && _hover != activeCam
                      ? SystemMouseCursors.click
                      : SystemMouseCursors.precise)
                : widget.tool.make == 'camera'
                ? (_drag.held != null
                      ? SystemMouseCursors.grabbing
                      : (inCamView && _hover != null && _hover != activeCam
                            ? SystemMouseCursors.click
                            : SystemMouseCursors.grab))
                : (widget.tool.make == 'pen' || widget.tool.make == 'brush'
                      ? SystemMouseCursors.precise
                      : MouseCursor.defer);
            return ContextMenu(
              key: _menu,
              child: TwoFingerGestures(
                onWheelAt: (d, at) {
                  if (_drag.held?.by == 'point') {
                    _drag.adjustPointFalloff(v, d.dy, pointer.last ?? at);
                  } else if (widget.tool.make == 'camera') {
                    _camera.dolly(d.dy);
                  } else {
                    _smoothZoomWheel(v, d, at);
                  }
                },
                onPinch: (ratio, at) => _pinchZoom(v, ratio, at),
                onPan: (by, at) {
                  final k = HardwareKeyboard.instance;
                  if (k.isAltPressed || k.isMetaPressed) {
                    if (widget.tool.make == 'camera') {
                      _camera.dolly(-by.dy);
                    } else {
                      _smoothZoomWheel(v, Offset(0, -by.dy), at);
                    }
                  } else {
                    _panBy(by, v);
                  }
                },
                child: Listener(
                  onPointerDown: (e) {
                    if (e.buttons == kMiddleMouseButton) {
                      _midPanning = true;
                    }
                  },
                  onPointerMove: (e) {
                    if (_midPanning && (e.buttons & kMiddleMouseButton) != 0) {
                      _panBy(e.delta, v);
                    }
                  },
                  onPointerUp: (_) => _midPanning = false,
                  onPointerCancel: (_) => _midPanning = false,
                  child: MouseRegion(
                    cursor: _midPanning
                        ? SystemMouseCursors.grabbing
                        : stageCursor,
                    onHover: (e) {
                      widget.cursor.value = v.toComposition(e.localPosition);
                      final h = _hitLocal(v, e.localPosition);
                      final penLive =
                          widget.tool.make == 'pen' && _draw.penLast != null;
                      if (h != _hover || penLive) {
                        setState(() {
                          _hover = h;
                          _hoverLocal = e.localPosition;
                        });
                      } else {
                        _hoverLocal = e.localPosition;
                      }
                    },
                    onExit: (_) {
                      widget.cursor.value = null;
                      if (_hover != null || _hoverLocal != null) {
                        setState(() {
                          _hover = null;
                          _hoverLocal = null;
                        });
                      }
                    },
                    child: SinglePointerSurface(
                      onSecondaryDown: (localPosition) {
                        // Context menu for the layer under the pointer, same as on its bar.
                        final ws = WorkspaceScope.read(context),
                            id = _hitLocal(v, localPosition),
                            l = ws.layers.where((l) => l.id == id).firstOrNull;
                        // On the empty stage, what can be done there.
                        _menu.currentState?.show(
                          localPosition,
                          l != null
                              ? layerContextMenu(context, ws, l)
                              : emptyContextMenu(context, ws),
                        );
                      },
                      onDown: pointer.pointerDown,
                      onMove: (p, local) => pointer.pointerMove(p, v, local),
                      onUp: (p, local) => pointer.pointerUp(
                        p,
                        v,
                        local,
                        onTap: (localPosition) {
                          widget.onPoke?.call();
                          if (pickingTarget) {
                            final hit = _hitLocal(v, localPosition),
                                ws = WorkspaceScope.read(context);
                            ws.setView('stage.pickTarget', false);
                            if (hit != null && hit != activeCam) {
                              _camera.tapLayer(hit);
                            }
                            return;
                          }
                          if (widget.tool.make == 'pen') {
                            return _draw.pen(
                              v,
                              localPosition,
                              localPosition,
                            ); // A click makes a corner point.
                          }
                          if (widget.tool.make == 'brush') {
                            return; // A stroke is drawn, not clicked.
                          }
                          if (widget.tool.make == 'camera') {
                            final ws = WorkspaceScope.read(context);
                            if (stageConnected(ws) && !ws.hasCamera) {
                              ensureCameraLayer(ws, keepTool: true);
                              return;
                            }
                            _camera.tapLayer(_hitLocal(v, localPosition));
                            return;
                          }
                          if (widget.tool.make != null) {
                            return _draw.drawAt(
                              v,
                              localPosition,
                            ); // A click creates one layer there.
                          }
                          final hit = _hitLocal(v, localPosition),
                              ws = WorkspaceScope.read(context);
                          if (selectedIsCamera &&
                              HardwareKeyboard.instance.isAltPressed &&
                              hit != null &&
                              hit != activeCam) {
                            _camera.tapLayer(hit);
                            return;
                          }
                          final keys = clickKeys();
                          if (keys.add || keys.span) {
                            return hit == null ? null : clickLayer(ws, hit); // Shift or Cmd adds or removes the layer; on empty space nothing is lost.
                          }
                          final twice = hit != null && hit == _tapped;
                          _tapWait?.cancel();
                          _tapped = twice ? null : hit;
                          if (!twice) {
                            _tapWait = Timer(
                              kDoubleTapTimeout,
                              () => _tapped = null,
                            );
                          }
                          applyLayerSelection(ws, [?hit], lead: hit);
                          final crop = twice && _croppable(hit) ? hit : null;
                          if (crop != _cropping) {
                            setState(() => _cropping = crop);
                          }
                        },
                      ),
                      onCancel: pointer.pointerCancel,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          RepaintBoundary(
                            child: CustomPaint(
                              painter: painter(
                                widget.texture == null
                                    ? ViewPart.all
                                    : ViewPart.under,
                              ),
                            ),
                          ),
                          if (desk.id case final deskId?
                              when widget.texture != null) ...[
                            // The whole pane as the engine draws it: the area off the stage is half covered and the selected layer is marked.
                            Positioned.fromRect(
                              rect: v.area,
                              child: IgnorePointer(
                                child: Texture(
                                  textureId: deskId,
                                  filterQuality: FilterQuality.medium,
                                ),
                              ),
                            ),
                            Positioned.fromRect(
                              rect: v.compositionRect,
                              child: const IgnorePointer(
                                child: SizedBox(key: ValueKey('ws-stage-comp')),
                              ),
                            ), // Where the canvas lies inside it.
                          ] else
                            Positioned.fromRect(
                              rect: v.compositionRect,
                              child: IgnorePointer(
                                child: widget.texture == null
                                    ? const SizedBox(
                                        key: ValueKey('ws-stage-comp'),
                                      )
                                    : ClipRect(
                                        key: const ValueKey('ws-stage-comp'),
                                        child: Texture(
                                          textureId: widget.texture!,
                                          filterQuality: FilterQuality.medium,
                                        ),
                                      ),
                              ),
                            ),
                          if (widget.snapshot case final shot?) // While Show Snapshot is held, the earlier frame is drawn over the canvas.
                            Positioned.fromRect(
                              rect: v.compositionRect,
                              child: IgnorePointer(
                                child: Image(
                                  image: snapshotImage(shot),
                                  key: const ValueKey('ws-stage-snapshot'),
                                  fit: BoxFit.fill,
                                  gaplessPlayback: true,
                                ),
                              ),
                            ),
                          if (!quiet &&
                              widget.selected != null &&
                              stageConnected(WorkspaceScope.read(context))) // The selected path's own points, so they can be grabbed.
                            IgnorePointer(
                              child: CustomPaint(
                                size: Size.infinite,
                                painter: PointsPainter(
                                  [
                                    for (final p in stagePathPoints(
                                      WorkspaceScope.read(context),
                                      widget.selected!,
                                    ))
                                      v.toScreen(p),
                                  ],
                                  [
                                    for (final (h, o) in stagePathHandles(
                                      WorkspaceScope.read(context),
                                      widget.selected!,
                                    ))
                                      (v.toScreen(h), v.toScreen(o)),
                                  ],
                                ),
                              ),
                            ),
                          ?stageDrawPreview(
                            draw: _draw,
                            view: v,
                            last: pointer.last,
                            hover: _hoverLocal,
                            make: widget.tool.make,
                            fromCentre: widget.tool.fromCentre,
                          ),
                          ?stageHeldSays(drag: _drag, last: pointer.last),
                          if (widget.texture != null)
                            IgnorePointer(
                              child: CustomPaint(
                                painter: painter(
                                  ViewPart.over,
                                  marked: desk.id != null,
                                ),
                              ),
                            ),
                          if (widget.rulers)
                            IgnorePointer(
                              child: CustomPaint(
                                painter: RulerPainter(v, widget.cursor, scene),
                              ),
                            ),
                          PickMarks(scene: scene, v: v, lasso: _draw.lasso),
                          // The brush path so far, drawn thin; once released the stroke belongs to the engine.
                          if (_draw.brush case final way?)
                            IgnorePointer(
                              child: CustomPaint(painter: BrushWay(way)),
                            ),
                          Positioned(
                            left: _ruler + StageTokens.pad,
                            bottom: StageTokens.pad,
                            child: Hud(scale: v.scale, cursor: widget.cursor),
                          ),
                          if (widget.navigator &&
                              (_customScale != null || widget.zoom != 0) &&
                              box.maxWidth > 360 &&
                              box.maxHeight > 220)
                            Positioned(
                              right: StageTokens.pad,
                              bottom: StageTokens.pad,
                              child: StageNavigator(
                                scene: scene,
                                view: v,
                                texture: widget.texture,
                                onPanTo: (pt) => _panTo(pt, v),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
