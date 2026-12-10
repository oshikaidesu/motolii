// Keyboard commands that follow Ableton Live 12.
// Source: the Live reference manual, chapter 42 "Live Keyboard Shortcuts" (www.ableton.com/en/manual/live-keyboard-shortcuts/).
// Each command names the manual section it comes from. Where Live has no such key, the app that does is named.
// This file defines what each command does to the workspace state. keymap.dart maps keys to commands,
// and the user's keybindings.json can override that mapping.
import 'dart:math' as math;

import 'package:motolii/widgets/gestures/gestures.dart';
import 'package:motolii/workspace/commands/keyframe_edits.dart';
import 'package:motolii/workspace/stage/camera_gestures.dart'
    show cameraAlignToView;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen, projectSession;
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/layers/layer_edits.dart'
    show groupBegin, groupEnd;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    show
        activeTimeRange,
        deleteTime,
        duplicateTime,
        expandWithDescendants,
        insertSilence,
        setLayerSwitch,
        shiftLayersBy;
import 'package:motolii/workspace/state/stage/stage_service.dart'
    show stageCameraLayer;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/timeline_selection.dart'
    show stepTimelineLayer;

/// The frame where playback started, paired with the engine session it belongs to.
/// Live 42.20: Space plays from the start marker and stops back there. Shift+Space continues from where playback stopped.
int? _playFrom;
Object? _playFromEngine;

