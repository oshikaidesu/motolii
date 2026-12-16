// The stage's view: composition viewport orchestration, hit testing, and pointer routing.
// Delegates pan/zoom physics to [stage_nav.dart], per-frame snapshot/desk sync to [stage_frame.dart],
// cursor/overlay/HUD chrome to [stage_overlays.dart], and keyboard/context-menu handling to [stage_shortcuts.dart].
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show HardwareKeyboard, KeyEvent;
import 'package:flutter/widgets.dart';

import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/context_menu.dart';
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
import 'package:motolii/workspace/stage/stage_frame.dart';
import 'package:motolii/workspace/stage/stage_glyph_edit.dart';
import 'package:motolii/workspace/stage/stage_nav.dart';
import 'package:motolii/workspace/stage/stage_overlays.dart';
import 'package:motolii/workspace/stage/stage_pointer.dart';
import 'package:motolii/workspace/stage/stage_shortcuts.dart';
import 'package:motolii/workspace/stage/stage_tokens.dart';
import 'package:motolii/workspace/stage/stage_tool.dart';
import 'package:motolii/workspace/stage/stage_trail.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentNow;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue, layerWord;
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart';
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

  late final StageViewportNav _nav;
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

  void _rebuild() {
    if (mounted) setState(() {});
  }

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

  bool _tryStartSpaceHold() => _nav.tryStartSpaceHold(
    busy:
        _drag.held != null ||
        _draw.drawFrom != null ||
        _draw.brush != null ||
        _draw.lasso != null,
    hasHover: _hoverLocal != null,
  );

  bool _enter(KeyEvent e) => handleStageKeyEvent(
    e,
    ws: WorkspaceScope.read(context),
    drag: _drag,
    draw: _draw,
    camera: _camera,
    pointer: pointer,
    shown: _shown,
    toolMake: widget.tool.make,
    spaceHeld: _nav.spaceHeld,
    spaceDragged: _nav.spaceDragged,
    editingPath: _editingPath,
    cropping: _cropping,
    editingGlyphs: _editingGlyphs,
    glyphs: _glyphs,
    onRebuild: _rebuild,
    onSpace: _nav.setSpaceState,
    onClearEditingPath: () => setState(() => _editingPath = null),
    onClearCropping: () => setState(() => _cropping = null),
    onClearEditingGlyphs: () => setState(() => _editingGlyphs = null),
  );

  void _clearSpaceHoldOnPlayChange() => _nav.clearSpaceState(notify: mounted);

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
    _nav = StageViewportNav(
      vsync: this,
      shown: () => _shown,
      compositionSize: () => WorkspaceScope.read(context).composition.size,
      zoomStep: () => widget.zoom,
      rulerHeight: () => _ruler,
      contentBounds: _contentBounds,
    )..addListener(_rebuild);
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
    if (state != AppLifecycleState.resumed) {
      _nav.clearSpaceState(includeMidPan: true);
    }
  }

  @override
  void didUpdateWidget(StageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.zoom != widget.zoom ||
        oldWidget.zoomReset != widget.zoomReset) {
      _nav.resetZoom();
    } else if (oldWidget.fitAllSeq != widget.fitAllSeq) {
      _nav.fitAll(notify: false);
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
    _nav.clearSpaceState(includeMidPan: true, notify: false);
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
    _nav.dispose();
    desk.release();
    _camera.dispose();
    _drag.dispose();
    _draw.dispose();
    _taps.dispose();
    HardwareKeyboard.instance.removeHandler(_enter);
    super.dispose();
  }

  double get _ruler => widget.rulers ? StageTokens.ruler : 0;

  /// Fits the entire scene (composition + all placed off-stage layers, e.g. a wide scroll canvas) into view.
  void fitAll() => _nav.fitAll();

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

  void _onHover(PointerHoverEvent e, StageViewport v, bool quiet) {
    widget.cursor.value = v.toComposition(e.localPosition);
    final h = quiet ? null : _hitLocal(v, e.localPosition);
    final penLive = widget.tool.make == 'pen' && _draw.penLast != null;
    final nextCursor = widget.tool.make == null && !quiet
        ? stageSelectHoverCursor(_drag, v, e.localPosition, handles, hovered: h)
        : MouseCursor.defer;
    final trailChanged = !quiet && _drag.updateTrailHover(v, e.localPosition);
    final glyphChanged =
        !quiet && _glyphs.updateHover(v, _activeGlyphLayer(), e.localPosition);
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
  }

  void _onExit(PointerExitEvent _) {
    widget.cursor.value = null;
    final clearSpace = _nav.consumeExitSpaceClear();
    if (_hover != null ||
        _hoverLocal != null ||
        _hoverCursor != MouseCursor.defer ||
        clearSpace) {
      setState(() {
        _hover = null;
        _hoverLocal = null;
        _hoverCursor = MouseCursor.defer;
      });
    }
  }

  void _onSecondaryDown(StageViewport v, Offset localPosition) =>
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
      );

  Widget _buildInputSurface(
    StageFrameSnapshot frame, {
    required MouseCursor stageCursor,
    required bool playing,
    required bool scrubbing,
    required bool quiet,
  }) {
    final v = frame.view;
    return TwoFingerGestures(
      onWheelAt: (d, at) => _nav.handleWheelAt(
        v,
        d,
        at,
        drag: _drag,
        camera: _camera,
        pointer: pointer,
        toolMake: widget.tool.make,
      ),
      onPinch: (ratio, at) => _nav.pinchZoom(
        v,
        ratio,
        at,
        toolMake: widget.tool.make,
        camera: _camera,
      ),
      onPan: (by, at) => _nav.handleTwoFingerPan(
        v,
        by,
        at,
        camera: _camera,
        toolMake: widget.tool.make,
      ),
      child: Listener(
        onPointerDown: (e) =>
            _nav.onPointerDown(e, hasActivePointer: pointer.hasActivePointer),
        onPointerMove: (e) => _nav.onPointerMove(e, v),
        onPointerUp: (_) => _nav.onPointerUpOrCancel(),
        onPointerCancel: (_) => _nav.onPointerUpOrCancel(),
        child: MouseRegion(
          cursor: stageCursor,
          onHover: (e) => _onHover(e, v, quiet),
          onExit: _onExit,
          child: SinglePointerSurface(
            onSecondaryDown: (pos) => _onSecondaryDown(v, pos),
            onDown: (p, local) {
              _nav.syncSpaceKeyDown();
              if (_nav.spaceHeld || _nav.spacePanning) return;
              pointer.pointerDown(p, v, local);
            },
            onMove: (p, local) {
              if (_nav.spacePanning && !pointer.owns(p)) return;
              pointer.pointerMove(p, v, local);
            },
            onUp: (p, local) {
              if (_nav.spacePanning && !pointer.owns(p)) return;
              pointer.pointerUp(
                p,
                v,
                local,
                onTap: (pos) => _handleTap(
                  v,
                  pos,
                  pickingTarget: frame.pickingTarget,
                  activeCam: frame.activeCam,
                  selectedIsCamera: frame.selectedIsCamera,
                ),
              );
            },
            onCancel: pointer.pointerCancel,
            child: StageCanvasStack(
              ws: frame.ws,
              view: v,
              scene: frame.scene,
              painterOf: (part, {hasDesk = false}) => frame.painterOf(
                part,
                hasDesk: hasDesk,
                grid: widget.grid,
                safe: widget.safe,
                alpha: widget.alpha,
                pivots: widget.tool.pivots,
                toolMake: widget.tool.make,
                playing: playing,
                scrubbing: scrubbing,
                quiet: quiet,
                hover: _hover,
                drag: _drag,
                glyphs: _glyphs,
              ),
              texture: widget.texture,
              deskTextureId: desk.id,
              snapshot: widget.snapshot,
              selected: widget.selected,
              quiet: quiet,
              editingPath: editingPath,
              editingThisPath: frame.editingThisPath,
              croppingSelected: frame.croppingSelected,
              rulers: widget.rulers,
              rulerHeight: _ruler,
              cursor: widget.cursor,
              draw: _draw,
              drag: _drag,
              pointerLast: pointer.last,
              hoverLocal: _hoverLocal,
              make: widget.tool.make,
              fromCentre: widget.tool.fromCentre,
              onExitPathEdit: () => setState(() => _editingPath = null),
              onExitCrop: () => setState(() => _cropping = null),
              editingGlyphs: frame.editingThisGlyphs,
              glyphScopeLabel: frame.glyph.scopeLabel,
              onExitGlyphEdit: () => setState(() {
                wordsPicked.value = null;
                _editingGlyphs = null;
              }),
            ),
          ),
        ),
      ),
    );
  }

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
            final v = _shown = _nav.viewFor(box.biggest);
            final wsNow = WorkspaceScope.read(context);
            _drag.syncTrailSettle(wsNow.rev, widget.selected);
            final trail = _lastTrail = trailOf.of(
              wsNow,
              widget.selected,
              liveSpec: _drag.liveTrailSpec,
            );
            final frame = StageFrameSnapshot.resolve(
              view: v,
              scene: widget.scene,
              ws: wsNow,
              selected: widget.selected,
              toolMake: widget.tool.make,
              quiet: quiet,
              hover: _hover,
              editingPath: _editingPath,
              cropping: _cropping,
              editingGlyphs: _editingGlyphs,
              activeGlyphId: quiet ? null : _activeGlyphLayer(),
              parent: _parentOf(),
              crop: _cropOf(),
              trail: trail,
              glyphs: _glyphs,
            );
            frame.syncDesk(
              desk: desk,
              dpr: MediaQuery.devicePixelRatioOf(context),
              texture: widget.texture,
              selected: widget.selected,
              grid: widget.grid,
              safe: widget.safe,
              pivots: widget.tool.pivots,
              toolMake: widget.tool.make,
              quiet: quiet,
              editingPath: editingPath,
              hover: _hover,
              draw: _draw,
              drag: _drag,
            );
            final stageCursor = frame.resolveCursor(
              nav: _nav,
              toolMake: widget.tool.make,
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
                      _buildInputSurface(
                        frame,
                        stageCursor: stageCursor,
                        playing: playing,
                        scrubbing: scrubbing,
                        quiet: quiet,
                      ),
                      ...stageChromeOverlays(
                        view: v,
                        box: box,
                        rulerHeight: _ruler,
                        cursor: widget.cursor,
                        showNavigator:
                            widget.navigator &&
                            (_nav.hasCustomZoom || widget.zoom != 0),
                        texture: widget.texture,
                        onPanTo: (pt) => _nav.panTo(pt, v),
                      ),
                    ],
                  ).withHints(
                    stageActionHints(
                      ws: wsNow,
                      toolMake: widget.tool.make,
                      cameraDrag: widget.tool.cameraDrag,
                      snap: widget.tool.snap,
                      editingPath: editingPath,
                      cropping: frame.croppingSelected,
                      editingGlyphs: frame.editingThisGlyphs,
                      pickingTarget: frame.pickingTarget,
                    ),
                  ),
            );
          },
        );
      },
    );
  }
}
