// Reads of one layer from the engine's snapshot (layer 0 is the stage): its properties, keyframes, how it is shown and
// where it is on the canvas. Each returns a plain value. Not connected means the engine's own empty answer.
import 'dart:ui' show Rect;

import 'package:motolii/bridge/motolii.dart' show Motolii;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/workspace/state/layer.dart' show LayerKind;
import 'package:motolii/workspace/state/workspace_controller.dart';

/// How a property is shown to the user: its label and unit, and the range of its slider.
typedef PropertyLook = ({String label, String unit, double low, double high});

/// A property's label, unit and slider range, or null when the engine has none for it (or is not connected).
PropertyLook? propertyLook(WorkspaceController ws, String name) {
  final s = ws.inside?.shown(name);
  return s == null
      ? null
      : (label: s.label, unit: s.unit, low: s.low, high: s.high);
}

/// A layer's string property by name (kind, file, shape, blend, text, fill). Empty if it has none.
String layerWord(WorkspaceController ws, int layer, String name) =>
    ws.inside?.word(layer, name) ?? '';

/// Whether [layer] is a Null Group layer (engine SSOT).
bool isGroupLayer(WorkspaceController ws, int layer) =>
    ws.inside?.isGroup(layer) ?? false;

/// The strings a layer's property may take, such as blend modes. Empty if any string is allowed.
List<String> layerWords(WorkspaceController ws, int layer, String name) =>
    ws.inside?.words(layer, name) ?? const [];

/// A property's own value at [at]. Null if the engine has none.
double? layerValue(WorkspaceController ws, int layer, String name, double at) =>
    ws.inside?.value(layer, name, at);

/// A property's live shown value at [at] (signals/exposed/drags), falling back to stored value.
double? layerValueOrShown(
  WorkspaceController ws,
  int layer,
  String name,
  double at,
) => ws.inside?.valueOrShown(layer, name, at);

/// Active visible in-range `environment` layer ID at the current playhead, or `0` (Stage).
int activeEnvironmentLayer(WorkspaceController ws) {
  final f = ws.frame;
  for (final l in ws.layers) {
    if (l.kind == LayerKind.environment &&
        !l.hidden &&
        f >= l.inF &&
        f < l.outF) {
      return l.id;
    }
  }
  return 0;
}

/// Reads an environment word property from the active `environment` layer, falling back to Stage (0).
String activeEnvironmentWord(WorkspaceController ws, String name) {
  final env = activeEnvironmentLayer(ws);
  if (env > 0) {
    final w = layerWord(ws, env, name);
    if (w.isNotEmpty) return w;
  }
  return layerWord(ws, 0, name);
}

/// Reads an environment numeric property at [at] from the active `environment` layer, falling back to Stage (0).
double? activeEnvironmentValue(WorkspaceController ws, String name, double at) {
  final env = activeEnvironmentLayer(ws);
  if (env > 0) {
    final v = layerValueOrShown(ws, env, name, at);
    if (v != null) return v;
  }
  return layerValueOrShown(ws, 0, name, at);
}

/// The names of a layer's properties that can have keyframes.
List<String> layerMoving(WorkspaceController ws, int layer) =>
    ws.inside?.moving(layer) ?? const [];

/// The names of all properties of [layer]. Empty if not connected.
List<String> layerValues(WorkspaceController ws, int layer) =>
    ws.inside?.values(layer) ?? const [];

/// The times of a property's keyframes, in seconds. Empty if it has none.
List<double> layerKeyTimes(WorkspaceController ws, int layer, String name) =>
    ws.inside?.keyTimes(layer, name) ?? const [];

/// The value of each keyframe of a property, in the order of [layerKeyTimes].
List<double> layerKeyValues(WorkspaceController ws, int layer, String name) =>
    ws.inside?.keyValues(layer, name) ?? const [];

/// The easing of the span that starts at the property's keyframe at [at], as its word. Empty if there is none.
String layerEasingAt(
  WorkspaceController ws,
  int layer,
  String name,
  double at,
) => ws.inside?.easingOf(layer, name, at) ?? '';

/// How a stored number converts to the shown one: shown = value * scale + offset, as (scale, offset).
(double, double) layerReading(WorkspaceController ws, int layer, String name) =>
    ws.inside?.reading(layer, name) ?? (1.0, 0.0);

/// A layer's box on the canvas at the stage's time: centre x, y, width, height, rotation, rotation anchor x, y and depth.
/// Null if it is not shown.
List<double>? layerBounds(WorkspaceController ws, int layer) =>
    ws.inside?.bounds(layer);

/// The box around a layer's visible outline, in canvas points from the top left. Null if it is not shown.
Rect? layerSeen(WorkspaceController ws, int layer) => ws.inside?.seen(layer);

double _round3(double v) =>
    v.isFinite ? double.parse(v.toStringAsFixed(3)) : 0.0;

/// Single canonical bounding-box readout for one measured non-null layer in
/// both stage units (`+y` up) and composition pixels (`+y` down).
typedef LayerBoundsBox = ({
  double wStage,
  double hStage,
  double cxStage,
  double cyStage,
  Map<String, double> stageRect,
  Map<String, int> pxRect,
});

/// Measures [layerId] once from [m] into both stage units and composition pixels,
/// or returns null when unmeasured / null group / non-finite bounds.
LayerBoundsBox? layerBoundsOf(
  Motolii m,
  int layerId, {
  double? pt,
  double? compW,
  double? compH,
  String? shapeWord,
}) {
  final shape = shapeWord ?? m.word(layerId, 'shape');
  if (shape == 'null') return null;
  final scale = pt ?? m.point;
  final b = m.bounds(layerId);
  if (b == null ||
      b.length < 4 ||
      !scale.isFinite ||
      scale <= 0 ||
      !b[0].isFinite ||
      !b[1].isFinite ||
      !b[2].isFinite ||
      !b[3].isFinite) {
    return null;
  }
  final (mw, mh) = m.size;
  final cw =
      compW ?? (mw > 0 ? mw.toDouble() : CompositionSettings.defaultSize.width);
  final ch =
      compH ??
      (mh > 0 ? mh.toDouble() : CompositionSettings.defaultSize.height);
  final wStage = b[2] / scale;
  final hStage = b[3] / scale;
  final cxStage = (b[0] - cw / 2) / scale;
  final cyStage = (ch / 2 - b[1]) / scale;
  final pxX = (b[0] - b[2] / 2).round();
  final pxY = (b[1] - b[3] / 2).round();
  final pxW = b[2].round();
  final pxH = b[3].round();
  return (
    wStage: wStage,
    hStage: hStage,
    cxStage: cxStage,
    cyStage: cyStage,
    stageRect: {
      'left': _round3(cxStage - wStage / 2),
      'right': _round3(cxStage + wStage / 2),
      'bottom': _round3(cyStage - hStage / 2),
      'top': _round3(cyStage + hStage / 2),
    },
    pxRect: {
      'x': pxX,
      'y': pxY,
      'w': pxW,
      'h': pxH,
      'right': pxX + pxW,
      'bottom': pxY + pxH,
    },
  );
}
