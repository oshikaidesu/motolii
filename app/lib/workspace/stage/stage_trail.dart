// The selected layer's motion path over time as the engine computes it (including its wave), in canvas points, for the stage to draw.
// Asked of the engine again only when the document or the selection changes.
import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentPoint;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen, projectSession;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerKeyTimes, layerValue, layerWord;
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Sampled motion path in canvas points alongside true position-keyframe points.
/// Procedural paths (signals / each-group) have an empty [keyPoints] list so the
/// stage never paints fake keyframe diamonds when the timeline shows 0 keys.
typedef StageTrailData = ({List<Offset> points, List<Offset> keyPoints});

class StageTrail {
  StageTrail({required this.alive, required this.rebuild});

  /// Whether the view is still on screen, and its setState.
  final bool Function() alive;
  final void Function(VoidCallback change) rebuild;

  (Object?, StageTrailData?) _trail = (null, null);

  static List<Offset> sampleKeyPoints(
    List<Offset> pts,
    double start,
    double end,
    Iterable<double> keyTimes,
  ) {
    if (pts.length < 2 || end <= start) return const [];
    final sorted =
        keyTimes.where((t) => t >= start - 1e-4 && t <= end + 1e-4).toList()
          ..sort();
    final out = <Offset>[];
    double? last;
    final span = end - start;
    final maxIdx = pts.length - 1;
    for (final t in sorted) {
      if (last != null && (t - last).abs() < 1e-4) continue;
      last = t;
      final u = ((t - start) / span).clamp(0.0, 1.0);
      final f = u * maxIdx;
      final i0 = f.floor().clamp(0, maxIdx);
      final i1 = (i0 + 1).clamp(0, maxIdx);
      out.add(Offset.lerp(pts[i0], pts[i1], f - i0)!);
    }
    return out;
  }

  StageTrailData? of(WorkspaceController ws, int? selected) {
    final t = selected;
    if (!projectOpen(ws) ||
        t == null ||
        const {'camera', 'light'}.contains(layerWord(ws, t, 'kind')) ||
        (layerWord(ws, t, 'kind') == 'text' &&
            layerWord(ws, t, 'split').isNotEmpty &&
            layerWord(ws, t, 'fx').isNotEmpty)) {
      _trail = (null, null);
      return null;
    }
    final session = projectSession(ws);
    final camId = ws.hasCamera ? stageCameraLayer(ws, null) : null;
    final key = (
      session,
      ws.rev,
      t,
      ws.freeEye,
      ws.freeEye ? Object.hashAll(ws.layout.eye) : 0,
      camId,
      camId != null ? ws.frame : 0,
    );
    if (_trail.$1 != key) {
      _trail = (key, null);
      final start = layerValue(ws, t, 'start', 0) ?? 0,
          lasts = stageLasts(ws, t),
          end = start + lasts;
      final posKeys = <double>[
        ...layerKeyTimes(ws, t, 'x'),
        ...layerKeyTimes(ws, t, 'y'),
        ...layerKeyTimes(ws, t, 'z'),
      ];
      if (end > start) {
        stageMotionPath(ws, t, from: start, to: end, n: 90)
            .then((p) {
              if (!alive() ||
                  _trail.$1 != key ||
                  !identical(projectSession(ws), session) ||
                  p == null) {
                return;
              }
              final c = ws.composition.size.center(Offset.zero),
                  pts = [
                    for (var i = 0; i + 1 < p.length; i += 4)
                      c + Offset(p[i], -p[i + 1]) * (documentPoint(ws) ?? 1),
                  ];
              final moves = pts.any((q) => (q - pts.first).distance > 1);
              rebuild(
                () => _trail = (
                  key,
                  moves
                      ? (
                          points: pts,
                          keyPoints: sampleKeyPoints(pts, start, end, posKeys),
                        )
                      : null,
                ),
              );
            })
            .catchError((Object _) {
              if (_trail.$1 == key) _trail = (null, null);
            });
      }
    }
    return _trail.$2;
  }
}
