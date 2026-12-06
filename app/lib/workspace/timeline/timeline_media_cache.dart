// What the timeline's rows show of their media, requested from the engine once and kept: the beats of the layers'
// sound, a video's frames, an image's thumbnail, a sound's waveform and the length of a video file.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/widgets.dart'
    show ChangeNotifier, VoidCallback, WidgetsBinding;

import 'package:motolii/storage/media_cache_files.dart';
import 'package:motolii/workspace/state/document/document_reads.dart'
    show isConnected;
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/layers/layer_reads.dart'
    show layerValue;
import 'package:motolii/workspace/state/timeline/timeline_service.dart'
    as timeline_service;
import 'package:motolii/workspace/state/workspace_controller.dart';

typedef _WaveKey = (String, double, double, int, int, int);

/// The media the timeline has read for its rows, kept until the layer's media signature changes.
/// Each getter answers at once with what is known and asks the engine for what is missing. The engine answers on
/// another isolate, and the listeners are notified when an answer has been stored. After [dispose] late answers are
/// dropped.
class TimelineMediaCache extends ChangeNotifier {
  // Audio beats keyed by active audio/video layers' media & beats signature so unrelated edits never re-query.
  (List<Object>, List<int>)? _beats;
  List<Object>? _beatsAsked;
  // Video bar thumbnails & image previews keyed by layer media attributes.
  final _frames = <int, (Object, List<ui.Image>?)>{};
  final _framesAsked = <int, Object>{};
  // Per-layer waveforms keyed by (file, begin, speed, inF, outF, fps).
  final _waves = <int, (_WaveKey, List<double>?)>{};
  final _asked = <(int, String)>{};
  final _waveAsked = <int, _WaveKey>{};
  // The length of each video file in seconds; 0 while it is being read.
  final _filmSeconds = <String, double>{};

  bool _disposed = false;

  // Applies [change] and notifies the listeners, unless the timeline that owned this cache is gone.
  void _set(VoidCallback change) {
    if (_disposed) return;
    change();
    notifyListeners();
  }

