// The Camera View tab: authentic production camera output with direct 2D layer editing.
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kPrimaryButton;
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, LogicalKeyboardKey, SystemMouseCursors;
import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/primitives/panel_header.dart' show PanelHeader;
import 'package:motolii/widgets/primitives/picks.dart' show clickKeys;
import 'package:motolii/workspace/stage/selection_handles.dart'
    show selectionHandles;
import 'package:motolii/workspace/stage/stage_tokens.dart';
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

class _CameraViewState extends State<CameraView> {
  final _told = CameraViewLink();
  final _focus = FocusNode(debugLabel: 'camera-view');
  int? _hover;
  _CamHold? _held;
  Offset? _edgeAxis;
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
    if (_held == null && _edgeAxis == null) return;
    if (!mounted) {
      _held = null;
      _edgeAxis = null;
      return;
    }
    setState(() {
      _held = null;
      _edgeAxis = null;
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

  (String, String)? _findHandle(Map<String, Offset> handles, Offset local) {
    if (handles.isEmpty) return null;
    final c0 = handles['corner 0'];
    final c1 = handles['corner 1'];
    final c3 = handles['corner 3'];
    final body = handles['body'];
    final tiny =
        c0 != null &&
        c1 != null &&
        c3 != null &&
        math.min((c1 - c0).distance, (c3 - c0).distance) < 24.0;
    if (tiny && body != null && (body - local).distance <= 6.0) return null;
    var near = 10.0;
    String? by, grip;
    for (final MapEntry(:key, :value) in handles.entries) {
      final kind = switch (key.split(' ').first) {
        'corner' => 'scale',
        'side' => 'edge',
        'turn' => 'turn',
        _ => null,
      };
      if (kind == null) continue;
      final d = (value - local).distance;
      if (d > near) continue;
      near = d;
      by = kind;
      grip = key;
    }
    for (var i = 0; by == null && handles.containsKey('turn') && i < 4; i++) {
      final c = handles['corner $i'];
      final a = handles['corner ${(i + 1) % 4}'];
      final b = handles['corner ${(i + 3) % 4}'];
      if (c == null ||
          a == null ||
          b == null ||
          (c - a).distance < 1 ||
          (c - b).distance < 1) {
        continue;
      }
      final p = local - c;
      final u = (c - a) / (c - a).distance;
      final w = (c - b) / (c - b).distance;
      final s = p.dx * u.dx + p.dy * u.dy;
      final r = p.dx * w.dx + p.dy * w.dy;
      if (s >= 0 && r >= 0 && s <= 14.58 && r <= 14.58) {
        by = 'turn';
        grip = 'turn';
      }
    }
    return by == null || grip == null ? null : (by, grip);
  }

  MouseCursor _cursorFor(
    (String, String)? handle,
    int? hit,
    Map<String, Offset> handles,
  ) {
    if (_held != null) return SystemMouseCursors.grabbing;
    if (handle != null) {
      if (handle.$1 == 'turn') return SystemMouseCursors.grab;
      if (handle.$1 == 'scale') {
        final idx = int.tryParse(handle.$2.substring(7)) ?? 0;
        return idx.isEven
            ? SystemMouseCursors.resizeUpLeftDownRight
            : SystemMouseCursors.resizeUpRightDownLeft;
      }
      if (handle.$1 == 'edge') {
        final idx = int.tryParse(handle.$2.substring(5)) ?? 0;
        return idx.isEven
            ? SystemMouseCursors.resizeLeftRight
            : SystemMouseCursors.resizeUpDown;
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
    final handle = _findHandle(handles, local);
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
    WorkspaceController ws,
    ArtScene scene,
    PointerDownEvent e,
    double scale,
  ) {
    if ((e.buttons & kPrimaryButton) == 0 || scale <= 1e-6) return;
    _focus.requestFocus();
    final local = e.localPosition;
    final handles = _selectedHandles(ws, scene, scale);
    final found = _findHandle(handles, local);
    if (found != null && ws.selected != null) {
      final picked = ws.selected!;
      final (by, grip) = found;
      final peers = ws.many.length > 1 && ws.many.contains(picked)
          ? [
              for (final id in ws.many)
                if (id != picked && is2dLayer(ws, id) && !scene.isLocked(id))
                  id,
            ]
          : const <int>[];
      ws.live.hold(picked, peers: peers, onCancel: _clearDrag);
      final comp = local / scale;
      ws.live.update('grip', comp.dx, comp.dy);
      Offset? axis;
      if (by == 'edge') {
        final gAt = handles[grip];
        final across =
            handles['side ${(int.parse(grip.substring(5)) + 2) % 4}'];
        if (gAt != null && across != null && (gAt - across).distance > 1) {
          axis = (gAt - across) / (gAt - across).distance;
        }
      }
      setState(() {
        _edgeAxis = axis;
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
    final peers = ws.many.length > 1 && ws.many.contains(hit)
        ? [
            for (final id in ws.many)
              if (id != hit && is2dLayer(ws, id) && !scene.isLocked(id)) id,
          ]
        : const <int>[];
    ws.live.hold(hit, peers: peers, onCancel: _clearDrag);
    setState(() {
      _edgeAxis = null;
      _held = (from: local, moved: false, by: null, grip: null);
      _cursor = SystemMouseCursors.grabbing;
    });
  }

  void _onPointerMove(
    WorkspaceController ws,
    PointerMoveEvent e,
    double scale,
  ) {
    final h = _held;
    if (h == null || !projectOpen(ws) || scale <= 1e-6) return;
    final local = e.localPosition;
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
      if (keys.isShiftPressed) {
        delta = delta.dx.abs() >= delta.dy.abs()
            ? Offset(delta.dx, 0)
            : Offset(0, delta.dy);
      }
      ws.live.update('place', delta.dx, delta.dy);
    }
    if (!h.moved) {
      setState(
        () => _held = (from: h.from, moved: true, by: h.by, grip: h.grip),
      );
    }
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
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent &&
            e.logicalKey == LogicalKeyboardKey.escape &&
            _held != null) {
          _endDrag(ws, keep: false);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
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
                          return MouseRegion(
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
                              onPointerDown: (e) =>
                                  _onPointerDown(ws, scene, e, scale),
                              onPointerMove: (e) =>
                                  _onPointerMove(ws, e, scale),
                              onPointerUp: (_) => _endDrag(ws, keep: true),
                              onPointerCancel: (_) => _endDrag(ws, keep: false),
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
                                  if (pickedBox != null || hoverBox != null)
                                    IgnorePointer(
                                      child: CustomPaint(
                                        painter: _Camera2dOverlayPainter(
                                          scale: scale,
                                          selected: pickedBox,
                                          hovered: hoverBox,
                                          grip: _held?.grip,
                                        ),
                                      ),
                                    ),
                                ],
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
    ).withHints(const [ActionHint.space('play')]);
  }
}

class _Camera2dOverlayPainter extends CustomPainter {
  const _Camera2dOverlayPainter({
    required this.scale,
    required this.selected,
    required this.hovered,
    required this.grip,
  });

  final double scale;
  final ArtBox? selected;
  final ArtBox? hovered;
  final String? grip;

  Paint _stroke(Color color, double width) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..isAntiAlias = true;

  @override
  void paint(Canvas canvas, Size size) {
    Offset toScreen(Offset p) => p * scale;
    final accent = WindowTokens.accent;
    if (hovered case final b?) {
      final pts = [for (final p in b.corners) toScreen(p)];
      canvas.drawPath(
        Path()..addPolygon(pts, true),
        _stroke(accent.withValues(alpha: 0.45), 1.0),
      );
    }
    if (selected case final b?) {
      final h = selectionHandles(toScreen, b, knob: true);
      final pts = [for (var i = 0; i < 4; i++) h['corner $i']!];
      canvas.drawPath(Path()..addPolygon(pts, true), _stroke(accent, 1.25));
      bool seen(String k) => grip == null || grip == k;
      if (h['turn'] case final knob? when seen('turn')) {
        canvas.drawLine(toScreen(b.top), knob, _stroke(accent, 1.0));
        final r = grip == 'turn' ? 4.8 : 3.6;
        canvas.drawCircle(knob, r, Paint()..color = DarkGrey.g100);
        canvas.drawCircle(knob, r, _stroke(accent, 1.25));
      }
      for (final (i, p) in pts.indexed) {
        final key = 'corner $i';
        if (!seen(key)) continue;
        final sz = grip == key ? StageTokens.handle + 2.0 : StageTokens.handle;
        final rr = RRect.fromRectAndRadius(
          Rect.fromCenter(center: p, width: sz, height: sz),
          const Radius.circular(1.5),
        );
        canvas.drawRRect(
          rr,
          Paint()..color = grip == key ? accent : DarkGrey.g100,
        );
        canvas.drawRRect(rr, _stroke(accent, 1.25));
      }
      for (var i = 0; i < 4; i++) {
        final key = 'side $i';
        if (h[key] case final s? when seen(key)) {
          final edge = i.isEven ? (pts[3] - pts[0]) : (pts[1] - pts[0]);
          final angle = math.atan2(edge.dy, edge.dx);
          final lit = grip == key;
          canvas.save();
          canvas.translate(s.dx, s.dy);
          canvas.rotate(angle);
          final rr = RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset.zero,
              width: lit ? 12.0 : 10.0,
              height: lit ? 4.5 : 3.5,
            ),
            const Radius.circular(2.0),
          );
          canvas.drawRRect(rr, Paint()..color = lit ? accent : DarkGrey.g100);
          canvas.drawRRect(rr, _stroke(accent, 1.15));
          canvas.restore();
        }
      }
    }
  }

  @override
  bool shouldRepaint(_Camera2dOverlayPainter old) =>
      old.scale != scale ||
      old.selected != selected ||
      old.hovered != hovered ||
      old.grip != grip;
}
