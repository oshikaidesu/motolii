// The Stage panel: header with view controls, the tool column, the viewport (stage_view.dart) and the tool options strip.
// The image is the work (state/art_scene.dart). The chrome around it stays grey, with the accent only on what is switched on.
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:naked_ui/naked_ui.dart'
    show OverlayAlignment, OverlayPositionConfig, OverlaySide;

import 'package:motolii/workspace/commands/command_keys.dart' show keysOf;
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/context_menu.dart'
    show ContextMenuItem, MenuHost;
import 'package:motolii/widgets/primitives/controls.dart'
    show Pressable, IconPress;
import 'package:motolii/widgets/painting/glyphs.dart';
import 'package:motolii/widgets/primitives/panel_header.dart';
import 'package:motolii/workspace/stage/selection_handles.dart';
import 'package:motolii/workspace/stage/camera_gestures.dart'
    show ensureCameraLayer;
import 'package:motolii/workspace/stage/stage_options.dart';
import 'package:motolii/workspace/stage/stage_tool.dart';
import 'package:motolii/workspace/stage/stage_view.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/stage/toggle.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/storage/project/window_paths.dart';

import 'package:motolii/workspace/state/effects.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/window/panel_layout.dart'
    show StageViewKey;
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

class StagePane extends StatelessWidget {
  const StagePane({super.key});
  @override
  Widget build(BuildContext context) => const Panel(child: _Stage());
}

/// Activates stage tool [index]. Entering Camera mode immediately enters the
/// Boxcam overview (pulling back slightly from the default 1:1 eye so the full
/// frame and corner/roll handles are visible right away) and creates a camera
/// when none exists; switching back to Select keeps the user's current view.
void activateStageTool(WorkspaceController ws, int index) {
  ws.setView(StageViewKey.tool, index);
  if (index != toolCamera || !projectOpen(ws)) return;
  if (!ws.hasCamera) {
    ensureCameraLayer(ws, keepTool: true);
  }
  if (!ws.freeEye) {
    final eye = ws.eye;
    if (eye.length >= 3 &&
        eye[0].abs() < 1e-3 &&
        eye[1].abs() < 1e-3 &&
        (eye[2] - 1.0).abs() < 1e-3) {
      ws.setView(StageViewKey.eye, const [0.0, 0.0, 1.45]);
    }
    ws.setOverview(true);
  }
}

/// The tools as app commands (`tool.select`, `tool.text` ...). Their letters are in the keymap (keymap.dart).
///
/// They work wherever the app has the keys and no text is being typed, as the tool letters of After Effects and
/// Photoshop do, not only while the stage has focus.
Map<String, VoidCallback> stageToolCommands(WorkspaceController ws) => {
  for (final (i, t) in stageTools.indexed)
    'tool.${t.$2.toLowerCase()}': () => activateStageTool(ws, i),
};

class _Stage extends StatefulWidget {
  const _Stage();
  @override
  State<_Stage> createState() => _StageState();
}

class _StageState extends State<_Stage> {
  // The stage's look is kept in the app's view state, so any panel can read it and a reopened app shows the same.
  WorkspaceController get _ws => WorkspaceScope.read(context);
  int get _zoom =>
      _ws.viewOf(StageViewKey.zoom, 0).clamp(0, stageZooms.length - 1);
  set _zoom(int v) => _ws.setView(StageViewKey.zoom, v);
  int get _tool =>
      _ws.viewOf(StageViewKey.tool, 0).clamp(0, stageTools.length - 1);
  set _tool(int v) => activateStageTool(_ws, v);
  bool get _safe => _ws.viewOf(StageViewKey.safe, false);
  set _safe(bool v) => _ws.setView(StageViewKey.safe, v);
  bool get _grid => _ws.viewOf(StageViewKey.grid, false);
  set _grid(bool v) => _ws.setView(StageViewKey.grid, v);
  bool get _alpha => _ws.viewOf(StageViewKey.alpha, false);
  set _alpha(bool v) => _ws.setView(StageViewKey.alpha, v);
  bool get _rulers => _ws.viewOf(StageViewKey.rulers, false);
  set _rulers(bool v) => _ws.setView(StageViewKey.rulers, v);
  bool get _navigator => _ws.viewOf(StageViewKey.navigator, false);
  set _navigator(bool v) => _ws.setView(StageViewKey.navigator, v);
  final _eyeTold = ViewCameraLink();
  final _alphaTold = StageAlphaLink();