  // Replaces any cached images for [id], disposing old GPU textures so overwritten, pruned, or late-arriving frames never leak.
  void _putFrames(int id, (Object, List<ui.Image>?) next) {
    if (_disposed || _framesAsked[id] != next.$1) {
      if (next.$2 case final imgs?) {
        for (final img in imgs) {
          img.dispose();
        }
      }
      return;
    }
    final prev = _frames[id]?.$2;
    _frames[id] = next;
    notifyListeners();
    if (prev != null && !identical(prev, next.$2)) {
      // Dispose old GPU textures after the next frame finishes painting with the new list.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final img in prev) {
          img.dispose();
        }
      });
    }
  }

  /// Disposes cached GPU frames and clears stale wave/request entries for layers no longer in [activeLayerIds].
  void prune(Set<int> activeLayerIds) {
    final stale = <int>[
      for (final id in _frames.keys)
        if (!activeLayerIds.contains(id)) id,
    ];
    for (final id in stale) {
      if (_frames.remove(id)?.$2 case final imgs?) {
        for (final img in imgs) {
          img.dispose();
        }
      }
    }
    _framesAsked.removeWhere((id, _) => !activeLayerIds.contains(id));
    _waves.removeWhere((id, _) => !activeLayerIds.contains(id));
    _waveAsked.removeWhere((id, _) => !activeLayerIds.contains(id));
    _asked.removeWhere((entry) => !activeLayerIds.contains(entry.$1));
  }

  @visibleForTesting
  void seedFramesForTest(int id, Object key, List<ui.Image> images) {
    _framesAsked[id] = key;
    _frames[id] = (key, images);
  }

  @visibleForTesting
  int get cachedFrameLayerCount => _frames.length;

  @visibleForTesting
  int get cachedWaveLayerCount => _waves.length;

  @override
  void dispose() {
    _disposed = true;
    for (final entry in _frames.values) {
      if (entry.$2 case final imgs?) {
        for (final img in imgs) {
          img.dispose();
        }
      }
    }
    _frames.clear();
    _framesAsked.clear();
    _waves.clear();
    _waveAsked.clear();
    _asked.clear();
    super.dispose();
  }

  /// Frames of the audio beats of every layer that has them, recomputed only when an audio/video layer's beat signature changes.
  List<int> beatsOf(WorkspaceController ws) {
    if (!isConnected(ws)) return const [];
    final fps = ws.composition.frameRate;
    final targets = <(int, double)>[];
    final sig = <Object>[fps];
    for (final l in ws.layers) {
      final media = l.media;
      if (media == null || media.still) continue;
      final rise = layerValue(ws, l.id, 'beats', 0) ?? 0;
      if (rise <= 0) continue;
      final hasWave = waveOf(ws, l) != null;
      sig.add((
        l.id,
        media.file,
        media.begin,
        media.speed,
        l.inF,
        l.outF,
        rise,
        hasWave,
      ));
      if (hasWave) targets.add((l.id, rise));
    }
    if (_beats case (final s, final b) when listEquals(s, sig)) return b;
    if (_beatsAsked case final s? when listEquals(s, sig)) {
      return _beats?.$2 ?? const [];
    }
    if (targets.isEmpty) {
      _beatsAsked = sig;
      _beats = (sig, ws.strikes = const []);
      return const [];
    }
    _beatsAsked = sig;
    final asks = [
      for (final (id, rise) in targets)
        timeline_service.strikesOf(ws, id, rise),
    ];
    Future.wait(asks)
        .then((all) {
          if (!listEquals(_beatsAsked, sig)) return;
          _set(
            () => _beats = (
              sig,
              ws.strikes = [
                for (final s in all)
                  for (final at in s) (at * fps).round(),
              ],
            ),
          );
        })
        .catchError((Object _) {
          if (listEquals(_beatsAsked, sig)) _beatsAsked = null;
        });
    return _beats?.$2 ?? const [];
  }

  /// A few frames to draw along a video layer's bar, or the thumbnail of an image layer; null if there are none.
  List<ui.Image>? framesOf(WorkspaceController ws, Layer l) {
    final media = l.media;
    if (!isConnected(ws) || media == null) return null;
    if (media.still) return _stillOf(media.file, l.id);
    final (:file, :begin, :speed, still: _) = media;
    final fps = ws.composition.frameRate;
    final key = (file, begin, speed, l.inF, l.outF, fps);
    if (_frames[l.id] case (final k, final f) when k == key) return f;
    if (_framesAsked[l.id] != key) {
      _framesAsked[l.id] = key;
      const n = 6;
      final lasts = (l.outF - l.inF) / fps;
      final seconds = [
        for (var i = 0; i < n; i++)
          begin +
              (speed < 0
                      ? lasts - (i + .5) / n * lasts
                      : (i + .5) / n * lasts) *
                  speed.abs(),
      ];
      Future.wait([
            for (final s in seconds) timeline_service.videoFrame(ws, file, s),
          ])
          .then((pngs) async {
            // No frames could be read: the file has sound only.
            if (pngs.any((p) => p == null)) {
              return _putFrames(l.id, (key, null));
            }
            final read = <ui.Image>[];
            try {
              for (final p in pngs) {
                final bytes = await readImage(p!);
                if (_disposed || _framesAsked[l.id] != key) {
                  for (final img in read) {
                    img.dispose();
                  }
                  return;
                }
                final codec = await ui.instantiateImageCodec(bytes);
                try {
                  read.add((await codec.getNextFrame()).image);
                } finally {
                  codec.dispose();
                }
              }
              _putFrames(l.id, (key, read));
            } catch (_) {
              for (final img in read) {
                img.dispose();
              }
              _putFrames(l.id, (key, null));
            }
          })
          .catchError((Object _) {
            if (_framesAsked[l.id] == key) _framesAsked.remove(l.id);
          });
    }
    return _frames[l.id]?.$2;
  }

  /// The image of an image layer, decoded once at a small height and repeated along the bar
  /// (see docs/design/alight_motion_ui.md). Null if Flutter cannot decode the file.
  List<ui.Image>? _stillOf(String file, int id) {
    if (_frames[id] case (final k, final f) when k == file) return f;
    if (_framesAsked[id] != file) {
      _framesAsked[id] = file;
      () async {
        ui.Codec? codec;
        try {
          codec = await ui.instantiateImageCodec(
            await readImage(file),
            targetHeight: 48,
          );
          final read = (await codec.getNextFrame()).image;
          _putFrames(id, (file, [read]));
        } catch (_) {
          _putFrames(id, (file, null));
        } finally {
          codec?.dispose();
        }
      }();
    }
    return _frames[id]?.$2;
  }

  /// The loudness of a video layer's sound over its bar, or null while it is unknown or the layer has no sound.
  List<double>? waveOf(WorkspaceController ws, Layer l) {
    if (!isConnected(ws)) return null;
    final t = l.id;
    final media = l.media;
    if (media == null || media.still) return null;
    final fps = ws.composition.frameRate;
    final key = (media.file, media.begin, media.speed, l.inF, l.outF, fps);
    final had = _waves[l.id];
    if (had case (final k, final w) when k == key) {
      return w;
    }
    if (_waveAsked[l.id] != key) {
      // The engine answers on another isolate; the waveform is drawn on the bar when the answer arrives.
      _waveAsked[l.id] = key;
      final samples = math.max(1, l.outF - l.inF);
      timeline_service
          .loudnessOver(ws, t, l.inF / fps, l.outF / fps, samples)
          .then((w) {
            if (_disposed || _waveAsked[l.id] != key) return;
            if (w == null) {
              if (_asked.add((l.id, media.file))) {
                timeline_service
                    .loudnessOf(ws, t)
                    .then((_) {
                      if (_disposed || !_asked.contains((l.id, media.file))) {
                        return;
                      }
                      _set(
                        () => (
                          _waveAsked.remove(l.id),
                          _beats = null,
                          _beatsAsked = null,
                        ),
                      );
                    })
                    .catchError((Object _) {
                      _asked.remove((l.id, media.file));
                      if (_waveAsked[l.id] == key) _waveAsked.remove(l.id);
                    });
              }
              return;
            }
            _set(
              () => (
                _waves[l.id] = (key, w.isEmpty ? null : w),
                _beats = null,
                _beatsAsked = null,
              ),
            );
          })
          .catchError((Object _) {
            if (_waveAsked[l.id] == key) _waveAsked.remove(l.id);
          });
    }
    return had?.$2;
  }

  /// The length of the video [file] in seconds: null the first time it is asked for, 0 until it has been read.
  double? secondsOf(WorkspaceController ws, String file) {
    final seconds = _filmSeconds[file];
    if (seconds == null) {
      _filmSeconds[file] = 0;
      timeline_service
          .filmSeconds(ws, file)
          .then((s) => _set(() => _filmSeconds[file] = s))
          .catchError((Object _) {
            _filmSeconds.remove(file);
          });
    }
    return seconds;
  }
}
