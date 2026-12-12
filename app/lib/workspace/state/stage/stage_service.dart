// The stage's calls to the engine. Stage panels call these instead of the engine directly.
import 'dart:ui' show Offset;

import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_watch.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

// ---- reads ---------------------------------------------------------------------------------------------------------------

/// Layer duration in seconds (always finite positive).
double stageLasts(WorkspaceController ws, int layer) =>
    ws.inside?.lasts(layer) ?? 5.0;

/// Project length in seconds.
double stageSeconds(WorkspaceController ws) => ws.inside?.seconds ?? 0;

/// Layers in document order.
List<int> stageLayers(WorkspaceController ws) => ws.inside?.layers ?? const [];

/// Parent of [layer], or 0.
int stageParentOf(WorkspaceController ws, int layer) =>
    ws.inside?.parentOf(layer) ?? 0;

/// Outermost ancestor, or the layer itself.
int stageOutermost(WorkspaceController ws, int layer) =>
    ws.inside?.outermost(layer) ?? layer;

/// Guides: axis + distance in canvas points.
List<(String, double)> stageGuides(WorkspaceController ws) =>
    ws.inside?.guides ?? const [];

/// Synchronous camera-projected exact hit test at composition coordinates ([x], [y]).
/// Returns layers front-to-back (empty on vacuum), or null when disconnected/busy.
List<int>? stageHitsAt(
  WorkspaceController ws,
  double x,
  double y, {
  double slop = 0,
}) => ws.inside?.hitsAt(x, y, slop: slop);

/// Path points on canvas, without handles.
List<Offset> stagePathPoints(WorkspaceController ws, int layer) =>
    ws.inside?.points(layer) ?? const [];

/// Path handles, paired with their points.
List<(Offset, Offset)> stagePathHandles(WorkspaceController ws, int layer) =>
    ws.inside?.handles(layer) ?? const [];

/// The camera the Camera tool acts on: the selected camera when selected, else
/// the active visible camera at the current playhead (matching C++ `camera_layer_now`),
/// falling back to the topmost camera in the project.
int? stageCameraLayer(WorkspaceController ws, int? selected) {
  final m = ws.inside;
  if (m == null) return null;
  if (selected != null && m.word(selected, 'kind') == 'camera') return selected;
  final f = ws.frame;
  int? active;
  int? fallback;
  // ws.layers is ordered top-to-bottom in the timeline UI (reverse of stacking
  // order where the last/topmost active camera wins in `camera_layer_now`).
  for (final l in ws.layers) {
    if (m.word(l.id, 'kind') != 'camera') continue;
    fallback ??= l.id;
    if (!l.hidden && f >= l.inF && f < l.outF) {
      active ??= l.id;
      break;
    }
  }
  return active ?? fallback;
}

/// The engine's own message for the last refused call.
String stageError(WorkspaceController ws) => ws.inside?.error ?? '';

/// Engine error message plus a user-facing fix hint where known.
String stageErrorWithHint(WorkspaceController ws) {
  final why = stageError(ws);
  if (why.isEmpty) return '';
  const hints = <(String, String)>[
    ('there is no such folder', 'Pick a folder that exists'),
    ('it is being written already', 'Wait for the current export, or Cancel'),
    ('a film is written as', 'Use .mp4, .mov, .gif, .png or .jpg'),
    (
      'the file could not be written',
      'Check that the disk has room and the folder is writable',
    ),
    (
      'the picture could not be read back',
      'Try again, or export frames instead',
    ),
    ('the document could not keep it', 'Reload the project and retry'),
    ('cancelled', ''),
  ];
  for (final (needle, hint) in hints) {
    if (why.contains(needle) && hint.isNotEmpty) return '$why · $hint';
  }
  return why;
}

/// Motion path of [layer] from [from] to [to], [n] samples (null if none).
Future<List<double>?> stageMotionPath(
  WorkspaceController ws,
  int layer, {
  required double from,
  required double to,
  required int n,
}) => ws.inside?.path(layer, from: from, to: to, n: n) ?? Future.value(null);

// ---- writes: each is one engine call, queued without waiting (see MotoliiWrites) -----------------------------------------

