// Keyboard shortcut dispatch (Space hold-to-pan release, modifier re-eval, Escape/Enter sub-mode exits)
// and right-click context menu assembly for the stage viewport.
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/services.dart'
    show
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        KeyRepeatEvent,
        KeyUpEvent,
        LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'package:motolii/widgets/overlays/context_menu.dart';
import 'package:motolii/widgets/gestures/ime_guard.dart'
    show isEditableTextFocused;
import 'package:motolii/widgets/overlays/modal_card.dart' show ModalCard;
import 'package:motolii/widgets/primitives/picks.dart' show clickKeys;
import 'package:motolii/widgets/gestures/text_gestures.dart' show textToType;
import 'package:motolii/workspace/commands/layer_menu.dart';
import 'package:motolii/workspace/code/code_field.dart' show CodeField;
import 'package:motolii/workspace/stage/camera_gestures.dart';
import 'package:motolii/workspace/stage/draw_tools.dart';
import 'package:motolii/workspace/stage/stage_drag.dart';
import 'package:motolii/workspace/stage/stage_pointer.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';

import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/window/panel_layout.dart'
    show StageViewKey;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection, clickLayer;

import 'dart:async' show Timer;

/// Handles stage-scoped hardware key events: live modifier re-evaluation during drags,
/// Space hold-to-pan release, Escape cancel cascade, and Enter sub-mode commits.
/// Space KeyDown is owned solely by `KeymapShortcuts` (`play.continue`) so no two handlers race.
bool handleStageKeyEvent(
  KeyEvent e, {
  required WorkspaceController ws,
  required StageDrag drag,
  required DrawTools draw,
  required CameraGestures camera,
  required StagePointer pointer,
  required StageViewport? shown,
  required String? toolMake,
  required bool spaceHeld,
  required bool spaceDragged,
  required int? editingPath,
  required int? cropping,
  required VoidCallback onRebuild,
  required void Function({bool? held, bool? panning, bool? dragged}) onSpace,
  required VoidCallback onClearEditingPath,
  required VoidCallback onClearCropping,
}) {
  final key = e.logicalKey;
  // Re-evaluate active drag immediately when Shift/Alt/Cmd changes without waiting for pointer motion.
  if (drag.held != null &&
      pointer.last != null &&
      shown != null &&
      (e is KeyDownEvent || e is KeyUpEvent) &&
      (key == LogicalKeyboardKey.shiftLeft ||
          key == LogicalKeyboardKey.shiftRight ||
          key == LogicalKeyboardKey.altLeft ||
          key == LogicalKeyboardKey.altRight ||
          key == LogicalKeyboardKey.metaLeft ||
          key == LogicalKeyboardKey.metaRight ||
          key == LogicalKeyboardKey.controlLeft ||
          key == LogicalKeyboardKey.controlRight)) {
    pointer.update(shown, pointer.last!);
  }
  if (((toolMake == 'pen' && draw.penLast != null) || draw.drawFrom != null) &&
      (key == LogicalKeyboardKey.shiftLeft ||
          key == LogicalKeyboardKey.shiftRight)) {
    onRebuild();
  }
  if (key == LogicalKeyboardKey.space) {
    if (spaceHeld && e is KeyUpEvent) {
      final panned = spaceDragged;
      onSpace(held: false, panning: false, dragged: false);
      if (!panned &&
          drag.held == null &&
          draw.drawFrom == null &&
          draw.brush == null &&
          draw.lasso == null) {
        ws.playing = true;
      }
      return true;
    }
    if (spaceHeld && e is KeyRepeatEvent) return true;
  }
  if (e is! KeyDownEvent) return false;
  // Yield to open modal dialogs, text fields, and code editors.
  if (ModalCard.isAnyOpen) return false;
  final focusContext = primaryFocus?.context;
  if (isEditableTextFocused() ||
      focusContext?.findAncestorWidgetOfExactType<CodeField>() != null) {
    return false;
  }
  // Escape cancels a drag or a drawing in progress (GESTURES key.4).
  if (key == LogicalKeyboardKey.escape) {
    if (draw.drawFrom != null ||
        draw.brush != null ||
        draw.lasso != null ||
        drag.isPullingGuide ||
        drag.held != null) {
      pointer.cancel();
      return true;
    }
    if (toolMake == 'pen' && draw.penLast != null) {
      draw.endPenPath();
      ws.setView(StageViewKey.tool, 0);
      onRebuild();
      return true;
    }
    if (ws.viewOf(StageViewKey.pickTarget, false)) {
      ws.setView(StageViewKey.pickTarget, false);
      return true;
    }
    if (toolMake != null) {
      ws.setView(StageViewKey.tool, 0);
      onRebuild();
      return true;
    }
    if (editingPath != null) {
      onClearEditingPath();
      return true;
    }
    if (cropping != null) {
      onClearCropping();
      return true;
    }
    return false;
  }
  // Edit View quick focus (`F`): re-centers working camera on selection or active camera.
  if (key == LogicalKeyboardKey.keyF &&
      ws.freeEye &&
      !HardwareKeyboard.instance.isMetaPressed &&
      !HardwareKeyboard.instance.isControlPressed &&
      !HardwareKeyboard.instance.isAltPressed) {
    cameraFocusEditView(ws);
    return true;
  }
  if (key == LogicalKeyboardKey.enter &&
      toolMake == 'pen' &&
      draw.penLast != null) {
    draw.endPenPath();
    ws.setView(StageViewKey.tool, 0);
    onRebuild();
    return true;
  }
  if (key == LogicalKeyboardKey.enter && editingPath != null) {
    onClearEditingPath();
    return true;
  }
  if (cropping == null || key != LogicalKeyboardKey.enter) {
    return false;
  }
  onClearCropping();
  return true;
}