  /// Tells the engine which view camera the stage is seen through, when that has changed.
  void _tellEye(WorkspaceController ws) =>
      _eyeTold.tell(ws, ws.freeEye ? ws.eye.join(' ') : '');

  Map<String, int> get _opts =>
      _ws.view.putIfAbsent(StageViewKey.options, () => <String, int>{})
          as Map<String, int>;
  final _cursor = ValueNotifier<Offset?>(null);
  final _focus = FocusNode(debugLabel: 'stage');
  // Used to find what is under a shelf tile dropped on the stage.
  final _view = GlobalKey();
  // The snapshot as it was when taken: a still image among the system's temporary files.
  String? _shot;
  bool _showing = false;
  int _zoomReset = 0;
  int _fitAllSeq = 0;

  @override
  void dispose() {
    _cursor.dispose();
    _focus.dispose();
    _forget();
    super.dispose();
  }

  /// After Effects' Take Snapshot: keeps the frame at the playhead as a still image (the engine's Export Frame).
  ///
  /// While Show Snapshot is held the still is shown over the stage, to compare an earlier look with the current one.
  /// Nothing is undone.
  void _take() {
    if (!projectOpen(_ws)) return;
    // A new name each time, because Flutter's image cache identifies a file by its name.
    final png = newSnapshotPath();
    if (!stageTakeStill(_ws, png)) {
      _ws.notice = 'No snapshot: ${stageErrorWithHint(_ws)}';
      return;
    }
    _forget();
    setState(() => _shot = png);
  }

  void _forget() {
    if (_shot case final was?) deleteSnapshot(was);
  }