/// [word] 'off' removes the guide.
int stageGuide(
  WorkspaceController ws, {
  required String axis,
  required double number,
  String word = '',
}) => ws.inside?.later('guide', name: axis, number: number, word: word) ?? 0;

int stageFitCurve(WorkspaceController ws, String word) =>
    ws.inside?.later('curve', word: word) ?? 0;

/// First point: [layer] = selected. Later: [layer] = -1.
int stagePenPoint(
  WorkspaceController ws, {
  required int layer,
  required String word,
}) => ws.inside?.later('pen', layer: layer, word: word) ?? 0;

int stageBrushStroke(
  WorkspaceController ws, {
  int layer = 0,
  required String word,
}) => ws.inside?.later('brush', layer: layer, word: word) ?? 0;

bool stageTakeStill(WorkspaceController ws, String png) =>
    ws.inside?.still(png) ?? false;

/// Releases Z-target on [camera] without jumping, baking the target's exact
/// world-space anchor into [camera]'s parent-space position in one undo step.
int stageCameraReleaseTarget(WorkspaceController ws, int camera) =>
    ws.inside?.later('camera_release_target', layer: camera) ?? 0;

// ---- the pane the engine draws ------------------------------------------------------------------------------------------

/// Link to the engine's desk rendering. [adopt] pins the engine so a project switch re-announces.
class StageDeskLink {
  Motolii? _engine;

  bool changedFor(WorkspaceController ws) => ws.inside != _engine;

  void adopt(WorkspaceController ws) => _engine = ws.inside;

  bool get attached => _engine != null;

  int draw(int w, int h, double x, double y, double scale, double point) =>
      _engine!.desk(w, h, x, y, scale, point);

  /// Event-driven completion for [ticket], avoiding per-frame polling.
  Future<(int, String)> answered(int ticket) => _engine!.answered(ticket);

  Future<int> texture() => _engine!.deskTexture();

  void pick(int layer, int hover) => _engine!.pick(layer, hover);

  void overlay(String spec) => _engine!.deskOverlay(spec);

  void release() {
    _engine?.desk(0, 0, 0, 0, 0, 0);
    _engine = null;
  }
}

// ---- what was last told to the engine, so each change is told once ------------------------------------------------------

/// Tracks a caller's need for the secondary clean camera-view texture (`stageTexture`).
/// Ref-counted per engine so `CameraView` and `StageNavigator` can independently keep
/// the secondary preview live without turning it off while another holder still needs it.
class CameraViewLink {
  static final _holders = Expando<Set<CameraViewLink>>('cameraViewHolders');

  Motolii? _engine;
  bool _seen = false;

  void _release(Motolii? m) {
    if (m == null) return;
    final set = _holders[m];
    if (set == null || !set.remove(this)) return;
    if (set.isEmpty && !m.isClosed) {
      m.later('camera_view', word: '');
    }
  }

  void tell(WorkspaceController ws, bool seen) {
    final m = ws.inside;
    if (m == _engine && seen == _seen) return;
    if (_engine != m) {
      if (_seen) _release(_engine);
      _engine = m;
      _seen = false;
    }
    if (m == null) return;
    _seen = seen;
    final set = _holders[m] ??= <CameraViewLink>{};
    if (seen) {
      final wasEmpty = set.isEmpty;
      set.add(this);
      if (wasEmpty && !m.isClosed) {
        m.later('camera_view', word: 'on');
      }
    } else {
      _release(m);
    }
  }

  void forget() {
    if (_seen) _release(_engine);
    _engine = null;
    _seen = false;
  }
}

/// Tracks the view camera so each change is told once.
class ViewCameraLink {
  Motolii? _engine;
  String _word = '';

  void tell(WorkspaceController ws, String word) {
    final m = ws.inside;
    if (m == null || (m == _engine && word == _word)) return;
    _engine = m;
    _word = word;
    m.later('view_camera', word: word);
  }
}

/// Tracks transparent stage preview mode so each change is told once.
class StageAlphaLink {
  Motolii? _engine;
  bool _on = false;

  void tell(WorkspaceController ws, bool on) {
    final m = ws.inside;
    if (m == null || (m == _engine && on == _on)) return;
    _engine = m;
    _on = on;
    m.later('stage_alpha', number: on ? 1.0 : 0.0);
  }
}
