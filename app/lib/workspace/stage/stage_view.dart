// The stage's view: composition viewport, pan/zoom physics, hit testing, and pointer orchestration.
// Delegates cursor/overlay/HUD chrome to [stage_overlays.dart] and keyboard/context-menu handling to [stage_shortcuts.dart].
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/widgets/gestures/gestures.dart' show Gestures;
import 'package:motolii/widgets/gestures/single_pointer.dart';
import 'package:motolii/widgets/gestures/two_finger_gestures.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart'
    show textClassPicked, wordsPicked;
import 'package:motolii/workspace/stage/camera_gestures.dart';
import 'package:motolii/workspace/stage/draw_tools.dart';
import 'package:motolii/workspace/stage/selection_handles.dart';
import 'package:motolii/workspace/stage/stage_context.dart';
import 'package:motolii/workspace/stage/stage_desk.dart';
import 'package:motolii/workspace/stage/stage_drag.dart';
import 'package:motolii/workspace/stage/stage_glyph_edit.dart';
import 'package:motolii/workspace/stage/stage_overlays.dart';
import 'package:motolii/workspace/stage/stage_pointer.dart';
import 'package:motolii/workspace/stage/stage_shortcuts.dart';
import 'package:motolii/workspace/stage/stage_tokens.dart';
import 'package:motolii/workspace/stage/stage_tool.dart';
import 'package:motolii/workspace/stage/stage_trail.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/stage/view_painter.dart';
import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentNow;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue, layerWord;
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/window/panel_layout.dart'
    show StageViewKey;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// The stage viewport.
/// It draws the scene, handles pointer input for selecting, moving and drawing layers, and reports the pointer position.
class StageView extends StatefulWidget {
  const StageView({
    super.key,
    required this.scene,
    required this.selected,
    required this.zoom,
    this.zoomReset = 0,
    this.fitAllSeq = 0,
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
  final int fitAllSeq;
  final bool grid, safe, alpha, rulers, navigator;

  /// The pointer in composition px while it is over the viewport; the HUD and the rulers read it.
  final ValueNotifier<Offset?> cursor;
  final VoidCallback? onPoke;
  @override
  State<StageView> createState() => _StageViewState();
}

class _StageViewState extends State<StageView>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver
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
  late final StageGlyphController _glyphs;
  late final CameraGestures _camera;
  late final DrawTools _draw;
  late final StagePointer pointer;
  late final desk = StageDesk(alive: () => mounted, rebuild: setState);
  late final trailOf = StageTrail(alive: () => mounted, rebuild: setState);
  StageTrailData? _lastTrail;

  @override
  StageTrailData? get trail => _lastTrail;

  void _rebuild() => setState(() {});

  Offset _pan = Offset.zero;
  double? _customScale;
  double? _targetScale;
  Offset? _zoomAnchor;
  late final Ticker _zoomTicker;
  Duration _lastTick = Duration.zero;
  int? _hover;
  Offset? _hoverLocal;
  MouseCursor _hoverCursor = MouseCursor.defer;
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
    final ws = WorkspaceScope.read(context),
        v = _shown,
        scene = widget.scene,
        b = ArtGeometry.boxOf(scene, widget.selected),
        l = scene.layer(widget.selected);
    if (v == null || b == null || l == null || is2dLayer(ws, widget.selected)) {
      return const {};
    }
    return selectionHandles(
      v.toScreen,
      b,
      knob: l.kind != LayerKind.camera,
      crop: _cropOf(),
    );
  }

  List<double> _cropOf() {
    final ws = WorkspaceScope.read(context), t = widget.selected;
    if (!projectOpen(ws) || t == null || _cropping != t || !_croppable(t)) {
      return const [];
    }
    final at = documentNow(ws) ?? 0;
    return [for (final n in cropSides) layerValue(ws, t, n, at) ?? 0];
  }

  bool _croppable(int? id) {
    final l = id == null ? null : widget.scene.layer(id);
    return l != null && l.kind.canCrop;
  }

  int? _cropping;
  int? _editingPath;
  int? _editingGlyphs;
  final _taps = StageTapDispatcher();

