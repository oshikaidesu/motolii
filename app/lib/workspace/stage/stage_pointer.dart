// Who owns the pointer while it is down on the stage. A drag belongs to one of five: the brush, the lasso, a drawing tool, a guide being
// pulled out of a ruler, or the layer, handle or camera gizmo that was under it. The owner is chosen once, in this order, and start,
// update, end and cancel each go to it; StageView only hands the pointer events over.
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/widgets.dart';

import 'package:motolii/widgets/gestures/gestures.dart' show Gestures;
import 'package:motolii/widgets/primitives/picks.dart' show clickKeys;
import 'package:motolii/workspace/stage/camera_gestures.dart';
import 'package:motolii/workspace/stage/draw_tools.dart';
import 'package:motolii/workspace/stage/stage_drag.dart';
import 'package:motolii/workspace/stage/stage_glyph_edit.dart';
import 'package:motolii/workspace/stage/stage_tool.dart';
import 'package:motolii/workspace/stage/stage_viewport.dart';

import 'package:motolii/workspace/state/window/panel_layout.dart'
    show StageViewKey;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show applyLayerSelection;

class StagePointer {
  StagePointer({
    required this.drag,
    required this.camera,
    required this.draw,
    required this.tool,
    required this.ws,
    required this.hit,
    required this.cursor,
    this.glyphs,
    this.glyphLayer,
  });

  final StageDrag drag;
  final CameraGestures camera;
  final DrawTools draw;
  final StageGlyphController? glyphs;
  final int? Function()? glyphLayer;

  /// The active tool and the workspace, read when a drag starts.
  final StageTool Function() tool;
  final WorkspaceController Function() ws;

  /// The layer under a point of the view, or null.
  final int? Function(StageViewport v, Offset local) hit;

  /// The pointer in composition px, which the HUD and the rulers read.
  final ValueNotifier<Offset?> cursor;

  /// The last position the drag was carried to, for the owners that need where it ended.
  Offset? last;

  // Unified single-pointer sequence state (eliminates Tap-vs-Pan arena races on the stage).
  int? _activePointer;
  Offset? _downPos;
  bool _dragging = false;
  // Prevents a single click on a handle/guide from deselecting the layer on release.
  bool _downOnHandle = false;
  // Prevents newly appearing handles from hijacking a drag on a layer that was just selected on pointerDown.
  bool _justSelected = false;

  bool get hasActivePointer => _activePointer != null;
  bool owns(int pointer) => _activePointer == pointer;

  void _clearPointer() {
    _activePointer = null;
    _downPos = null;
    _dragging = false;
    _downOnHandle = false;
    _justSelected = false;
  }

  /// Unified pointer down: latches press position and selects a newly hit layer immediately.
  void pointerDown(int pointer, StageViewport v, Offset local) {
    if (_activePointer != null) return;
    _activePointer = pointer;
    _downPos = local;
    _dragging = false;
    _downOnHandle = false;
    _justSelected = false;
    final w = ws();
    if (tool().make != null ||
        !projectOpen(w) ||
        w.viewOf(StageViewKey.pickTarget, false)) {
      return;
    }
    final keys = clickKeys();
    if (keys.add || keys.span || HardwareKeyboard.instance.isAltPressed) return;
    if (glyphLayer?.call() case final gl? when glyphs != null) {
      if (glyphs!.findHit(v, gl, local) case (final by, _)) {
        // Allow plain clicks on glyphs (`pick_move:`) to fall through to onTap.
        _downOnHandle = !by.startsWith('pick_move:');
        return;
      }
    }
    if (drag.findHandle(v, local) case (final by, _)) {
      // Trail handles/segments need taps/double-clicks for straighten & seek.
      _downOnHandle = by != 'trail_handle' && by != 'trail_bend';
      return;
    }
    if (drag.hasHandleOrGuideAt(v, local)) {
      _downOnHandle = true;
      return;
    }
    final id = hit(v, local);
    if (id != null && id != w.selected && !w.many.contains(id)) {
      applyLayerSelection(w, [id], lead: id);
      _justSelected = true;
    }
  }

  /// Unified pointer move: arms a stage drag once past [Gestures.dragSlop] from the latched press position.
  void pointerMove(int pointer, StageViewport v, Offset local) {
    if (pointer != _activePointer) return;
    if (!_dragging) {
      final origin = _downPos!;
      if ((local - origin).distance < Gestures.dragSlop) return;
      _dragging = true;
      start(v, origin);
    }
    update(v, local);
  }