/// Shows the stage's right-click context menu (overlapping layer picker, Path Edit toggle,
/// and layer or empty-stage commands).
void showStageContextMenu({
  required BuildContext context,
  required ContextMenuState? menu,
  required WorkspaceController ws,
  required Offset localPosition,
  required List<int> hits,
  required bool Function(int id) hasEditablePath,
  required int? editingPath,
  required void Function(int? nextEditingPath) onTogglePathEdit,
}) {
  final id = hits.firstOrNull;
  final l = ws.layers.where((l) => l.id == id).firstOrNull;
  final canEditPath = l != null && hasEditablePath(l.id);
  final isEditingThis = l != null && editingPath == l.id;
  final overlapItems = <ContextMenuItem>[
    if (hits.length > 1) ...[
      for (final hid in hits)
        if (ws.layers.where((x) => x.id == hid).firstOrNull case final hl?)
          ContextMenuItem(
            'Select: ${hl.name}',
            () => applyLayerSelection(ws, [hl.id], lead: hl.id),
            keys: ws.selected == hl.id ? '●' : '',
          ),
      const ContextMenuItem.rule(),
    ],
  ];
  menu?.show(
    localPosition,
    l != null
        ? [
            ...overlapItems,
            if (canEditPath) ...[
              ContextMenuItem(
                isEditingThis ? 'Done Editing Path' : 'Edit Path',
                () {
                  ws.select(l.id);
                  onTogglePathEdit(isEditingThis ? null : l.id);
                },
              ),
              const ContextMenuItem.rule(),
            ],
            ...layerContextMenu(context, ws, l),
          ]
        : emptyContextMenu(context, ws),
  );
}

/// Tracks double-tap detection and routes primary taps on the stage canvas
/// (target picking, drawing tools, camera lock-on, Alt+click overlap cycling,
/// multi-select, and double-click text/path/crop sub-modes).
class StageTapDispatcher {
  int? _tapped;
  Offset? _tappedAt;
  Timer? _tapWait;