  int? _activeGlyphLayer() {
    final sel = widget.selected;
    if (sel == null || widget.scene.layer(sel)?.kind != LayerKind.text) {
      return null;
    }
    if (_editingGlyphs == sel) return sel;
    final p = wordsPicked.value;
    if (p != null && p.end > p.start) {
      final raw = layerWord(WorkspaceScope.read(context), sel, 'text');
      if (p.text == raw) return sel;
    }
    return null;
  }

  @override
  bool get editingPath =>
      widget.tool.make == 'pen' ||
      (_editingPath != null && _editingPath == widget.selected);

  bool _hasEditablePath(int? id) {
    if (id == null) return false;
    final ws = WorkspaceScope.read(context);
    return projectOpen(ws) && stagePathPoints(ws, id).isNotEmpty;
  }

  WorkspaceController? _ws;

  bool _tryStartSpaceHold() {
    final busy =
        _drag.held != null ||
        _draw.drawFrom != null ||
        _draw.brush != null ||
        _draw.lasso != null;
    if (busy) return true;
    if (_hoverLocal != null) {
      setState(() {
        _spaceHeld = true;
        _spaceDragged = false;
      });
      return true;
    }
    return false;
  }

  bool _enter(KeyEvent e) => handleStageKeyEvent(
    e,
    ws: WorkspaceScope.read(context),
    drag: _drag,
    draw: _draw,
    camera: _camera,
    pointer: pointer,
    shown: _shown,
    toolMake: widget.tool.make,
    spaceHeld: _spaceHeld,
    spaceDragged: _spaceDragged,
    editingPath: _editingPath,
    cropping: _cropping,
    editingGlyphs: _editingGlyphs,
    glyphs: _glyphs,
    onRebuild: _rebuild,
    onSpace: ({held, panning, dragged}) => setState(() {
      if (held != null) _spaceHeld = held;
      if (panning != null) _spacePanning = panning;
      if (dragged != null) _spaceDragged = dragged;
    }),
    onClearEditingPath: () => setState(() => _editingPath = null),
    onClearCropping: () => setState(() => _cropping = null),
    onClearEditingGlyphs: () => setState(() => _editingGlyphs = null),
  );

  void _clearSpaceHoldOnPlayChange() {
    if (_spaceHeld || _spacePanning || _spaceDragged) {
      if (mounted) {
        setState(() {
          _spaceHeld = false;
          _spacePanning = false;
          _spaceDragged = false;
        });
      } else {
        _spaceHeld = false;
        _spacePanning = false;
        _spaceDragged = false;
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextWs = WorkspaceScope.read(context);
    if (!identical(_ws, nextWs)) {
      _ws?.on[WorkspaceAspect.playing]!.removeListener(
        _clearSpaceHoldOnPlayChange,
      );
      if (identical(_ws?.onStageSpaceHold, _tryStartSpaceHold)) {
        _ws?.onStageSpaceHold = null;
      }
      _ws = nextWs;
      nextWs.on[WorkspaceAspect.playing]!.addListener(
        _clearSpaceHoldOnPlayChange,
      );
    }
    nextWs.onStageSpaceHold = _tryStartSpaceHold;
  }

  @override
  void initState() {
    super.initState();
    _zoomTicker = createTicker(_onZoomTick);
    _drag = StageDrag(this)..addListener(_rebuild);
    _glyphs = StageGlyphController(
      ws: () => WorkspaceScope.read(context),
      rebuild: _rebuild,
      editingGlyphsLayer: () => _editingGlyphs,
    );
    _camera = CameraGestures(this, _drag)..addListener(_rebuild);
    _draw = DrawTools(this)..addListener(_rebuild);
    pointer = StagePointer(
      drag: _drag,
      camera: _camera,
      draw: _draw,
      glyphs: _glyphs,
      glyphLayer: _activeGlyphLayer,
      tool: () => widget.tool,
      ws: () => WorkspaceScope.read(context),
      hit: _hitLocal,
      cursor: widget.cursor,
    );
    wordsPicked.addListener(_rebuild);
    textClassPicked.addListener(_rebuild);
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_enter);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed &&
        (_spaceHeld || _spacePanning || _midPanning)) {
      setState(() {
        _spaceHeld = false;
        _spacePanning = false;
        _spaceDragged = false;
        _midPanning = false;
      });
    }
  }