  @override
  Widget build(BuildContext context) {
    // The header and the tools around the image are built for these alone (not numeric document scrubs).
    // What follows the playhead and the image being shown is built in [_AtFrame], on every frame.
    final ws = WorkspaceScope.of(context, const {
      WorkspaceAspect.layers,
      WorkspaceAspect.picked,
      WorkspaceAspect.stage,
      WorkspaceAspect.view,
    });
    return DragTarget<VoidCallback>(
      // A shelf tile dropped here does what its double click does, as dropping a device on a track does in Ableton.
      onWillAcceptWithDetails: (_) => true,
      onAcceptWithDetails: (d) {
        // Apply to the layer under the drop, as After Effects does for an effect dragged onto a layer in the
        // Composition panel. Over no layer, apply to the selected layer, as a double click does.
        if ((_view.currentState as StageHandles?)?.hitAt(d.offset)
            case final id?) {
          ws.select(id);
        }
        d.data();
      },
      builder: (context, hot, _) => DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: hot.isEmpty ? null : WindowTokens.chosen,
        ),
        child: Focus(
          focusNode: _focus,
          onKeyEvent: (_, e) {
            // Focus-scoped Esc-to-Select: never steals Esc from Home, modals, popovers, or menus.
            if (e is KeyDownEvent &&
                e.logicalKey == LogicalKeyboardKey.escape &&
                _tool != 0) {
              setState(() => _tool = 0);
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: Column(
            children: [
              PanelHeader(
                ws.isolatedGroup == null
                    ? ''
                    : 'Stage  ›  ${ws.layers.where((l) => l.id == ws.isolatedGroup).firstOrNull?.name ?? 'Group'}',
                trailing: [
                  if (ws.freeEye) ...[
                    Toggle(
                      key: const ValueKey('ws-stage-two-views-toggle'),
                      label: 'Two Views',
                      icon: StageIcon.show,
                      on: ws.layout.isTwoViews,
                      onTap: () => ws.layout.toggleSplitPane(
                        'Camera View',
                        beside: 'Stage',
                      ),
                    ),
                    SizedBox(width: Shape.s(6)),
                    Toggle(
                      key: const ValueKey('ws-stage-edit-view-badge'),
                      label: 'Boxcam',
                      icon: StageIcon.overview,
                      on: true,
                      onTap: () => ws.setOverview(false),
                    ),
                    SizedBox(width: Shape.s(6)),
                  ],
                  if (ws.isolatedGroup != null) ...[
                    Toggle(
                      key: const ValueKey('ws-stage-exit-isolate'),
                      label: 'Exit Focus',
                      icon: StageIcon.overview,
                      on: true,
                      onTap: () => ws.isolateGroup(null),
                    ),
                    SizedBox(width: Shape.s(6)),
                  ],
                  _HeaderMenu(
                    buttonKey: const ValueKey('ws-stage-zoom'),
                    label: stageZooms[_zoom],
                    width: Shape.z(112),
                    items: [
                      for (final (i, label) in stageZooms.indexed)
                        ContextMenuItem(
                          label,
                          () => setState(() {
                            _zoom = i;
                            _zoomReset++;
                          }),
                          id: 'ws-stage-zoom-$i',
                          keys: _zoom == i ? '✓' : '',
                        ),
                      const ContextMenuItem.rule(),
                      ContextMenuItem(
                        'Fit All',
                        () => setState(() => _fitAllSeq++),
                        id: 'ws-stage-zoom-all',
                      ),
                    ],
                  ),
                  SizedBox(width: WindowTokens.gap),
                  _HeaderMenu(
                    buttonKey: const ValueKey('ws-stage-view'),
                    label: 'View',
                    active:
                        _safe ||
                        _grid ||
                        _alpha ||
                        _rulers ||
                        _navigator ||
                        ws.freeEye,
                    width: Shape.z(164),
                    items: [
                      ContextMenuItem(
                        'Edit View',
                        () => ws.setOverview(!ws.freeEye),
                        id: 'ws-stage-overview',
                        keys: ws.freeEye ? '✓' : '',
                      ),
                      const ContextMenuItem.rule(),
                      ContextMenuItem(
                        'Safe Area',
                        () => setState(() => _safe = !_safe),
                        id: 'ws-stage-safe',
                        keys: _safe ? '✓' : '',
                      ),
                      ContextMenuItem(
                        'Grid',
                        () => setState(() => _grid = !_grid),
                        id: 'ws-stage-grid',
                        keys: _grid ? '✓' : '',
                      ),
                      ContextMenuItem(
                        'Alpha',
                        () => setState(() => _alpha = !_alpha),
                        id: 'ws-stage-alpha',
                        keys: _alpha ? '✓' : '',
                      ),
                      ContextMenuItem(
                        'Rulers',
                        () => setState(() => _rulers = !_rulers),
                        id: 'ws-stage-rulers',
                        keys: _rulers ? '✓' : '',
                      ),
                      ContextMenuItem(
                        'Navigator',
                        () => setState(() => _navigator = !_navigator),
                        id: 'ws-stage-navigator',
                        keys: _navigator ? '✓' : '',
                      ),
                      const ContextMenuItem.rule(),
                      ContextMenuItem(
                        'Take Snapshot',
                        _take,
                        id: 'ws-snapshot-take',
                      ),
                      if (_shot != null)
                        ContextMenuItem('Clear Snapshot', () {
                          _forget();
                          setState(() {
                            _shot = null;
                            _showing = false;
                          });
                        }, id: 'ws-snapshot-clear'),
                    ],
                  ),
                  if (_shot != null) ...[
                    SizedBox(width: WindowTokens.gap),
                    // After Effects' Show Snapshot: the still is shown only while the button is held.
                    Pressable(
                      key: const ValueKey('ws-snapshot-show'),
                      onPressChange: (down) {
                        if (down != _showing) setState(() => _showing = down);
                      },
                      builder: (_, h) {
                        final on = _showing;
                        final ink = on
                            ? WindowTokens.accent
                            : (h ? Grey.g91 : Grey.g56);
                        return AnimatedContainer(
                          duration: Motion.dur,
                          curve: Motion.ease,
                          height: Shape.z(20),
                          padding: EdgeInsets.only(
                            left: Shape.s(6),
                            right: Shape.s(8),
                          ),
                          decoration: BoxDecoration(
                            color: on
                                ? Grey.g26
                                : (h ? WindowTokens.raised : WindowTokens.well),
                            borderRadius: Shape.round(WindowTokens.radius),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              StageIconMark(StageIcon.show, ink),
                              SizedBox(width: Shape.s(5)),
                              Text(
                                'Show',
                                style: TextStyles.label(
                                  on || h ? Grey.g95 : Grey.g63,
                                ).copyWith(fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        );
                      },
                    ).withHints(const [ActionHint.lmb('hold')]),
                  ],
                ],
              ),
              Expanded(
                child: _AtFrame(
                  child: _ToolColumn(
                    active: _tool,
                    onChanged: (i) {
                      setState(() => _tool = i);
                      // Focus Stage so Esc immediately returns to Select after picking a tool from the rail.
                      _focus.requestFocus();
                    },
                    onTwice: (kind) => _whole(ws, kind),
                  ),
                  builder: (context, scene, toolColumn) {
                    _tellEye(ws);
                    _alphaTold.tell(ws, _alpha);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              toolColumn,
                              Expanded(
                                child: StageView(
                                  key: _view,
                                  scene: scene,
                                  selected: ws.selected,
                                  zoom: _zoom,
                                  zoomReset: _zoomReset,
                                  fitAllSeq: _fitAllSeq,
                                  grid: _grid,
                                  safe: _safe,
                                  alpha: _alpha,
                                  rulers: _rulers,
                                  navigator: _navigator,
                                  cursor: _cursor,
                                  onPoke: _focus.requestFocus,
                                  texture: ws.stageTexture,
                                  snapshot: _showing ? _shot : null,
                                  tool: StageTool(
                                    make: const [
                                      null,
                                      'rect',
                                      'circle',
                                      'pen',
                                      'text',
                                      'brush',
                                      'camera',
                                    ][_tool],
                                    brushSize: const [
                                      8.0,
                                      16.0,
                                      32.0,
                                    ][_opts['brush.size'] ?? 1],
                                    brushTool: const [
                                      1,
                                      0,
                                      2,
                                      3,
                                    ][_opts['brush.kind'] ?? 0],
                                    smooth: _opts['draw.smooth'] ?? 2,
                                    cameraDrag: _opts['cam.drag'] ?? 0,
                                    fromCentre: (_opts['ell.from'] ?? 0) == 1,
                                    snap:
                                        _tool == 0 &&
                                        (_opts['sel.snap'] ?? 0) == 1,
                                    pivots: (_opts['sel.pivot'] ?? 0) == 1,
                                    group:
                                        _tool == 0 &&
                                        (_opts['sel.level'] ?? 0) == 1,
                                    mask:
                                        (_opts[_tool == 1
                                                    ? 'rect.mode'
                                                    : 'pen.mode'] ??
                                                0) ==
                                            1 &&
                                        (_tool == 1 || _tool == 3),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              OptionsStrip(
                tool: _tool,
                opts: _opts,
                onOpt: (k, v) => setState(() => _opts[k] = v),
                layer: ws.layer,
                ws: ws,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Builds what follows the playhead and the image being shown, with the scene as it is then: on every frame, and
/// whenever what surrounds it is built. What surrounds it is not built for a frame.
class _AtFrame extends StatelessWidget {
  const _AtFrame({required this.child, required this.builder});
  final Widget child;
  final Widget Function(BuildContext context, ArtScene scene, Widget child)
  builder;

  @override
  Widget build(BuildContext context) {
    WorkspaceScope.frameOf(context);
    WorkspaceScope.pictureOf(context);
    final ws = WorkspaceScope.read(context);
    return builder(
      context,
      WorkspaceController.timed(
        'stage scene',
        () => ArtScene.of(ws, camera: !ws.freeEye),
      ),
      child,
    );
  }
}

/// A shape tool clicked twice adds a shape as large as the canvas at once, as in After Effects.
void _whole(WorkspaceController ws, String kind) {
  ws.whole(kind);
  ws.setView(StageViewKey.tool, 0);
}

// ---- header menu -------------------------------------------------------------------------------------------------------

/// Compact dropdown chip in the Stage header, opening a [MenuHost] anchored below its right edge.
class _HeaderMenu extends StatefulWidget {
  const _HeaderMenu({
    required this.buttonKey,
    required this.label,
    required this.items,
    required this.width,
    this.active = false,
  });
  final Key buttonKey;
  final String label;
  final List<ContextMenuItem> items;
  final double width;
  final bool active;
  @override
  State<_HeaderMenu> createState() => _HeaderMenuState();
}

class _HeaderMenuState extends State<_HeaderMenu> {
  final _menu = MenuController();

  @override
  Widget build(BuildContext context) => MenuHost(
    controller: _menu,
    useRootOverlay: true,
    items: widget.items,
    width: widget.width,
    positioning: const OverlayPositionConfig(
      side: OverlaySide.bottom,
      alignment: OverlayAlignment.end,
    ),
    child: Pressable(
      key: widget.buttonKey,
      cursor: SystemMouseCursors.click,
      onTap: () => _menu.isOpen ? _menu.close() : _menu.open(),
      builder: (_, hover) => Container(
        height: Shape.z(22),
        padding: EdgeInsets.symmetric(horizontal: Shape.s(8)),
        decoration: BoxDecoration(
          color: hover ? Grey.g20 : WindowTokens.well,
          borderRadius: Shape.round(WindowTokens.radius),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.active) ...[
              Container(
                width: Shape.z(5),
                height: Shape.z(5),
                decoration: BoxDecoration(
                  color: WindowTokens.accent,
                  shape: BoxShape.circle,
                ),
              ),
              SizedBox(width: Shape.s(5)),
            ],
            Text(
              widget.label,
              style: TextStyles.label(
                hover || widget.active ? Grey.g95 : Grey.g76,
              ),
            ),
            SizedBox(width: Shape.s(4)),
            Text('▾', style: TextStyles.micro(Grey.g56)),
          ],
        ),
      ),
    ),
  );
}

// ---- tool column -------------------------------------------------------------------------------------------------------

/// The column of tool buttons on the left edge of the stage.
class _ToolColumn extends StatefulWidget {
  const _ToolColumn({
    required this.active,
    required this.onChanged,
    required this.onTwice,
  });
  final int active;
  final ValueChanged<int> onChanged;
  final ValueChanged<String> onTwice;
  @override
  State<_ToolColumn> createState() => _ToolColumnState();
}

class _ToolColumnState extends State<_ToolColumn> {
  // The tool last pressed, and when.
  var _last = (-1, 0);

  void _press(int i) {
    final now = DateTime.now().millisecondsSinceEpoch,
        twice = _last.$1 == i && now - _last.$2 < 500;
    _last = (i, now);
    if (twice && (i == 1 || i == 2)) {
      return widget.onTwice(i == 1 ? 'rect' : 'circle');
    }
    widget.onChanged(i);
  }

  @override
  Widget build(BuildContext context) => Container(
    width: WindowTokens.rail,
    decoration: BoxDecoration(
      color: WindowTokens.body,
      border: Border(right: BorderSide(color: WindowTokens.line)),
    ),
    child: SingleChildScrollView(
      padding: EdgeInsets.symmetric(vertical: Shape.s(6)),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < stageTools.length; i++) ...[
            if (i == 1 || i == 3 || i == 6)
              Container(
                width: Shape.z(20),
                height: 1,
                margin: EdgeInsets.symmetric(vertical: Shape.s(5)),
                color: WindowTokens.line,
              ),
            if (i != 0 && i != 1 && i != 3 && i != 6)
              SizedBox(height: Shape.s(3)),
            IconPress(
              (ink) => Glyph(stageTools[i].$1, size: Shape.z(16), color: ink),
              key: ValueKey('ws-tool-$i'),
              tip: stageTools[i].$2,
              keys: keysOf(context, 'tool.${stageTools[i].$2.toLowerCase()}'),
              size: Shape.z(28),
              rest: WindowTokens.body,
              ink: Grey.g63,
              on: i == widget.active,
              onTap: () => _press(i),
            ).withHints([
              const ActionHint.lmb('select'),
              if (i == 1 || i == 2) const ActionHint.dblClick('fullsize'),
            ]),
          ],
        ],
      ),
    ),
  );
}
