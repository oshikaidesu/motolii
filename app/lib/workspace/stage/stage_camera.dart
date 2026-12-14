// The Camera View tab: authentic production camera output with direct 2D layer editing.
import 'package:flutter/gestures.dart' show kPrimaryButton, kSecondaryButton;
import 'package:flutter/services.dart'
    show
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        KeyRepeatEvent,
        KeyUpEvent,
        LogicalKeyboardKey,
        SystemMouseCursors;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/gestures/gestures.dart' show Gestures;
import 'package:motolii/widgets/gestures/ime_guard.dart'
    show isEditableTextFocused;
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/overlays/context_menu.dart'
    show ContextMenu, ContextMenuState;
import 'package:motolii/widgets/overlays/modal_card.dart' show ModalCard;
import 'package:motolii/widgets/primitives/panel_header.dart' show PanelHeader;
import 'package:motolii/widgets/primitives/picks.dart' show clickKeys;
import 'package:motolii/workspace/stage/selection_handles.dart'
    show
        edgeAxisForHandle,
        hitSelectionHandle,
        paintSelectionHandles,
        selectionHandles;
import 'package:motolii/workspace/stage/stage_overlays.dart'
    show directionalResizeCursor, handleCursorAxis;
import 'package:motolii/workspace/stage/stage_shortcuts.dart'
    show showStageContextMenu;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection;

/// The Camera View tab: renders the active production camera and lets users edit 2D layers directly.
class CameraView extends StatefulWidget {
  const CameraView({super.key});
  @override
  State<CameraView> createState() => _CameraViewState();
}

typedef _CamHold = ({Offset from, bool moved, String? by, String? grip});
typedef _CamSnap = ({
  Rect box,
  List<(double, double)> xs,
  List<(double, double)> ys,
});

