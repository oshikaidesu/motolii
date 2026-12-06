// The selected layer's motion path over time as the engine computes it (including its wave), in canvas points, for the stage to draw.
// Asked of the engine again only when the document or the selection changes.
import 'package:flutter/widgets.dart';

import 'package:motolii/workspace/state/stage/art_scene.dart';
import 'package:motolii/workspace/state/document/document_reads.dart'
    show isConnected;
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectSession;
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue, layerWord;
import 'package:motolii/workspace/state/stage/stage_service.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

class StageTrail {
  StageTrail({required this.alive, required this.rebuild});

  /// Whether the view is still on screen, and its setState.
  final bool Function() alive;
  final void Function(VoidCallback change) rebuild;

  // The selected layer's motion path over time as the engine computes it (including its wave), in canvas points, drawn thin
  // with direction arrows. Recomputed only when the document or the selection changes; null when the
  // layer stays put.
  (Object?, List<Offset>?) _trail = (null, null);
  List<Offset>? of(WorkspaceController ws, int? selected) {
    final t = selected;
    if (!isConnected(ws) ||
        t == null ||
        const {
          'behaviour',
          'camera',
          'light',
        }.contains(layerWord(ws, t, 'kind')) ||
        (layerWord(ws, t, 'kind') == 'text' &&
            layerWord(ws, t, 'split').isNotEmpty &&
            layerWord(ws, t, 'fx').isNotEmpty)) {
      return null;
    }
    final session = projectSession(ws);
    final key = (session, ws.rev, t);
    if (_trail.$1 != key) {
      _trail = (key, null);
      final start = layerValue(ws, t, 'start', 0) ?? 0,
          lasts = stageLasts(ws, t),
          end = lasts > 0 ? start + lasts : stageSeconds(ws);
      if (end > start) {
        stageMotionPath(ws, t, from: start, to: end, n: 90)
            .then((p) {
              if (!alive() ||
                  _trail.$1 != key ||
                  !identical(projectSession(ws), session) ||
                  p == null) {
                return;
              }
              final c = ArtGeometry.centre,
                  pts = [
                    for (var i = 0; i + 1 < p.length; i += 4)
                      c + Offset(p[i], -p[i + 1]) * stagePointsPerUnit(ws),
                  ];
              rebuild(
                () => _trail = (
                  key,
                  pts.any((q) => (q - pts.first).distance > 1) ? pts : null,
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
