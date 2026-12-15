// Stage viewport overlays, cursor math, mode pill, canvas stack, and HUD/navigator chrome.
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/widgets/overlays/action_hints.dart'
    show ActionHint, ActionHintWidgetExt;
import 'package:motolii/widgets/primitives/controls.dart' show Pressable;
import 'package:motolii/workspace/stage/draw_tools.dart';
import 'package:motolii/workspace/stage/hud.dart';
import 'package:motolii/workspace/stage/pick_marks.dart';
import 'package:motolii/workspace/stage/ruler_painter.dart';
import 'package:motolii/workspace/stage/stage_drag.dart';
import 'package:motolii/workspace/stage/stage_navigator.dart';
import 'package:motolii/workspace/stage/stage_previews.dart';
import 'package:motolii/workspace/stage/stage_tokens.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/stage/view_painter.dart';

import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/stage/stage_service.dart'
    show stagePathHandles, stagePathPoints;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/storage/media/picture_files.dart' show imageFile;

/// Maps a handle axis vector [dir] to the nearest 45-degree directional resize cursor.
MouseCursor directionalResizeCursor(Offset dir) {
  if (dir.distance < 1e-3) return SystemMouseCursors.resizeUpLeftDownRight;
  var deg = (math.atan2(dir.dy, dir.dx) * 180 / math.pi) % 180;
  if (deg < 0) deg += 180;
  if (deg < 22.5 || deg >= 157.5) return SystemMouseCursors.resizeLeftRight;
  if (deg < 67.5) return SystemMouseCursors.resizeUpLeftDownRight;
  if (deg < 112.5) return SystemMouseCursors.resizeUpDown;
  return SystemMouseCursors.resizeUpRightDownLeft;
}

/// Computes the screen-space resize axis for handle [key] from the rotated selection corners.
Offset? handleCursorAxis(String key, Map<String, Offset> handles) {
  final c0 = handles['corner 0'],
      c1 = handles['corner 1'],
      c3 = handles['corner 3'];
  if (c0 == null || c1 == null || c3 == null) return null;
  final rawX = c1 - c0, rawY = c3 - c0;
  if (rawX.distance < 1e-3 || rawY.distance < 1e-3) return null;
  final x = rawX / rawX.distance;
  final y = rawY / rawY.distance;
  return switch (key) {
    'side 0' || 'side 2' => x,
    'side 1' || 'side 3' => y,
    'corner 0' || 'corner 2' => x + y,
    'corner 1' || 'corner 3' => x - y,
    _ => null,
  };
}

/// Cursor shown while actively dragging a stage handle or layer.
MouseCursor stageDragCursor(
  String? heldBy,
  String? heldGrip,
  Map<String, Offset> handles,
) {
  if (heldBy == null) return SystemMouseCursors.grabbing;
  if (heldGrip != null) {
    if (handleCursorAxis(heldGrip, handles) case final axis?) {
      return directionalResizeCursor(axis);
    }
  }
  return switch (heldBy) {
    'scale' => SystemMouseCursors.resizeUpLeftDownRight,
    'edge' => SystemMouseCursors.resizeLeftRight,
    _ when heldBy.startsWith('crop ') => SystemMouseCursors.resizeLeftRight,
    _ => SystemMouseCursors.grabbing,
  };
}

/// Cursor shown while hovering in Select mode over selection/crop handles or layers.
MouseCursor stageSelectHoverCursor(
  StageDrag drag,
  StageViewport v,
  Offset local,
  Map<String, Offset> handles, {
  int? hovered,
}) {
  if (drag.held != null) {
    return stageDragCursor(drag.held?.by, drag.heldGrip, handles);
  }
  if (drag.findHandle(v, local) case (final by, final grip)) {
    if (by == 'turn' ||
        by == 'pivot' ||
        by == 'point' ||
        by == 'trail_handle' ||
        by == 'trail_bend') {
      return SystemMouseCursors.grab;
    }
    final key = grip ?? by;
    if (handleCursorAxis(key, handles) case final axis?) {
      return directionalResizeCursor(axis);
    }
    if (key == 'crop 0' || key == 'crop 2') {
      return SystemMouseCursors.resizeLeftRight;
    }
    if (key == 'crop 1' || key == 'crop 3') {
      return SystemMouseCursors.resizeUpDown;
    }
    if (key.startsWith('crop c')) {
      return SystemMouseCursors.resizeUpLeftDownRight;
    }
  }
  return hovered != null ? SystemMouseCursors.move : MouseCursor.defer;
}