class _CameraViewState extends State<CameraView> {
  final _told = CameraViewLink();
  final _focus = FocusNode(debugLabel: 'camera-view');
  final _menu = GlobalKey<ContextMenuState>();
  int? _hover;
  _CamHold? _held;
  Offset? _edgeAxis;
  Offset? _lastLocal;
  double _lastScale = 1.0;
  _CamSnap? _snapTo;
  (double?, double?) _snapMet = (null, null);
  MouseCursor _cursor = MouseCursor.defer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(_look);
  }

  void _look(Duration _) {
    if (!mounted) return;
    final seen =
        context.findAncestorWidgetOfExactType<Offstage>()?.offstage != true;
    _told.tell(WorkspaceScope.read(context), seen);
    WidgetsBinding.instance.addPostFrameCallback(_look);
  }

  @override
  void dispose() {
    if (_held != null) {
      _endDrag(WorkspaceScope.read(context), keep: false);
    }
    _focus.dispose();
    _told.forget();
    super.dispose();
  }

  void _clearDrag() {
    final had =
        _held != null ||
        _edgeAxis != null ||
        _snapTo != null ||
        _snapMet != (null, null);
    _lastLocal = null;
    _snapTo = null;
    if (!had) return;
    if (!mounted) {
      _held = null;
      _edgeAxis = null;
      _snapMet = (null, null);
      return;
    }
    setState(() {
      _held = null;
      _edgeAxis = null;
      _snapMet = (null, null);
      _cursor = MouseCursor.defer;
    });
  }

  void _endDrag(WorkspaceController ws, {required bool keep}) {
    final h = _held;
    _clearDrag();
    if (h == null || !projectOpen(ws)) return;
    if (keep && h.moved) {
      ws.live.letGo(keep: true);
    } else {
      ws.live.cancel();
    }
  }

  Rect _boxBounds(ArtBox b) {
    final p = b.corners;
    return p
        .skip(1)
        .fold(
          Rect.fromPoints(p[0], p[0]),
          (r, q) => r.expandToInclude(Rect.fromPoints(q, q)),
        );
  }

  void _prepareSnap(
    WorkspaceController ws,
    ArtScene scene,
    int hit,
    List<int> peers,
  ) {
    final grabbed = ArtGeometry.boxOf(scene, hit);
    if (grabbed == null || !projectOpen(ws)) {
      _snapTo = null;
      return;
    }
    final moving = <int>{hit, ...peers};
    final byId = {for (final l in ws.layers) l.id: l};
    var grew = true;
    while (grew) {
      grew = false;
      for (final l in ws.layers) {
        if (moving.contains(l.id)) continue;
        if (l.parent != null && moving.contains(l.parent)) {
          moving.add(l.id);
          grew = true;
        }
      }
      for (final mId in moving.toList()) {
        final links = byId[mId]?.groupLinks;
        if (links == null || links.isEmpty) continue;
        for (final lid in links) {
          if (moving.add(lid)) grew = true;
        }
      }
    }
    final comp = ws.composition.size;
    final xs = <(double, double)>[(0, comp.width)];
    final ys = <(double, double)>[(0, comp.height)];
    for (final MapEntry(:key, :value) in scene.boxes.entries) {
      if (moving.contains(key) ||
          scene.isLocked(key) ||
          byId[key]?.hidden == true ||
          !is2dLayer(ws, key)) {
        continue;
      }
      final r = _boxBounds(value);
      xs.add((r.left, r.right));
      ys.add((r.top, r.bottom));
    }
    _snapTo = (box: _boxBounds(grabbed), xs: xs, ys: ys);
  }

  Offset _snapped(Offset by, double scale, {int axis = 0}) {
    final to = _snapTo;
    final keys = HardwareKeyboard.instance;
    final active = keys.isMetaPressed || keys.isControlPressed;
    if (to == null || !active) {
      if (_snapMet != (null, null)) {
        setState(() => _snapMet = (null, null));
      }
      return by;
    }
    final tol = Gestures.snapStage / scale;
    (double, double?) snapAxis({
      required bool horizontal,
      required double d,
      required List<(double, double)> lines,
    }) {
      final lo = horizontal ? to.box.left : to.box.top;
      final size = horizontal ? to.box.width : to.box.height;
      double? bestDiff;
      double? bestLine;
      for (final (a, b) in lines) {
        for (final line in [a, (a + b) / 2, b]) {
          for (final mine in [lo + d, lo + d + size / 2, lo + d + size]) {
            final diff = line - mine;
            if (diff.abs() <= tol &&
                (bestDiff == null || diff.abs() < bestDiff.abs())) {
              bestDiff = diff;
              bestLine = line;
            }
          }
        }
      }
      return bestDiff == null ? (d, null) : (d + bestDiff, bestLine);
    }

    final (x, mx) = axis == 2
        ? (by.dx, null)
        : snapAxis(horizontal: true, d: by.dx, lines: to.xs);
    final (y, my) = axis == 1
        ? (by.dy, null)
        : snapAxis(horizontal: false, d: by.dy, lines: to.ys);
    final nextMet = (mx, my);
    if (nextMet != _snapMet) {
      setState(() => _snapMet = nextMet);
    }
    return Offset(x, y);
  }

  List<int> _hits2dAt(
    WorkspaceController ws,
    ArtScene scene,
    Offset local,
    double scale,
  ) {
    if (scale <= 1e-6) return const [];
    final comp = local / scale;
    final slop = (5.0 / scale).clamp(0.0, 24.0);
    final engineHits = projectOpen(ws)
        ? stageHitsAt(ws, comp.dx, comp.dy, slop: slop)
        : null;
    final raw = engineHits ?? ArtGeometry.hits(scene, comp, slop: slop);
    return [
      for (final id in raw)
        if (!scene.isLocked(id) && is2dLayer(ws, id)) id,
    ];
  }

  Map<String, Offset> _selectedHandles(
    WorkspaceController ws,
    ArtScene scene,
    double scale,
  ) {
    final picked = ws.selected;
    if (picked == null ||
        scale <= 1e-6 ||
        !is2dLayer(ws, picked) ||
        scene.isLocked(picked)) {
      return const {};
    }
    final b = ArtGeometry.boxOf(scene, picked);
    if (b == null) return const {};
    return selectionHandles((p) => p * scale, b, knob: true);
  }

  List<int> _editable2dPeers(
    WorkspaceController ws,
    ArtScene scene,
    int primary,
  ) => ws.many.length > 1 && ws.many.contains(primary)
      ? [
          for (final id in ws.many)
            if (id != primary && is2dLayer(ws, id) && !scene.isLocked(id)) id,
        ]
      : const <int>[];

  MouseCursor _cursorFor(
    (String, String)? handle,
    int? hit,
    Map<String, Offset> handles,
  ) {
    if (_held != null) return SystemMouseCursors.grabbing;
    if (handle case (final by, final grip)) {
      if (by == 'turn') return SystemMouseCursors.grab;
      if (handleCursorAxis(grip, handles) case final axis?) {
        return directionalResizeCursor(axis);
      }
    }
    return hit != null ? SystemMouseCursors.move : MouseCursor.defer;
  }

  void _onHover(
    WorkspaceController ws,
    ArtScene scene,
    Offset local,
    double scale,
  ) {
    if (_held != null) return;
    final handles = _selectedHandles(ws, scene, scale);
    final handle = hitSelectionHandle(handles, local);
    final hit = handle != null
        ? null
        : _hits2dAt(ws, scene, local, scale).firstOrNull;
    final nextCursor = _cursorFor(handle, hit, handles);
    if (hit != _hover || nextCursor != _cursor) {
      setState(() {
        _hover = hit;
        _cursor = nextCursor;
      });
    }
  }

  void _onPointerDown(
    BuildContext context,
    WorkspaceController ws,
    ArtScene scene,
    PointerDownEvent e,
    double scale,
  ) {
    if ((e.buttons & kSecondaryButton) != 0) {
      if (_held != null) _endDrag(ws, keep: false);
      _focus.requestFocus();
      showStageContextMenu(
        context: context,
        menu: _menu.currentState,
        ws: ws,
        localPosition: e.localPosition,
        hits: _hits2dAt(ws, scene, e.localPosition, scale),
        hasEditablePath: (_) => false,
        editingPath: null,
        onTogglePathEdit: (_) {},
      );
      return;
    }
    if ((e.buttons & kPrimaryButton) == 0 || scale <= 1e-6) return;
    _focus.requestFocus();
    final local = e.localPosition;
    final handles = _selectedHandles(ws, scene, scale);
    final found = hitSelectionHandle(handles, local);
    if (found != null && ws.selected != null) {
      final picked = ws.selected!;
      final (by, grip) = found;
      final peers = _editable2dPeers(ws, scene, picked);
      ws.live.hold(picked, peers: peers, onCancel: _clearDrag);
      final comp = local / scale;
      ws.live.update('grip', comp.dx, comp.dy);
      final axis = by == 'edge' ? edgeAxisForHandle(handles, grip) : null;
      _snapTo = null;
      _lastLocal = local;
      _lastScale = scale;
      setState(() {
        _edgeAxis = axis;
        _snapMet = (null, null);
        _held = (from: local, moved: false, by: by, grip: grip);
        _cursor = SystemMouseCursors.grabbing;
      });
      return;
    }
    final hit = _hits2dAt(ws, scene, local, scale).firstOrNull;
    if (hit == null) {
      if (ws.selected != null) ws.select(null);
      return;
    }
    final mods = clickKeys();
    if (ws.many.length > 1 && ws.many.contains(hit)) {
      if (ws.selected != hit) {
        applyLayerSelection(
          ws,
          ws.many,
          primary: hit,
          lead: ws.selection.lead ?? hit,
          inOrder: ws.manyInOrder,
        );
      }
    } else if ((mods.add || mods.span) && ws.many.isNotEmpty) {
      applyLayerSelection(
        ws,
        {...ws.many, hit},
        primary: hit,
        lead: hit,
        inOrder: ws.manyInOrder,
      );
    } else {
      applyLayerSelection(ws, [hit], lead: hit);
    }
    if (!projectOpen(ws)) return;
    final peers = _editable2dPeers(ws, scene, hit);
    ws.live.hold(hit, peers: peers, onCancel: _clearDrag);
    _prepareSnap(ws, scene, hit, peers);
    _lastLocal = local;
    _lastScale = scale;
    setState(() {
      _edgeAxis = null;
      _snapMet = (null, null);
      _held = (from: local, moved: false, by: null, grip: null);
      _cursor = SystemMouseCursors.grabbing;
    });
  }

  void _applyDrag(WorkspaceController ws, Offset local, double scale) {
    final h = _held;
    if (h == null || !projectOpen(ws) || scale <= 1e-6) return;
    _lastLocal = local;
    _lastScale = scale;
    var delta = (local - h.from) / scale;
    final keys = HardwareKeyboard.instance;
    if (h.by case final way?) {
      final sized = way == 'scale' || way == 'edge';
      final even = keys.isShiftPressed && (sized || way == 'turn')
          ? 'even_'
          : '';
      if (way == 'edge' && _edgeAxis != null) {
        final n = _edgeAxis!;
        delta = n * (delta.dx * n.dx + delta.dy * n.dy);
      }
      ws.live.update(
        '$even${sized ? (keys.isAltPressed ? 'scale' : 'side') : way}',
        delta.dx,
        delta.dy,
      );
    } else {
      final axis = keys.isShiftPressed
          ? (delta.dx.abs() >= delta.dy.abs() ? 1 : 2)
          : 0;
      final constrained = switch (axis) {
        1 => Offset(delta.dx, 0),
        2 => Offset(0, delta.dy),
        _ => delta,
      };
      final by = _snapped(constrained, scale, axis: axis);
      ws.live.update('place', by.dx, by.dy);
    }
    if (!h.moved) {
      setState(
        () => _held = (from: h.from, moved: true, by: h.by, grip: h.grip),
      );
    }
  }

  KeyEventResult _onKeyEvent(WorkspaceController ws, KeyEvent e) {
    final key = e.logicalKey;
    if (e is KeyDownEvent &&
        key == LogicalKeyboardKey.escape &&
        _held != null) {
      _endDrag(ws, keep: false);
      return KeyEventResult.handled;
    }
    // Re-evaluate active drag immediately when Cmd/Shift/Alt changes mid-drag.
    if (_held != null &&
        _lastLocal != null &&
        (e is KeyDownEvent || e is KeyUpEvent) &&
        (key == LogicalKeyboardKey.shiftLeft ||
            key == LogicalKeyboardKey.shiftRight ||
            key == LogicalKeyboardKey.altLeft ||
            key == LogicalKeyboardKey.altRight ||
            key == LogicalKeyboardKey.metaLeft ||
            key == LogicalKeyboardKey.metaRight ||
            key == LogicalKeyboardKey.controlLeft ||
            key == LogicalKeyboardKey.controlRight)) {
      _applyDrag(ws, _lastLocal!, _lastScale);
      return KeyEventResult.ignored;
    }
    if (_held == null &&
        (e is KeyDownEvent || e is KeyRepeatEvent) &&
        !ModalCard.isAnyOpen &&
        !isEditableTextFocused()) {
      final keys = HardwareKeyboard.instance;
      if (!keys.isMetaPressed && !keys.isControlPressed && !keys.isAltPressed) {
        final step = keys.isShiftPressed ? Gestures.nudgeShift.toDouble() : 1.0;
        final delta = switch (key) {
          LogicalKeyboardKey.arrowLeft => Offset(-step, 0),
          LogicalKeyboardKey.arrowRight => Offset(step, 0),
          LogicalKeyboardKey.arrowUp => Offset(0, -step),
          LogicalKeyboardKey.arrowDown => Offset(0, step),
          _ => null,
        };
        final picked = ws.selected;
        if (delta != null &&
            picked != null &&
            projectOpen(ws) &&
            is2dLayer(ws, picked)) {
          final scene = ArtScene.of(ws, camera: true);
          if (!scene.isLocked(picked)) {
            final peers = _editable2dPeers(ws, scene, picked);
            ws.live.hold(picked, peers: peers);
            ws.live.update('place', delta.dx, delta.dy);
            ws.live.letGo(keep: true);
            return KeyEventResult.handled;
          }
        }
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final ws = WorkspaceScope.of(context, {
      WorkspaceAspect.structure,
      WorkspaceAspect.stage,
      WorkspaceAspect.layers,
      WorkspaceAspect.picked,
    });
    WorkspaceScope.frameOf(context);
    final id = ws.stageTexture;
    final activeCamId = stageCameraLayer(ws, null);
    final activeCam = activeCamId == null
        ? null
        : ws.layers.where((l) => l.id == activeCamId).firstOrNull;
    final selected2d = is2dLayer(ws, ws.selected)
        ? ws.layers.where((l) => l.id == ws.selected).firstOrNull
        : null;
    final comp = ws.composition.size;
    return Focus(
      focusNode: _focus,
      onKeyEvent: (_, e) => _onKeyEvent(ws, e),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PanelHeader(
            activeCam != null ? activeCam.name : 'Default Camera',
            trailing: [
              Text(
                selected2d != null ? '2D · ${selected2d.name}' : '2D Edit',
                style: TextStyles.micro(Grey.g56),
              ),
            ],
          ),
          Expanded(
            child: ColoredBox(
              color: Grey.g10,
              child: Center(
                child: AspectRatio(
                  aspectRatio: comp.aspectRatio,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final scale = comp.width > 0
                          ? constraints.maxWidth / comp.width
                          : 1.0;
                      return ListenableBuilder(
                        listenable: Listenable.merge([ws.moment, ws.seen]),
                        builder: (context, _) {
                          final scene = ArtScene.of(ws, camera: true);
                          final pickedId =
                              ws.selected != null &&
                                  is2dLayer(ws, ws.selected) &&
                                  !scene.isLocked(ws.selected!)
                              ? ws.selected
                              : null;
                          final pickedBox = pickedId == null
                              ? null
                              : ArtGeometry.boxOf(scene, pickedId);
                          final hoverBox =
                              _hover != null &&
                                  _hover != pickedId &&
                                  is2dLayer(ws, _hover)
                              ? ArtGeometry.boxOf(scene, _hover)
                              : null;
                          final showOverlay =
                              pickedBox != null ||
                              hoverBox != null ||
                              _snapMet != (null, null);
                          return ContextMenu(
                            key: _menu,
                            child: MouseRegion(
                              cursor: _cursor,
                              onHover: (e) =>
                                  _onHover(ws, scene, e.localPosition, scale),
                              onExit: (_) {
                                if (_hover != null ||
                                    (_held == null &&
                                        _cursor != MouseCursor.defer)) {
                                  setState(() {
                                    _hover = null;
                                    if (_held == null) {
                                      _cursor = MouseCursor.defer;
                                    }
                                  });
                                }
                              },
                              child: Listener(
                                key: const ValueKey('ws-camera-view-surface'),
                                behavior: HitTestBehavior.opaque,
                                onPointerDown: (e) => _onPointerDown(
                                  context,
                                  ws,
                                  scene,
                                  e,
                                  scale,
                                ),
                                onPointerMove: (e) =>
                                    _applyDrag(ws, e.localPosition, scale),
                                onPointerUp: (_) => _endDrag(ws, keep: true),
                                onPointerCancel: (_) =>
                                    _endDrag(ws, keep: false),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    if (id == null)
                                      Center(
                                        child: Text(
                                          'No preview frame yet',
                                          style: TextStyles.micro(Grey.g56),
                                        ),
                                      )
                                    else
                                      Texture(
                                        textureId: id,
                                        filterQuality: FilterQuality.medium,
                                      ),
                                    if (showOverlay)
                                      IgnorePointer(
                                        child: CustomPaint(
                                          painter: _Camera2dOverlayPainter(
                                            scale: scale,
                                            selected: pickedBox,
                                            hovered: hoverBox,
                                            grip: _held?.grip,
                                            snapMet: _snapMet,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ).withHints(const [
      ActionHint.lmb('select'),
      ActionHint.drag('move'),
      ActionHint.cmd('snap'),
      ActionHint.rmb('menu'),
      ActionHint.space('play'),
    ]);
  }
}

class _Camera2dOverlayPainter extends CustomPainter {
  const _Camera2dOverlayPainter({
    required this.scale,
    required this.selected,
    required this.hovered,
    required this.grip,
    required this.snapMet,
  });

  final double scale;
  final ArtBox? selected;
  final ArtBox? hovered;
  final String? grip;
  final (double?, double?) snapMet;

  Paint _stroke(Color color, double width) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..isAntiAlias = true;

  @override
  void paint(Canvas canvas, Size size) {
    Offset toScreen(Offset p) => p * scale;
    final accent = WindowTokens.accent;
    if (snapMet.$1 case final sx?) {
      final x = sx * scale;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), _stroke(accent, 1));
    }
    if (snapMet.$2 case final sy?) {
      final y = sy * scale;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), _stroke(accent, 1));
    }
    if (hovered case final b?) {
      final pts = [for (final p in b.corners) toScreen(p)];
      canvas.drawPath(
        Path()..addPolygon(pts, true),
        _stroke(accent.withValues(alpha: 0.45), 1.0),
      );
    }
    if (selected case final b?) {
      final h = selectionHandles(toScreen, b, knob: true);
      paintSelectionHandles(canvas, h, toScreen(b.top), grip: grip);
    }
  }

  @override
  bool shouldRepaint(_Camera2dOverlayPainter old) =>
      old.scale != scale ||
      old.selected != selected ||
      old.hovered != hovered ||
      old.grip != grip ||
      old.snapMet != snapMet;
}
