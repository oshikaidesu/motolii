// The selected layer's motion path over time as the engine computes it (including its wave), in canvas points, for the stage to draw.
// Asked of the engine again only when the document or the selection changes.
import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/stage/stage_trail_edit.dart';
import 'package:motolii/workspace/state/document/document_reads.dart'
    show documentPoint;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen, projectSession;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerKeyTimes, layerValue, layerWord;
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

/// Sampled motion path in canvas points alongside true position-keyframe points and spatial Bezier segments.
typedef StageTrailData = ({
  List<Offset> points,
  List<Offset> keyPoints,
  List<double> keyTimes,
  List<TrailSegment> segments,
  double pt,
  double start,
  double end,
});

class StageTrail {
  StageTrail({required this.alive, required this.rebuild});

  /// Whether the view is still on screen, and its setState.
  final bool Function() alive;
  final void Function(VoidCallback change) rebuild;

  (Object?, StageTrailData?) _trail = (null, null);
  (Object?, int)? _trailOwner;

  static (List<Offset>, List<double>) sampleKeyPointsAndTimes(
    List<Offset> pts,
    double start,
    double end,
    Iterable<double> keyTimes,
  ) {
    if (pts.length < 2 || end <= start) return (const [], const []);
    final sorted =
        keyTimes.where((t) => t >= start - 1e-4 && t <= end + 1e-4).toList()
          ..sort();
    final outPts = <Offset>[];
    final outTimes = <double>[];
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
      outPts.add(Offset.lerp(pts[i0], pts[i1], f - i0)!);
      outTimes.add(t);
    }
    return (outPts, outTimes);
  }

  static List<Offset> sampleKeyPoints(
    List<Offset> pts,
    double start,
    double end,
    Iterable<double> keyTimes,
  ) => sampleKeyPointsAndTimes(pts, start, end, keyTimes).$1;

  StageTrailData? of(
    WorkspaceController ws,
    int? selected, {
    String? liveSpec,
  }) {
    final t = selected;
    if (!projectOpen(ws) ||
        t == null ||
        const {'camera', 'light'}.contains(layerWord(ws, t, 'kind')) ||
        (layerWord(ws, t, 'kind') == 'text' &&
            layerWord(ws, t, 'split').isNotEmpty &&
            layerWord(ws, t, 'fx').isNotEmpty)) {
      _trail = (null, null);
      _trailOwner = null;
      return null;
    }
    final session = projectSession(ws);
    final camId = ws.hasCamera ? stageCameraLayer(ws, null) : null;
    final owner = (session, t);
    final key = (
      session,
      ws.rev,
      t,
      liveSpec,
      ws.freeEye,
      ws.freeEye ? Object.hashAll(ws.layout.eye) : 0,
      camId,
      camId != null ? ws.frame : 0,
    );
    if (_trail.$1 != key) {
      // Keep the previous engine-evaluated curve on screen while an updated
      // motion_path sample is in flight for the same layer (zero flicker during live drag).
      final keep = _trailOwner == owner ? _trail.$2 : null;
      _trailOwner = owner;
      _trail = (key, keep);
      final start = layerValue(ws, t, 'start', 0) ?? 0,
          lasts = stageLasts(ws, t),
          end = start + lasts;
      // Match C++ doc_motion_path_offset: only axes with >= 2 keys define segments.
      final allPosKeys = <double>[
        for (final ax in const ['x', 'y', 'z'])
          if (layerKeyTimes(ws, t, ax) case final kt when kt.length >= 2) ...kt,
      ]..sort();
      final uniqAll = <double>[];
      for (final kt in allPosKeys) {
        if (uniqAll.isEmpty || (kt - uniqAll.last).abs() > 1e-3) {
          uniqAll.add(kt);
        }
      }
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
                  pt = documentPoint(ws) ?? 1.0,
                  pts = [
                    for (var i = 0; i + 1 < p.length; i += 4)
                      c + Offset(p[i], -p[i + 1]) * pt,
                  ];
              final moves = pts.any((q) => (q - pts.first).distance > 1);
              final (kPts, kTimes) = sampleKeyPointsAndTimes(
                pts,
                start,
                end,
                uniqAll,
              );
              final devs = parseMotionPathSpec(
                liveSpec ?? layerWord(ws, t, 'motion_path'),
              );
              int engineSegIndex(double t0) {
                for (var u = 0; u < uniqAll.length; u++) {
                  if ((uniqAll[u] - t0).abs() <= 1e-3) return u;
                }
                return -1;
              }

              final segs = <TrailSegment>[
                for (var i = 0; i + 1 < kPts.length; i++)
                  if (engineSegIndex(kTimes[i]) case final idx when idx >= 0)
                    TrailSegment(
                      index: idx,
                      t0: kTimes[i],
                      t1: kTimes[i + 1],
                      p0: kPts[i],
                      p1: kPts[i + 1],
                      d0: devs[idx]?.d0 ?? Offset.zero,
                      d1: devs[idx]?.d1 ?? Offset.zero,
                      d0z: devs[idx]?.d0z ?? 0,
                      d1z: devs[idx]?.d1z ?? 0,
                    ),
              ];
              rebuild(
                () => _trail = (
                  key,
                  moves
                      ? (
                          points: pts,
                          keyPoints: kPts,
                          keyTimes: kTimes,
                          segments: segs,
                          pt: pt,
                          start: start,
                          end: end,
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
