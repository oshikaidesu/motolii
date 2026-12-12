// Slip editing for video layers that are trimmed shorter than the source file.
// The part of the source outside the trim is drawn as a pale bar along the row. Dragging it changes which part of the
// source the layer shows, while the layer's in and out points stay where they are.
// This follows After Effects' slip edit and Premiere Pro's Slip tool.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:motolii/workspace/state/inspector/inspector_values_service.dart'
    show drawnTime;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';
import 'package:motolii/workspace/state/document/engine_access.dart'
    show projectOpen;

/// The slip edit of a video layer: where its whole source file lies along the row, and the drag that moves it.
/// It notifies its listeners each time a drag has slipped the layer.
class SlipEdit extends ChangeNotifier {
  /// Slip editing that reads the length of each source file from `media`.
  SlipEdit({required this._media});

  final TimelineMediaCache _media;

  // Immutable drag-start snapshot of the video's extent and signed speed.
  (int, int)? _whole;
  double _speed = 1.0;

  /// The whole source file's frame range cached when the current bar drag began, or null.
  (int, int)? get whole => _whole;

  /// The frame range the whole source file would cover at the layer's current trim, or null.
  /// It is null when the layer is not a video or the file's length has not been read yet.
  (int, int)? wholeOf(WorkspaceController ws, Layer l) {
    final media = l.media;
    if (!projectOpen(ws) || media == null || media.still) {
      return null;
    }
    final seconds = _media.secondsOf(ws, media.file);
    if (seconds == null || seconds <= 0) return null;
    final absSpeed = media.speed.abs() < 1e-4 ? 1.0 : media.speed.abs();
    final rate = ws.composition.frameRate / absSpeed;
    if (media.speed < 0) {
      // Reverse playback runs from `begin + clipSpan` down to `begin` over [inF, outF],
      // so source t=0 sits at `outF + begin * rate` and source t=seconds sits to the left.
      final to = l.outF + media.begin * rate;
      return ((to - seconds * rate).round(), to.round());
    }
    final from = l.inF - media.begin * rate;
    return (from.round(), (from + seconds * rate).round());
  }

  double _signedSpeedOf(WorkspaceController ws, int t) {
    final raw = layerValue(ws, t, 'speed', drawnTime(ws)) ?? 1.0;
    return raw.abs() < 1e-4 ? 1.0 : raw;
  }

  /// Remembers where the whole source of [l] lies as a drag of its bar starts.
  void start(WorkspaceController ws, Layer l) {
    _whole = wholeOf(ws, l);
    _speed = _whole == null ? 1.0 : _signedSpeedOf(ws, l.id);
  }

  /// Slips the layer [t] by [by] frames from where the drag started, as far as its source reaches.
  /// [barIn] and [barOut] are the layer's in and out frames when the drag started; they do not move.
  void slipBy(
    WorkspaceController ws,
    int t,
    int by, {
    required int barIn,
    required int barOut,
  }) {
    final whole = _whole;
    if (whole == null) return;
    final to = by.clamp(
      math.min(0, barOut - whole.$2),
      math.max(0, barIn - whole.$1),
    );
    final absSpeed = _speed.abs();
    final nextBegin = _speed < 0
        ? math.max(
            0.0,
            (whole.$2 + to - barOut) * absSpeed / ws.composition.frameRate,
          )
        : math.max(
            0.0,
            (barIn - whole.$1 - to) * absSpeed / ws.composition.frameRate,
          );
    ws.live.updateBarPart('begin', nextBegin);
    notifyListeners();
  }
}