  /// Unified pointer up: commits drag or runs [onTap] at the latched press position.
  void pointerUp(
    int pointer,
    StageViewport v,
    Offset local, {
    required void Function(Offset localPosition) onTap,
  }) {
    if (pointer != _activePointer) return;
    final wasDragging = _dragging;
    final wasHandle = _downOnHandle;
    final downPos = _downPos ?? local;
    _clearPointer();
    if (wasDragging) {
      end(v);
    } else if (!wasHandle) {
      onTap(downPos);
    }
  }

  /// Unified pointer cancel: aborts an active drag cleanly.
  void pointerCancel(int pointer) {
    if (pointer != _activePointer) return;
    final wasDragging = _dragging;
    _clearPointer();
    if (wasDragging) cancel();
  }

  /// Decides what a drag starting at [local] grabs, in order: the active tool's action, a handle of the selected layer,
  /// a camera gizmo, a guide, a layer, and otherwise a lasso.
  void start(StageViewport v, Offset local) {
    last = local;
    final w0 = ws();
    // Never start a drag or tool stroke while picking a camera target.
    if (w0.viewOf(StageViewKey.pickTarget, false)) return;
    camera.flushDolly();
    if (tool().make == 'camera') {
      final w = ws();
      if (projectOpen(w) &&
          camera.gizmoDragStart(v, local, wholeFrame: w.freeEye)) {
        return;
      }
      return camera.orbitDragStart(v, local);
    }
    if (tool().make == 'brush') {
      draw.brushDragStart(local);
      return;
    }
    if (tool().make != null) {
      draw.drawDragStart(local);
      return;
    }
    final w = ws(), connected = projectOpen(w);
    if (connected &&
        !_justSelected &&
        glyphLayer?.call() != null &&
        glyphs != null &&
        glyphs!.startDrag(v, glyphLayer!()!, local)) {
      return;
    }
    if (!_justSelected && drag.handleDragStart(v, local)) return;
    // Guides come after the handles, which lie over everything else.
    if (drag.guideDragStart(v, local)) return;
    final id = !connected ? null : hit(v, local);
    if (connected && id == null) {
      // Nothing under the pointer in Select mode: always start a marquee lasso
      // (camera frames are exclusively manipulated in Camera mode).
      draw.lassoDragStart(local);
      return;
    }
    if (!connected || id == null) return;
    drag.layerDragStart(id, local);
  }

  /// Carries the drag on to [local].
  void update(StageViewport v, Offset local) {
    if (draw.brush != null) return draw.brushDragUpdate(local);
    if (draw.lasso != null) return draw.lassoDragUpdate(local);
    last = local; // Record the pointer position for every other owner, not only the pen.
    if (draw.drawFrom != null) return draw.drawDragUpdate(local);
    if (glyphs?.isDragging ?? false) return glyphs!.updateDrag(v, local);
    if (drag.isPullingGuide) {
      cursor.value = v.toComposition(local);
      return;
    }
    // The camera's drag, when it is one, else the layer's or the handle's.
    if (camera.dragUpdate(v, local)) return;
    drag.dragUpdate(v, local);
  }

  /// Ends the drag. A drag that did not move is discarded by the engine.
  void end(StageViewport v) {
    if (draw.brush != null) return draw.brushDragEnd(v);
    if (draw.lasso != null) return draw.lassoDragEnd(v);
    if (draw.drawFrom != null) {
      final from = draw.drawFrom!;
      return tool().make == 'pen'
          ? draw.pen(v, from, last ?? from)
          : draw.drawDragEnd(v, last ?? from);
    }
    if (drag.isPullingGuide) return drag.guideDragEnd(v, last!);
    if (glyphs?.isDragging ?? false) return glyphs!.endDrag(keep: true);
    camera.dragEnd();
    drag.dragEnd();
  }

  /// Gives the drag up: whatever it changed is discarded.
  void cancel() {
    _clearPointer();
    if (draw.brush != null) return draw.brushDragCancel();
    if (draw.lasso != null) return draw.lassoDragCancel();
    if (draw.drawFrom != null) return draw.drawDragCancel();
    if (drag.isPullingGuide) return drag.guideDragCancel();
    if (glyphs?.isDragging ?? false) return glyphs!.endDrag(keep: false);
    camera.dragCancel();
    drag.dragEnd(keep: false);
  }
}