/// Resolves the stage mouse cursor from active pan state, tool, camera mode, drag, and hover.
MouseCursor resolveStageCursor({
  required bool midPanning,
  required bool spacePanning,
  required bool spaceHeld,
  required bool pickingTarget,
  required String? make,
  required bool inCamView,
  required int? activeCam,
  required int? liveHover,
  required bool quiet,
  required Offset? hoverLocal,
  required MouseCursor hoverCursor,
  required StageDrag drag,
  required Map<String, Offset> handles,
}) {
  if (midPanning || spacePanning) return SystemMouseCursors.grabbing;
  if (spaceHeld) return SystemMouseCursors.grab;
  if (pickingTarget) {
    return liveHover != null && liveHover != activeCam
        ? SystemMouseCursors.click
        : SystemMouseCursors.precise;
  }
  if (make == 'camera') {
    if (drag.held != null) return SystemMouseCursors.grabbing;
    return inCamView && liveHover != null && liveHover != activeCam
        ? SystemMouseCursors.click
        : SystemMouseCursors.grab;
  }
  if (make == 'text') return SystemMouseCursors.text;
  if (make != null) return SystemMouseCursors.precise;
  if (drag.held != null) {
    return stageDragCursor(drag.held?.by, drag.heldGrip, handles);
  }
  return hoverLocal != null && !quiet ? hoverCursor : MouseCursor.defer;
}

/// Top-center pill displayed while Path Edit or Crop sub-mode is active.
class StageModePill extends StatelessWidget {
  const StageModePill({
    super.key,
    required this.rulerHeight,
    required this.label,
    required this.onDone,
  });

  final double rulerHeight;
  final String label;
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: Padding(
      padding: EdgeInsets.only(top: rulerHeight + Shape.s(8)),
      child: Pressable(
        key: const ValueKey('ws-stage-mode-pill'),
        onTap: onDone,
        builder: (_, hot) => Container(
          padding: EdgeInsets.symmetric(
            horizontal: Shape.s(10),
            vertical: Shape.s(4),
          ),
          decoration: BoxDecoration(
            color: hot ? WindowTokens.raised : WindowTokens.card,
            borderRadius: Shape.round(WindowTokens.radius * 3),
            border: Border.all(
              color: hot ? WindowTokens.accentInk : WindowTokens.line,
            ),
          ),
          child: Text(
            label,
            style: TextStyles.micro(WindowTokens.accentInk).bold,
          ),
        ),
      ).withHints(const [ActionHint.lmb('done'), ActionHint.esc('done')]),
    ),
  );
}

/// Renders the layered stage canvas: surround, GPU texture/desk, snapshot, path points,
/// draw/drag previews, selection chrome, rulers, pick marks, mode pill, and live brush stroke.
class StageCanvasStack extends StatelessWidget {
  const StageCanvasStack({
    super.key,
    required this.ws,
    required this.view,
    required this.scene,
    required this.painterOf,
    required this.texture,
    required this.deskTextureId,
    required this.snapshot,
    required this.selected,
    required this.quiet,
    required this.editingPath,
    required this.editingThisPath,
    required this.croppingSelected,
    required this.rulers,
    required this.rulerHeight,
    required this.cursor,
    required this.draw,
    required this.drag,
    required this.pointerLast,
    required this.hoverLocal,
    required this.make,
    required this.fromCentre,
    required this.onExitPathEdit,
    required this.onExitCrop,
    this.editingGlyphs = false,
    this.glyphScopeLabel,
    this.onExitGlyphEdit,
  });

  final WorkspaceController ws;
  final StageViewport view;
  final ArtScene scene;
  final ViewPainter Function(ViewPart part, {bool hasDesk}) painterOf;
  final int? texture;
  final int? deskTextureId;
  final String? snapshot;
  final int? selected;
  final bool quiet;
  final bool editingPath;
  final bool editingThisPath;
  final bool croppingSelected;
  final bool rulers;
  final double rulerHeight;
  final ValueNotifier<Offset?> cursor;
  final DrawTools draw;
  final StageDrag drag;
  final Offset? pointerLast;
  final Offset? hoverLocal;
  final String? make;
  final bool fromCentre;
  final VoidCallback onExitPathEdit;
  final VoidCallback onExitCrop;
  final bool editingGlyphs;
  final String? glyphScopeLabel;
  final VoidCallback? onExitGlyphEdit;