Map<String, void Function()> abletonCommands(WorkspaceController ws) {
  void step(int by) {
    ws.playing = false;
    ws.frame = ws.frame + by;
  }

  /// Moves the playhead to the nearest stop in direction [way].
  void hop(int way) {
    final all = ws.stops().where((f) => (f - ws.frame) * way > 0).toList()
      ..sort();
    if (all.isNotEmpty) step((way > 0 ? all.first : all.last) - ws.frame);
  }

  /// Moves the selected keyframes by [by] frames, else the selected layer's bar. With nothing selected it moves the playhead.
  /// Live 42.16: Nudge Selection Left/Right.
  void nudge(int by) {
    if (!projectOpen(ws)) return;
    if (ws.keys.isNotEmpty) {
      final list = ws.keys.toList();
      final minFrame = list.map((k) => k.frame).reduce(math.min);
      final actual = math.max(by, -minFrame);
      if (actual == 0) return;
      slideKeyframes(ws, list, actual);
      ws.pickKeys([
        for (final k in list)
          (layer: k.layer, frame: k.frame + actual, property: k.property),
      ]); // The keyframes stay selected at their new frames.
      return;
    }
    final seeds = <int>{...ws.many, ?ws.selected};
    if (seeds.isEmpty) return step(by);
    final ids = expandWithDescendants(ws, seeds);
    if (ids.isEmpty) return;
    final byId = {for (final l in ws.layers) l.id: l};
    var minIn = 1 << 30;
    for (final id in ids) {
      if (byId[id] case final layer?) {
        if (layer.inF < minIn) minIn = layer.inF;
      }
    }
    final actual = math.max(by, -minIn);
    if (actual == 0) return;
    ws.after(shiftLayersBy(ws, ids, actual / ws.composition.frameRate));
  }

  /// Selects (or Shift-extends) the layer [by] visible rows from the active one.
  void row(int by, {bool extend = false}) =>
      stepTimelineLayer(ws, by, extend: extend);

  return {
    'play.fromStart': () {
      if (ws.playing) {
        ws.playing = false;
        final back =
            (_playFrom != null &&
                identical(_playFromEngine, projectSession(ws)))
            ? _playFrom!
            : ws.playhead.insertFrame;
        ws.frame = back;
        _playFrom = null;
        _playFromEngine = null;
      } else {
        ws.playhead.insertFrame = ws.frame;
        _playFrom = ws.frame;
        _playFromEngine = projectSession(ws);
        ws.playing = true;
      }
    },
    'play.continue': () {
      _playFrom = null;
      _playFromEngine = null;
      if (ws.playing) {
        ws.playing = false;
        return;
      }
      if (ws.onStageSpaceHold?.call() == true) return;
      ws.playing = true;
    },
    'play.slowMotion': () {
      ws.playhead.toggleSlowMotion();
    },
    'nudge.left': () => nudge(-1),
    'nudge.right': () => nudge(1),
    'nudge.left10': () => nudge(-Gestures.nudgeShift),
    'nudge.right10': () => nudge(Gestures.nudgeShift),
    'layer.previous': () => row(-1),
    'layer.next': () => row(1),
    'layer.extendPrevious': () => row(-1, extend: true),
    'layer.extendNext': () => row(1, extend: true),
    // Live 42.5 and 42.19 Cmd+R: renames the selected track, or the selected locator.
    'thing.rename': () =>
        ws.selected == null && ws.requests.selectedMarker.value == null
        ? null
        : ws.requests.renameRequested.value++,
    'thing.solo': () {
      // Live 42.15 and 42.19 S: solo the selected tracks as one undo step.
      final ids = <int>{...ws.many, ?ws.selected};
      if (ids.isEmpty || !projectOpen(ws)) return;
      final next = ws.layer?.solo != true;
      groupBegin(ws);
      for (final t in ids) {
        setLayerSwitch(ws, t, 'solo', next);
      }
      ws.after(groupEnd(ws));
    },
    'thing.isolate': () {
      if (!projectOpen(ws)) return;
      final cur = ws.isolatedGroup;
      final t = ws.selected;
      if (cur != null && (t == null || t == cur)) {
        ws.isolateGroup(null);
        ws.notice = 'Exited group focus';
        return;
      }
      if (t == null) return;
      final hasChildren = ws.layers.any((l) => l.parent == t);
      final target = ws.layer?.kind == LayerKind.group || hasChildren
          ? t
          : ws.layer?.parent;
      if (target != null && target > 0) {
        final entering = cur != target;
        ws.isolateGroup(entering ? target : null);
        final nm = ws.layers.where((l) => l.id == target).firstOrNull?.name;
        ws.notice = entering
            ? 'Focused group: ${nm ?? target}'
            : 'Exited group focus';
      } else if (cur != null) {
        ws.isolateGroup(null);
        ws.notice = 'Exited group focus';
      }
    },
    'thing.lanes': () {
      // After Effects' U: shows the keyframed properties of the selected layers, and hides them when pressed again.
      final ids = {...ws.many, ?ws.selected};
      if (ids.isNotEmpty) ws.twirl(ids);
    },
    // Apple Motion's A (Mark > Record Animation). The top bar's Animate and the inspector's Animate All do the same.
    'mark.animate': () => ws.animating = !ws.animating,
    'loop.toggle': () => ws.requests.requestTimeline(
      'loop',
    ), // Live 42.16 Cmd+L: loop selection or toggle the loop brace.
    'loop.selectMaterial': () => ws.requests.requestTimeline('selectLoop'),
    'time.insertSilence': () {
      if (!projectOpen(ws)) return;
      final range = activeTimeRange(ws);
      if (range == null) {
        ws.notice = 'Option+drag the ruler or narrow the loop brace first';
        return;
      }
      insertSilence(ws, range.$1, range.$2);
    },
    'time.delete': () {
      if (!projectOpen(ws)) return;
      final range = activeTimeRange(ws);
      if (range == null) {
        ws.notice = 'Option+drag the ruler or narrow the loop brace first';
        return;
      }
      deleteTime(ws, range.$1, range.$2);
    },
    'time.duplicate': () {
      if (!projectOpen(ws)) return;
      final range = activeTimeRange(ws);
      if (range == null) {
        ws.notice = 'Option+drag the ruler or narrow the loop brace first';
        return;
      }
      duplicateTime(ws, range.$1, range.$2);
    },
    'zoom.in': () => ws.requests.requestTimeline(
      'in',
    ), // Live 42.9 +: zoom in on the time ruler.
    'zoom.out': () => ws.requests.requestTimeline('out'), // Live 42.9 -.
    'zoom.selection': () => ws.requests.requestTimeline(
      'selection',
    ), // Live 42.16 Z: zoom to the time selection.
    'zoom.back': () =>
        ws.requests.requestTimeline('back'), // Live 42.16 X: zoom back.
    'zoom.width': () => ws.requests.requestTimeline(
      'fit',
    ), // Live 42.16 W: fit the whole width.
    // Live has no frame step. These are the Rive and Jitter keys, comma and period.
    'frame.previous': () => step(-1),
    'frame.next': () => step(1),
    'frame.previousStop': () => hop(-1),
    'frame.nextStop': () => hop(1),
    'frame.back10': () => step(-Gestures.nudgeShift),
    'frame.forward10': () => step(Gestures.nudgeShift),
    'frame.layerIn': () {
      if (ws.layer case final l?) step(l.inF - ws.frame);
    },
    'frame.layerOut': () {
      if (ws.layer case final l?) step(l.outF - ws.frame);
    },
    'view.overview': () {
      if (ws.hasCamera) ws.setOverview(!ws.freeEye);
    },
    'camera.alignToView': () {
      if (!ws.freeEye) return;
      final cam = stageCameraLayer(ws, ws.selected);
      if (cam != null) cameraAlignToView(ws, cam);
    },
  };
}