  void dispose() {
    _tapWait?.cancel();
    _tapWait = null;
  }

  void handleTap({
    required WorkspaceController ws,
    required ArtScene scene,
    required StageViewport view,
    required Offset localPosition,
    required String? toolMake,
    required bool pickingTarget,
    required int? activeCam,
    required bool selectedIsCamera,
    required DrawTools draw,
    required CameraGestures camera,
    required List<int> Function(StageViewport v, Offset local) hitsLocal,
    required bool Function(int? id) hasEditablePath,
    required bool Function(int? id) croppable,
    required int? cropping,
    required int? editingPath,
    required VoidCallback? onPoke,
    required void Function(int? crop, int? editingPath) onSubModeChanged,
  }) {
    onPoke?.call();
    if (pickingTarget) {
      final hit = hitsLocal(view, localPosition).firstOrNull;
      ws.setView(StageViewKey.pickTarget, false);
      if (hit != null && hit != activeCam) {
        camera.tapLayer(hit, pickTarget: true);
      }
      return;
    }
    if (toolMake == 'pen') {
      return draw.pen(
        view,
        localPosition,
        localPosition,
      ); // A click makes a corner point.
    }
    if (toolMake == 'brush') {
      return; // A stroke is drawn, not clicked.
    }
    if (toolMake == 'camera') {
      if (projectOpen(ws) && !ws.hasCamera) {
        ensureCameraLayer(ws, keepTool: true);
        return;
      }
      if (ws.freeEye) {
        // In Edit View, clicking a Boxcam frame selects that camera; clicking
        // scene layers never triggers accidental framing or target locking.
        for (final id in scene.gizmos.keys) {
          final g = [
            for (final p in scene.gizmo(id))
              p == null ? null : view.toScreen(p),
          ];
          if (g.length < 5) continue;
          final frame = [g[0], g[1], g[2], g[3]].nonNulls.toList();
          if (frame.length == 4 &&
              (Path()..addPolygon(frame, true)).contains(localPosition)) {
            applyLayerSelection(ws, [id], lead: id);
            return;
          }
        }
        return;
      }
      camera.tapLayer(hitsLocal(view, localPosition).firstOrNull);
      return;
    }
    if (toolMake != null) {
      return draw.drawAt(
        view,
        localPosition,
      ); // A click creates one layer there.
    }
    final hits = hitsLocal(view, localPosition);
    final alt = HardwareKeyboard.instance.isAltPressed;
    final hit = switch (hits) {
      _ when hits.isEmpty => null,
      // Alt+click cycles through overlapping layers under the pointer.
      _ when alt && hits.length > 1 =>
        hits[(hits.indexOf(ws.selected ?? -1) + 1) % hits.length],
      _ => hits.first,
    };
    final keys = clickKeys();
    if (keys.add || keys.span) {
      return hit == null ? null : clickLayer(ws, hit);
    }
    final twice =
        hit != null &&
        hit == _tapped &&
        _tappedAt != null &&
        (localPosition - _tappedAt!).distance <= 8.0;
    _tapWait?.cancel();
    _tapped = twice ? null : hit;
    _tappedAt = twice ? null : localPosition;
    if (!twice) {
      _tapWait = Timer(kDoubleTapTimeout, () {
        _tapped = null;
        _tappedAt = null;
      });
    }
    applyLayerSelection(ws, [?hit], lead: hit);
    if (twice && scene.layer(hit)?.kind == LayerKind.text) {
      textToType = true;
      ws.front('Inspector');
      ws.reread();
      if (cropping != null || editingPath != null) {
        onSubModeChanged(null, null);
      }
      return;
    }
    final nextPath = twice && hasEditablePath(hit) ? hit : null;
    final crop = twice && nextPath == null && croppable(hit) ? hit : null;
    if (crop != cropping || nextPath != editingPath) {
      onSubModeChanged(crop, nextPath);
    }
  }
}
