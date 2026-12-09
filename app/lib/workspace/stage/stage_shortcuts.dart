// Keyboard shortcut dispatch (Space pan/pause, modifier re-eval, Escape/Enter sub-mode exits)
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

import 'package:motolii/widgets/context_menu.dart';
import 'package:motolii/widgets/ime_guard.dart' show isEditableTextFocused;
import 'package:motolii/widgets/modal_card.dart' show ModalCard;
import 'package:motolii/widgets/picks.dart' show clickKeys;
import 'package:motolii/widgets/text_gestures.dart' show textToType;
import 'package:motolii/workspace/commands/layer_menu.dart';
import 'package:motolii/workspace/shelf/code_field.dart' show CodeField;
import 'package:motolii/workspace/stage/camera_gestures.dart';
import 'package:motolii/workspace/stage/draw_tools.dart';
import 'package:motolii/workspace/stage/stage_drag.dart';
import 'package:motolii/workspace/stage/stage_pointer.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';
import 'package:motolii/workspace/state/document/document_reads.dart'
    show isConnected;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection, clickLayer;

import 'dart:async' show Timer, scheduleMicrotask;

/// Coordinates Space between global `play.continue` (KeymapShortcuts) and StageView's
/// hold-to-pan so a single Space press never toggles `ws.playing` twice across KeyDown + KeyUp.
abstract final class StageSpaceGate {
  static bool stageHovering = false;
  static bool _handledThisDispatch = false;

  /// Marks the current synchronous KeyDown dispatch as already handled by `play.continue`.
  static void markShortcutHandled() {
    _handledThisDispatch = true;
    scheduleMicrotask(() => _handledThisDispatch = false);
  }

  static bool consumeShortcutHandled() {
    if (!_handledThisDispatch) return false;
    _handledThisDispatch = false;
    return true;
  }
}

/// Handles stage-scoped hardware key events: live modifier re-evaluation during drags,
/// Space hold-to-pan / pause-anywhere, Escape cancel cascade, and Enter sub-mode commits.
bool handleStageKeyEvent(
  KeyEvent e, {
  required WorkspaceController ws,
  required StageDrag drag,
  required DrawTools draw,
  required CameraGestures camera,
  required StagePointer pointer,
  required StageViewport? shown,
  required String? toolMake,
  required Offset? hoverLocal,
  required bool spaceHeld,
  required bool spacePanning,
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
    final busy =
        drag.held != null ||
        draw.drawFrom != null ||
        draw.brush != null ||
        draw.lasso != null;
    // Swallow Space mid-drag/stroke so it never falls through to global play/pause.
    if (busy) return true;
    if (e is KeyDownEvent && StageSpaceGate.consumeShortcutHandled()) {
      if (spaceHeld || spacePanning || spaceDragged) {
        onSpace(held: false, panning: false, dragged: false);
      }
      return true;
    }
    final k = HardwareKeyboard.instance;
    final plainSpaceAllowed =
        !ModalCard.isAnyOpen &&
        !isEditableTextFocused() &&
        primaryFocus?.context?.findAncestorWidgetOfExactType<CodeField>() ==
            null &&
        !k.isAltPressed &&
        !k.isMetaPressed &&
        !k.isControlPressed &&
        !k.isShiftPressed;
    if (plainSpaceAllowed && (e is KeyRepeatEvent || e is KeyUpEvent)) {
      return true;
    }
    if (e is KeyDownEvent && plainSpaceAllowed) {
      // Authoritative plain Space play/pause so focused NakedButton/Disclosure controls
      // or unfocused panes never swallow Space before KeymapShortcuts.
      if (ws.playing) {
        ws.playing = false;
        if (spaceHeld || spacePanning || spaceDragged) {
          onSpace(held: false, panning: false, dragged: false);
        }
        return true;
      }
      if (hoverLocal != null) {
        onSpace(held: true, dragged: false);
        return true;
      }
      ws.playing = true;
      return true;
    }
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
      ws.setView('stage.tool', 0);
      onRebuild();
      return true;
    }
    if (ws.viewOf('stage.pickTarget', false)) {
      ws.setView('stage.pickTarget', false);
      return true;
    }
    if (toolMake == 'camera' && camera.releaseIfLocked()) {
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
  if (key == LogicalKeyboardKey.enter &&
      toolMake == 'pen' &&
      draw.penLast != null) {
    draw.endPenPath();
    ws.setView('stage.tool', 0);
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
      ws.setView('stage.pickTarget', false);
      if (hit != null && hit != activeCam) {
        camera.tapLayer(hit);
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
      if (isConnected(ws) && !ws.hasCamera) {
        ensureCameraLayer(ws, keepTool: true);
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
      _ when alt && !selectedIsCamera && hits.length > 1 =>
        hits[(hits.indexOf(ws.selected ?? -1) + 1) % hits.length],
      _ => hits.first,
    };
    if (selectedIsCamera && alt && hit != null && hit != activeCam) {
      camera.tapLayer(hit);
      return;
    }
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