  @override
  void didUpdateWidget(StageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.zoom != widget.zoom ||
        oldWidget.zoomReset != widget.zoomReset) {
      _stopZoomAnim();
      _customScale = null;
      _pan = Offset.zero;
    } else if (oldWidget.fitAllSeq != widget.fitAllSeq) {
      fitAll();
    }
    if (oldWidget.tool.make != widget.tool.make) {
      _draw.endPenPath(); // Another tool: the pen's next point starts a new shape.
      _glyphs.endDrag(keep: false);
      _cropping = null;
      _editingPath = null;
      _editingGlyphs = null;
    } else if (oldWidget.selected != widget.selected) {
      if (_cropping != widget.selected) _cropping = null;
      if (_editingPath != widget.selected) _editingPath = null;
      if (_editingGlyphs != widget.selected) {
        _glyphs.endDrag(keep: false);
        _editingGlyphs = null;
      }
      if (widget.tool.make != 'pen') _draw.endPenPath();
    }
  }

  @override
  void deactivate() {
    _ws?.on[WorkspaceAspect.playing]!.removeListener(
      _clearSpaceHoldOnPlayChange,
    );
    if (identical(_ws?.onStageSpaceHold, _tryStartSpaceHold)) {
      _ws?.onStageSpaceHold = null;
    }
    _spaceHeld = false;
    _spacePanning = false;
    _spaceDragged = false;
    _midPanning = false;
    super.deactivate();
  }

  @override
  void dispose() {
    _ws?.on[WorkspaceAspect.playing]!.removeListener(
      _clearSpaceHoldOnPlayChange,
    );
    if (identical(_ws?.onStageSpaceHold, _tryStartSpaceHold)) {
      _ws?.onStageSpaceHold = null;
    }
    WidgetsBinding.instance.removeObserver(this);
    wordsPicked.removeListener(_rebuild);
    textClassPicked.removeListener(_rebuild);
    _glyphs.endDrag(keep: false);
    _zoomTicker.dispose();
    desk.release();
    _camera.dispose();
    _drag.dispose();
    _draw.dispose();
    _taps.dispose();
    HardwareKeyboard.instance.removeHandler(_enter);
    super.dispose();
  }

  void _stopZoomAnim() {
    if (_zoomTicker.isActive) _zoomTicker.stop();
    _targetScale = null;
    _lastTick = Duration.zero;
  }

  double get _ruler => widget.rulers ? StageTokens.ruler : 0;

  /// Fits the entire scene (composition + all placed off-stage layers, e.g. a wide scroll canvas) into view.
  void fitAll() {
    final v = _shown;
    if (v == null) return;
    _stopZoomAnim();
    final fitted = v.fitRect(_contentBounds(), margin: StageTokens.fitMargin);
    setState(() {
      _customScale = fitted.scale;
      _pan = fitted.pan;
    });
  }

  Rect _contentBounds() {
    final comp = WorkspaceScope.read(context).composition.size;
    var bounds = Rect.fromLTWH(0, 0, comp.width, comp.height);
    for (final box in widget.scene.boxes.values) {
      for (final c in box.corners) {
        if (!c.dx.isFinite || !c.dy.isFinite) continue;
        bounds = bounds.expandToInclude(Rect.fromPoints(c, c));
      }
    }
    return bounds;
  }

  void _applyZoom(StageViewport v, double nextScale, Offset anchor) {
    final clamped = nextScale.clamp(stageMinScale, stageMaxScale);
    final nextPan = v.zoomPan(anchor, clamped);
    final nextV = StageViewport.of(
      Size(v.area.right, v.area.bottom),
      composition: WorkspaceScope.read(context).composition.size,
      zoom: widget.zoom,
      customScale: clamped,
      pan: nextPan,
      ruler: _ruler,
      margin: StageTokens.fitMargin,
    );
    setState(() {
      _customScale = clamped;
      _pan = nextV.clampPan(nextPan, contentBounds: _contentBounds());
    });
  }

  void _smoothZoomWheel(StageViewport v, Offset delta, Offset at) {
    final cur = _targetScale ?? _customScale ?? v.scale;
    _targetScale = (cur * math.exp(-delta.dy * Gestures.zoomWheelRate)).clamp(
      stageMinScale,
      stageMaxScale,
    );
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
    composition: WorkspaceScope.read(context).composition.size,
    zoom: widget.zoom,
    customScale: _customScale,
    pan: _pan,
    ruler: _ruler,
    margin: StageTokens.fitMargin,
  );

  List<int> _hitsLocal(StageViewport v, Offset local) {
    final d = v.toComposition(local),
        slop = (5.0 / v.scale).clamp(0.0, 24.0),
        ws = WorkspaceScope.read(context);
    final engineHits = projectOpen(ws)
        ? stageHitsAt(ws, d.dx, d.dy, slop: slop)
        : null;
    // 2D layers are edited exclusively in Camera View so Stage never misgrabs them.
    final raw = [
      for (final id
          in engineHits ?? ArtGeometry.hits(widget.scene, d, slop: slop))
        if (!widget.scene.isLocked(id) && !is2dLayer(ws, id)) id,
    ];
    if (!widget.tool.group || !projectOpen(ws)) return raw;
    final out = <int>[];
    for (final id in raw) {
      final top = stageOutermost(ws, id);
      if (!out.contains(top)) out.add(top);
    }
    return out;
  }

  int? _hitLocal(StageViewport v, Offset local) =>
      _hitsLocal(v, local).firstOrNull;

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
      _pan = v.clampPan(_pan + by, contentBounds: _contentBounds());
    });
  }

  /// Centers the viewport on composition coordinate [compPoint] (used by StageNavigator click/drag).
  void _panTo(Offset compPoint, StageViewport v) {
    final targetScreen = v.toScreen(compPoint);
    final delta = v.area.center - targetScreen;
    _panBy(delta, v);
  }

  void _handleTap(
    StageViewport v,
    Offset localPosition, {
    required bool pickingTarget,
    required int? activeCam,
    required bool selectedIsCamera,
  }) => _taps.handleTap(
    ws: WorkspaceScope.read(context),
    scene: widget.scene,
    view: v,
    localPosition: localPosition,
    toolMake: widget.tool.make,
    pickingTarget: pickingTarget,
    activeCam: activeCam,
    selectedIsCamera: selectedIsCamera,
    draw: _draw,
    camera: _camera,
    hitsLocal: _hitsLocal,
    hasEditablePath: _hasEditablePath,
    croppable: _croppable,
    cropping: _cropping,
    editingPath: _editingPath,
    editingGlyphs: _editingGlyphs,
    glyphs: _glyphs,
    trail: _lastTrail,
    onPoke: widget.onPoke,
    onSubModeChanged: (crop, editingPath) => setState(() {
      _cropping = crop;
      _editingPath = editingPath;
      if (crop != null || editingPath != null) _editingGlyphs = null;
    }),
    onEditingGlyphsChanged: (next) => setState(() {
      _editingGlyphs = next;
      if (next != null) {
        _cropping = null;
        _editingPath = null;
      }
    }),
  );

  bool _midPanning = false;
  bool _spaceHeld = false;
  bool _spacePanning = false;
  bool _spaceDragged = false;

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
                wsNow = WorkspaceScope.read(context);
            _drag.syncTrailSettle(wsNow.rev, widget.selected);
            final trail = _lastTrail = trailOf.of(
              wsNow,
              widget.selected,
              liveSpec: _drag.liveTrailSpec,
            );
            final activeCam = stageCameraLayer(wsNow, widget.selected);
            final selectedIsCamera =
                widget.selected != null &&
                scene.layer(widget.selected)?.kind == LayerKind.camera;
            final pickingTarget =
                wsNow.viewOf(StageViewKey.pickTarget, false) &&
                activeCam != null;
            final lockedTarget = activeCam == null
                ? null
                : cameraTargetOf(wsNow, activeCam);
            final camActive = widget.tool.make == 'camera' || pickingTarget;
            final inCamView = camActive && !wsNow.freeEye;
            final editingThisPath =
                _editingPath != null && _editingPath == widget.selected;
            final activeGlyphId = quiet ? null : _activeGlyphLayer();
            final glyphQuads = activeGlyphId == null
                ? const <List<Offset>>[]
                : stageTextGlyphQuads(wsNow, activeGlyphId);
            final glyphBasis = activeGlyphId == null
                ? null
                : stageTextGlyphBasis(wsNow, activeGlyphId);
            final glyphRaw = activeGlyphId == null
                ? ''
                : layerWord(wsNow, activeGlyphId, 'text');
            final glyphRange = activeGlyphId == null
                ? null
                : activeGlyphRange(glyphRaw, glyphQuads.length);
            final glyphClass = activeGlyphId == null
                ? null
                : _glyphs.classScopeState(
                    activeGlyphId,
                    glyphRaw,
                    glyphQuads.length,
                    layerWord(wsNow, activeGlyphId, 'text_styles'),
                  );
            final stageSelected = is2dLayer(wsNow, widget.selected)
                ? null
                : widget.selected;
            ViewPainter painter(
              ViewPart part, {
              bool hasDesk = false,
            }) => ViewPainter(
              scene,
              v,
              editingThisPath ? null : stageSelected,
              _hover == stageSelected ? null : _hover,
              grid: widget.grid,
              safe: widget.safe,
              alpha: widget.alpha,
              part: part,
              hasDesk: hasDesk,
              pivots: widget.tool.pivots,
              met: _drag.met,
              gaps: _drag.gaps,
              hideGizmos: quiet,
              keepCameraGizmos: playing && !scrubbing,
              trail: trail,
              parent: _parentOf(),
              grip: _drag.heldGrip,
              crop: _cropOf(),
              cameraTarget: lockedTarget,
              cameraMode: camActive,
              editView: wsNow.freeEye,
              cameraOrbiting: _drag.held?.by == 'orbit',
              cameraHover:
                  (widget.tool.make == 'camera' && inCamView) || pickingTarget
                  ? _hover
                  : null,
              falloffRing: _drag.falloffRing,
              liveTrailOverride: _drag.liveTrailOverride,
              hoverTrailSeg: _drag.hoverTrailSeg,
              glyphQuads: glyphQuads,
              glyphBasis: glyphBasis,
              glyphRangeStart: glyphRange?.cleanStart,
              glyphRangeEnd: glyphRange?.cleanEnd,
              glyphClassMatched: glyphClass?.matched ?? const {},
              glyphOverridden: glyphClass?.overridden ?? const {},
              glyphClassRep: glyphClass?.rep,
              hoverGlyph: _glyphs.hoverGlyph,
              showGlyphOutlines:
                  _editingGlyphs != null && _editingGlyphs == widget.selected,
            );
            desk.follow(
              wsNow,
              v,
              dpr: MediaQuery.devicePixelRatioOf(context),
              textured: widget.texture != null,
            );
            final liveHover = quiet ? null : _hover;
            desk.pick(quiet ? null : widget.selected, quiet ? null : liveHover);
            desk.overlay(
              buildStageDeskOverlaySpec(
                ws: wsNow,
                v: v,
                grid: widget.grid,
                safe: widget.safe,
                pivots: widget.tool.pivots,
                quiet: quiet,
                editingPath: editingPath,
                camActive: camActive,
                inCamView: inCamView,
                pickingTarget: pickingTarget,
                toolMake: widget.tool.make,
                parent: _parentOf(),
                lockedTarget: lockedTarget,
                hover: _hover,
                crop: _cropOf(),
                lasso: _draw.lasso,
                heldGrip: _drag.heldGrip,
                snapMet: _drag.met,
              ),
            );
            final stageCursor = resolveStageCursor(
              midPanning: _midPanning,
              spacePanning: _spacePanning,
              spaceHeld: _spaceHeld,
              pickingTarget: pickingTarget,
              make: widget.tool.make,
              inCamView: inCamView,
              activeCam: activeCam,
              liveHover: liveHover,
              quiet: quiet,
              hoverLocal: _hoverLocal,
              hoverCursor: _hoverCursor,
              drag: _drag,
              handles: handles,
            );
            return ContextMenu(
              key: _menu,
              child:
                  Stack(
                    fit: StackFit.expand,
                    children: [
                      TwoFingerGestures(
                        onWheelAt: (d, at) {
                          if (_drag.held?.by == 'point') {
                            _drag.adjustPointFalloff(
                              v,
                              d.dy,
                              pointer.last ?? at,
                            );
                          } else if (widget.tool.make == 'camera') {
                            _camera.dolly(d.dy);
                          } else {
                            _smoothZoomWheel(v, d, at);
                          }
                        },
                        onPinch: (ratio, at) => _pinchZoom(v, ratio, at),
                        onPan: (by, at) {
                          final k = HardwareKeyboard.instance;
                          if (k.isAltPressed ||
                              k.isMetaPressed ||
                              k.isControlPressed) {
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
                            } else if (_spaceHeld &&
                                e.buttons == kPrimaryMouseButton &&
                                !pointer.hasActivePointer) {
                              setState(() {
                                _spacePanning = true;
                                _spaceDragged = true;
                              });
                            }
                          },
                          onPointerMove: (e) {
                            if ((_midPanning &&
                                    (e.buttons & kMiddleMouseButton) != 0) ||
                                (_spacePanning &&
                                    (e.buttons & kPrimaryMouseButton) != 0)) {
                              _panBy(e.delta, v);
                            }
                          },
                          onPointerUp: (_) {
                            _midPanning = false;
                            if (_spacePanning) {
                              setState(() => _spacePanning = false);
                            }
                          },
                          onPointerCancel: (_) {
                            _midPanning = false;
                            if (_spacePanning) {
                              setState(() => _spacePanning = false);
                            }
                          },
                          child: MouseRegion(
                            cursor: stageCursor,
                            onHover: (e) {
                              widget.cursor.value = v.toComposition(
                                e.localPosition,
                              );
                              final h = quiet
                                  ? null
                                  : _hitLocal(v, e.localPosition);
                              final penLive =
                                  widget.tool.make == 'pen' &&
                                  _draw.penLast != null;
                              final nextCursor =
                                  widget.tool.make == null && !quiet
                                  ? stageSelectHoverCursor(
                                      _drag,
                                      v,
                                      e.localPosition,
                                      handles,
                                      hovered: h,
                                    )
                                  : MouseCursor.defer;
                              final trailChanged =
                                  !quiet &&
                                  _drag.updateTrailHover(v, e.localPosition);
                              final glyphChanged =
                                  !quiet &&
                                  _glyphs.updateHover(
                                    v,
                                    _activeGlyphLayer(),
                                    e.localPosition,
                                  );
                              if (h != _hover ||
                                  penLive ||
                                  trailChanged ||
                                  glyphChanged ||
                                  nextCursor != _hoverCursor) {
                                setState(() {
                                  _hover = h;
                                  _hoverLocal = e.localPosition;
                                  _hoverCursor = nextCursor;
                                });
                              } else {
                                _hoverLocal = e.localPosition;
                              }
                            },
                            onExit: (_) {
                              widget.cursor.value = null;
                              final clearSpace = _spaceHeld && !_spacePanning;
                              if (_hover != null ||
                                  _hoverLocal != null ||
                                  _hoverCursor != MouseCursor.defer ||
                                  clearSpace) {
                                setState(() {
                                  _hover = null;
                                  _hoverLocal = null;
                                  _hoverCursor = MouseCursor.defer;
                                  if (clearSpace) {
                                    _spaceHeld = false;
                                    _spaceDragged = false;
                                  }
                                });
                              }
                            },
                            child: SinglePointerSurface(
                              onSecondaryDown: (localPosition) =>
                                  showStageContextMenu(
                                    context: context,
                                    menu: _menu.currentState,
                                    ws: WorkspaceScope.read(context),
                                    localPosition: localPosition,
                                    hits: _hitsLocal(v, localPosition),
                                    hasEditablePath: _hasEditablePath,
                                    editingPath: _editingPath,
                                    onTogglePathEdit: (next) => setState(() {
                                      _cropping = null;
                                      _editingGlyphs = null;
                                      _editingPath = next;
                                    }),
                                    editingGlyphs: _editingGlyphs,
                                    onToggleGlyphEdit: (next) => setState(() {
                                      _cropping = null;
                                      _editingPath = null;
                                      _editingGlyphs = next;
                                    }),
                                  ),
                              onDown: (p, local) {
                                if (_spaceHeld &&
                                    !HardwareKeyboard
                                        .instance
                                        .logicalKeysPressed
                                        .contains(LogicalKeyboardKey.space)) {
                                  setState(() {
                                    _spaceHeld = false;
                                    _spacePanning = false;
                                    _spaceDragged = false;
                                  });
                                }
                                if (_spaceHeld || _spacePanning) return;
                                pointer.pointerDown(p, v, local);
                              },
                              onMove: (p, local) {
                                if (_spacePanning && !pointer.owns(p)) return;
                                pointer.pointerMove(p, v, local);
                              },
                              onUp: (p, local) {
                                if (_spacePanning && !pointer.owns(p)) return;
                                pointer.pointerUp(
                                  p,
                                  v,
                                  local,
                                  onTap: (localPosition) => _handleTap(
                                    v,
                                    localPosition,
                                    pickingTarget: pickingTarget,
                                    activeCam: activeCam,
                                    selectedIsCamera: selectedIsCamera,
                                  ),
                                );
                              },
                              onCancel: pointer.pointerCancel,
                              child: StageCanvasStack(
                                ws: wsNow,
                                view: v,
                                scene: scene,
                                painterOf: painter,
                                texture: widget.texture,
                                deskTextureId: desk.id,
                                snapshot: widget.snapshot,
                                selected: widget.selected,
                                quiet: quiet,
                                editingPath: editingPath,
                                editingThisPath: editingThisPath,
                                croppingSelected:
                                    _cropping != null &&
                                    _cropping == widget.selected,
                                rulers: widget.rulers,
                                rulerHeight: _ruler,
                                cursor: widget.cursor,
                                draw: _draw,
                                drag: _drag,
                                pointerLast: pointer.last,
                                hoverLocal: _hoverLocal,
                                make: widget.tool.make,
                                fromCentre: widget.tool.fromCentre,
                                onExitPathEdit: () =>
                                    setState(() => _editingPath = null),
                                onExitCrop: () =>
                                    setState(() => _cropping = null),
                                editingGlyphs:
                                    _editingGlyphs != null &&
                                    _editingGlyphs == widget.selected,
                                glyphScopeLabel: glyphClass == null
                                    ? null
                                    : '@${glyphClass.rule}',
                                onExitGlyphEdit: () => setState(() {
                                  wordsPicked.value = null;
                                  _editingGlyphs = null;
                                }),
                              ),
                            ),
                          ),
                        ),
                      ),
                      ...stageChromeOverlays(
                        view: v,
                        box: box,
                        rulerHeight: _ruler,
                        cursor: widget.cursor,
                        showNavigator:
                            widget.navigator &&
                            (_customScale != null || widget.zoom != 0),
                        texture: widget.texture,
                        onPanTo: (pt) => _panTo(pt, v),
                      ),
                    ],
                  ).withHints(
                    stageActionHints(
                      ws: wsNow,
                      toolMake: widget.tool.make,
                      cameraDrag: widget.tool.cameraDrag,
                      snap: widget.tool.snap,
                      editingPath: editingPath,
                      cropping:
                          _cropping != null && _cropping == widget.selected,
                      editingGlyphs:
                          _editingGlyphs != null &&
                          _editingGlyphs == widget.selected,
                      pickingTarget: pickingTarget,
                    ),
                  ),
            );
          },
        );
      },
    );
  }
}