  @override
  Widget build(BuildContext context) {
    final hasDesk = deskTextureId != null && texture != null;
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(
          child: CustomPaint(
            painter: painterOf(
              texture == null ? ViewPart.all : ViewPart.under,
              hasDesk: hasDesk,
            ),
          ),
        ),
        if (deskTextureId case final deskId? when texture != null) ...[
          Positioned.fromRect(
            rect: view.area,
            child: IgnorePointer(
              child: Texture(
                textureId: deskId,
                filterQuality: FilterQuality.medium,
              ),
            ),
          ),
          Positioned.fromRect(
            rect: view.compositionRect,
            child: const IgnorePointer(
              child: SizedBox(key: ValueKey('ws-stage-comp')),
            ),
          ),
        ] else
          Positioned.fromRect(
            rect: view.compositionRect,
            child: IgnorePointer(
              child: texture == null
                  ? const SizedBox(key: ValueKey('ws-stage-comp'))
                  : ClipRect(
                      key: const ValueKey('ws-stage-comp'),
                      child: Texture(
                        textureId: texture!,
                        filterQuality: FilterQuality.medium,
                      ),
                    ),
            ),
          ),
        if (snapshot case final shot?)
          Positioned.fromRect(
            rect: view.compositionRect,
            child: IgnorePointer(
              child: Image(
                image: imageFile(shot),
                key: const ValueKey('ws-stage-snapshot'),
                fit: BoxFit.fill,
                gaplessPlayback: true,
              ),
            ),
          ),
        // Path points & handles are drawn by Skia Graphite when `hasDesk` is true;
        // Flutter PointsPainter is kept only as the no-engine fallback.
        if (!hasDesk &&
            !quiet &&
            editingPath &&
            selected != null &&
            projectOpen(ws))
          IgnorePointer(
            child: CustomPaint(
              size: Size.infinite,
              painter: PointsPainter(
                [
                  for (final p in stagePathPoints(ws, selected!))
                    view.toScreen(p),
                ],
                [
                  for (final (h, o) in stagePathHandles(ws, selected!))
                    (view.toScreen(h), view.toScreen(o)),
                ],
              ),
            ),
          ),
        ?stageDrawPreview(
          draw: draw,
          view: view,
          last: pointerLast,
          hover: hoverLocal,
          make: make,
          fromCentre: fromCentre,
        ),
        ?stageHeldSays(drag: drag, last: pointerLast),
        if (texture != null)
          IgnorePointer(
            child: CustomPaint(
              painter: painterOf(ViewPart.over, hasDesk: hasDesk),
            ),
          ),
        if (rulers)
          IgnorePointer(
            child: CustomPaint(painter: RulerPainter(view, cursor, scene)),
          ),
        // Multi-selection outlines & marquee lasso are drawn by Skia Graphite when `hasDesk` is true.
        if (!hasDesk && !quiet)
          PickMarks(
            scene: scene,
            v: view,
            lasso: draw.lasso,
            skipPrimary: !editingThisPath,
          ),
        if (!quiet && editingThisPath)
          StageModePill(
            rulerHeight: rulerHeight,
            label: 'Editing Path',
            onDone: onExitPathEdit,
          )
        else if (!quiet && croppingSelected)
          StageModePill(
            rulerHeight: rulerHeight,
            label: 'Cropping',
            onDone: onExitCrop,
          )
        else if (!quiet && editingGlyphs && onExitGlyphEdit != null)
          StageModePill(
            rulerHeight: rulerHeight,
            label: glyphScopeLabel == null
                ? 'Transform Letters'
                : 'Transform Letters ($glyphScopeLabel)',
            onDone: onExitGlyphEdit!,
          ),
        if (draw.brush case final way?)
          IgnorePointer(child: CustomPaint(painter: BrushWay(way))),
      ],
    );
  }
}

/// Positioned bottom-left zoom/cursor HUD and optional bottom-right navigator minimap.
List<Widget> stageChromeOverlays({
  required StageViewport view,
  required BoxConstraints box,
  required double rulerHeight,
  required ValueNotifier<Offset?> cursor,
  required bool showNavigator,
  required int? texture,
  required ValueChanged<Offset> onPanTo,
}) => [
  // Placed outside SinglePointerSurface so StageNavigator drags and Hud clicks are never stolen by the canvas.
  Positioned(
    left: rulerHeight + StageTokens.pad,
    bottom: StageTokens.pad,
    child: Listener(
      behavior: HitTestBehavior.opaque,
      child: Hud(scale: view.scale, cursor: cursor),
    ),
  ),
  if (showNavigator && box.maxWidth > 360 && box.maxHeight > 220)
    Positioned(
      right: StageTokens.pad,
      bottom: StageTokens.pad,
      child: StageNavigator(view: view, texture: texture, onPanTo: onPanTo),
    ),
];

