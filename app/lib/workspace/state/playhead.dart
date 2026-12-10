// The playhead (Playhead): the current frame, and whether the preview is playing.
import 'package:flutter/foundation.dart' show ValueNotifier, VoidCallback;

import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/workspace/state/project_reader.dart'
    show CompositionSettings;

/// The playhead: the frame the window shows, and whether the preview is playing.
class Playhead {
  /// Creates a playhead that is stopped. [onPlayingChanged] is called when playback starts or stops.
  Playhead({
    required this._engine,
    required this._composition,
    required this._onPlayingChanged,
  });

  final Motolii? Function() _engine;
  final CompositionSettings _composition;
  final VoidCallback _onPlayingChanged;

  /// Whether preview playback loops inside the work area.
  /// Separate notifier so ruler, tracks, and transport stay in sync without rebuilding the panel.
  final looping = ValueNotifier<bool>(true);

  /// Ableton-style first-class time selection `(fromFrame, toFrame)` across the timeline, or null.
  final timeSelection = ValueNotifier<(int, int)?>(null);

  /// The playhead frame. It is a separate notifier, so only widgets that show the current time listen to it
  /// (`WorkspaceScope.frameOf`) and the rest of the window is not rebuilt as it moves.
  final moment = ValueNotifier<int>(0);

  /// Ableton-style Insert Marker: the anchor frame where playback/editing starts
  /// and where `Shift+Space` (`play.fromStart`) returns.
  int insertFrame = 0;

  /// Incremented on every explicit [seek] so the timeline ticker re-syncs cleanly without stalling.
  int seekEpoch = 0;

  /// The playhead frame. Setting it keeps it inside the composition and, while stopped, moves the preview there.
  int get frame => moment.value;
  set frame(int f) {
    final v = f.clamp(0, _composition.duration);
    if (v == moment.value) return;
    moment.value = v;
    if (!_playing) {
      // While stopped, the preview jumps to the new time.
      _engine()?.at(v / _composition.frameRate);
    }
  }

  /// Moves the playhead to [f] and jumps the engine clock immediately WITHOUT stopping playback
  /// (Ableton Live Scrub Area / non-stop transport behavior).
  void seek(int f, {bool setInsert = false}) {
    final v = f.clamp(0, _composition.duration);
    if (setInsert) insertFrame = v;
    seekEpoch++;
    if (v != moment.value) moment.value = v;
    _engine()?.at(v / _composition.frameRate);
  }

  /// Non-destructive preview playback rate (1.0 = normal, 0.5 / 0.25 = slow motion).
  static const previewRates = <double>[1.0, 0.5, 0.25];
  final previewRate = ValueNotifier<double>(1.0);

  double get rate => previewRate.value;
  set rate(double v) {
    final next = v.clamp(0.1, 4.0).toDouble();
    if ((next - previewRate.value).abs() < 1e-4) return;
    previewRate.value = next;
    if (_playing) {
      if ((next - 1.0).abs() < 1e-4) {
        _engine()?.at(frame / _composition.frameRate);
        _engine()?.play(true);
      } else {
        // Non-1x playback is stepped from Dart's ticker so layer speed stays untouched.
        _engine()?.play(false);
        _engine()?.at(frame / _composition.frameRate);
      }
    }
  }

  /// Toggles between 1x and 0.5x slow-motion preview.
  void toggleSlowMotion() => rate = (rate - 1.0).abs() < 0.01 ? 0.5 : 1.0;

  /// Cycles preview rate through 1x -> 0.5x -> 0.25x -> 1x.
  void cyclePreviewRate() {
    final i = previewRates.indexWhere((r) => (r - rate).abs() < 0.01);
    rate = previewRates[(i + 1) % previewRates.length];
  }

  /// Steps the playhead during non-1x ticker-driven preview playback and seeks the engine.
  void stepPreview(int f) {
    final v = f.clamp(0, _composition.duration);
    if (v != moment.value) moment.value = v;
    _engine()?.at(v / _composition.frameRate);
  }

  bool _playing = false;

  /// Whether the preview is playing.
  bool get playing => _playing;
  set playing(bool p) {
    if (p == _playing) return;
    _playing = p;
    if (p) _engine()?.at(frame / _composition.frameRate);
    // At 1x the engine owns the clock; at slow/fast preview rates TimelinePane steps frames.
    if (p && (rate - 1.0).abs() < 1e-4) {
      _engine()?.play(true);
    } else if (!p) {
      _engine()?.play(false);
      // The clock can run ahead of a preview that is late with its frames, so on stop it returns to the playhead.
      _engine()?.at(frame / _composition.frameRate);
    }
    _onPlayingChanged();
  }

  /// The frames where sounds strike, as the timeline last computed them for its beats.
  List<int> strikes = const [];

  /// Frame [f], or the playhead when null, written as minutes, seconds and frames.
  String timecode([int? f]) {
    final v = f ?? frame,
        s = v ~/ _composition.frameRate,
        fr = v % _composition.frameRate;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}:${fr.toString().padLeft(2, '0')}';
  }

  /// Releases the frame, loop, time-selection, and preview-rate notifiers.
  void dispose() {
    moment.dispose();
    looping.dispose();
    timeSelection.dispose();
    previewRate.dispose();
  }
}
