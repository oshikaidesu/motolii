// Slip editing for video layers that are trimmed shorter than the source file.
// The part of the source outside the trim is drawn as a pale bar along the row. Dragging it changes which part of the
// source the layer shows, while the layer's in and out points stay where they are.
// This follows After Effects' slip edit and Premiere Pro's Slip tool.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'package:motolii/workspace/state/document/document_reads.dart'
    show isConnected;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/timeline/timeline_media_cache.dart';

/// The slip edit of a video layer: where its whole source file lies along the row, and the drag that moves it.
/// It notifies its listeners each time a drag has slipped the layer.
class SlipEdit extends ChangeNotifier {
  /// Slip editing that reads the length of each source file from `media`.
  SlipEdit({required this._media});

  final TimelineMediaCache _media;

  // Immutable drag-start snapshot of the video's extent and speed.
  (int, int)? _whole;
  double _speed = 1.0;

  /// The whole source file's frame range cached when the current bar drag began, or null.
  (int, int)? get whole => _whole;

  /// The frame range the whole source file would cover at the layer's current trim, or null.
  /// It is null when the layer is not a video or the file's length has not been read yet.
  (int, int)? wholeOf(WorkspaceController ws, Layer l) {
    final media = l.media;
    if (!isConnected(ws) || media == null || media.still) {
      return null;
    }
    final seconds = _media.secondsOf(ws, media.file);
    if (seconds == null || seconds <= 0) return null;
    final rate =
            WorkspaceController.fps /
            switch (media.speed.abs()) {
              0 => 1,
              final s => s,
            },
        from = l.inF - media.begin * rate;
    return (from.round(), (from + seconds * rate).round());
  }

  double _speedOf(WorkspaceController ws, int t) =>
      switch ((layerValue(ws, t, 'speed', 0) ?? 1).abs()) {
        0 => 1,
        final s => s,
      };

  /// Remembers where the whole source of [l] lies as a drag of its bar starts.
  void start(WorkspaceController ws, Layer l) {
    _whole = wholeOf(ws, l);
    _speed = _whole == null ? 1.0 : _speedOf(ws, l.id);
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
    timeline_service.dragBarPart(
      ws,
      'begin',
      (barIn - whole.$1 - to) * _speed / WorkspaceController.fps,
    );
    notifyListeners();
  }
}