/// Context-sensitive ActionHint bar items for the active Stage tool / sub-mode.
List<ActionHint> stageActionHints({
  required WorkspaceController ws,
  required String? toolMake,
  required int cameraDrag,
  required bool snap,
  required bool editingPath,
  required bool cropping,
  required bool editingGlyphs,
  required bool pickingTarget,
}) {
  if (pickingTarget) {
    return const [ActionHint.lmb('select'), ActionHint.esc('cancel')];
  }
  if (editingGlyphs) {
    return const [
      ActionHint.drag('move'),
      ActionHint.shift('constrain'),
      ActionHint.alt('skew'),
      ActionHint.enter('done'),
      ActionHint.esc('done'),
    ];
  }
  if (cropping) {
    return const [
      ActionHint.drag('trim'),
      ActionHint.enter('done'),
      ActionHint.esc('done'),
    ];
  }
  if (toolMake == 'pen') {
    return const [
      ActionHint.lmb('add'),
      ActionHint.drag('draw'),
      ActionHint.shift('snap'),
      ActionHint.enter('done'),
      ActionHint.esc('selecttool'),
    ];
  }
  if (editingPath) {
    return const [
      ActionHint.drag('movepoint'),
      ActionHint.shift('snap'),
      ActionHint.enter('done'),
      ActionHint.esc('done'),
    ];
  }
  if (toolMake == 'camera') {
    if (ws.freeEye) {
      return const [
        ActionHint.drag('orbit'),
        ActionHint.shift('pan'),
        ActionHint.scroll('dolly'),
        ActionHint.esc('selecttool'),
      ];
    }
    if (!ws.hasCamera) {
      return const [ActionHint.lmb('create'), ActionHint.esc('selecttool')];
    }
    final orbitFirst = cameraDrag == 1;
    return [
      ActionHint.drag(orbitFirst ? 'orbit' : 'pan'),
      ActionHint.shift(orbitFirst ? 'pan' : 'orbit'),
      const ActionHint.lmb('focus'),
      const ActionHint.scroll('dolly'),
      const ActionHint.esc('selecttool'),
    ];
  }
  return switch (toolMake) {
    'rect' || 'circle' => const [
      ActionHint.drag('draw'),
      ActionHint.shift('constrain'),
      ActionHint.esc('selecttool'),
    ],
    'brush' => const [
      ActionHint.drag('paint'),
      ActionHint.shift('constrain'),
      ActionHint.esc('selecttool'),
    ],
    'text' => const [ActionHint.lmb('place'), ActionHint.esc('selecttool')],
    _ => [
      const ActionHint.lmb('select'),
      const ActionHint.drag('move'),
      ActionHint.cmd(snap ? 'nosnap' : 'snap'),
      const ActionHint.dblClick('edit'),
      const ActionHint.space('pan'),
      const ActionHint.scroll('zoom'),
      const ActionHint.rmb('menu'),
    ],
  };
}

/// Formats the key=value overlay spec sent to the GPU StageDesk compositor.
String buildStageDeskOverlaySpec({
  required WorkspaceController ws,
  required StageViewport v,
  required bool grid,
  required bool safe,
  required bool pivots,
  required bool quiet,
  required bool editingPath,
  required bool camActive,
  required bool inCamView,
  required bool pickingTarget,
  required String? toolMake,
  required int? parent,
  required int? lockedTarget,
  required int? hover,
  required List<double> crop,
  required List<Offset>? lasso,
  required String? heldGrip,
  required (double?, double?) snapMet,
}) {
  final parts = <String>[];
  if (grid) parts.add('grid=1');
  if (safe) parts.add('safe=1');
  if (pivots) parts.add('pivots=1');
  if (camActive) parts.add('cammode=1');
  if (!quiet && editingPath) parts.add('edit=1');
  if (!quiet) {
    if (parent != null) parts.add('parent=$parent');
    if (lockedTarget != null) parts.add('lock=$lockedTarget');
    final showCamHover =
        camActive && ((toolMake == 'camera' && inCamView) || pickingTarget);
    if (showCamHover && hover != null && hover != lockedTarget) {
      parts.add('camhover=$hover');
    }
    if (ws.many.length > 1) parts.add('many=${ws.many.join(',')}');
    if (crop.length == 4) {
      parts.add('crop=${crop.map((x) => x.toStringAsFixed(4)).join(',')}');
    }
    if (lasso != null && lasso.length > 1) {
      final a = v.toComposition(lasso.first), b = v.toComposition(lasso.last);
      parts.add(
        'lasso=${a.dx.toStringAsFixed(2)},${a.dy.toStringAsFixed(2)},'
        '${b.dx.toStringAsFixed(2)},${b.dy.toStringAsFixed(2)}',
      );
    }
    if (heldGrip != null) parts.add('grip=${heldGrip.replaceAll(' ', '_')}');
  }
  if (snapMet.$1 case final sx?) parts.add('snapx=${sx.toStringAsFixed(2)}');
  if (snapMet.$2 case final sy?) parts.add('snapy=${sy.toStringAsFixed(2)}');
  return parts.join(' ');
}
