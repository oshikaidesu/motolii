// What the Media shelf asks of the engine: what a file makes, the files the layers use, a file's length and info, and
// placing files, levels and timesheets as layers, and replacing what a layer shows.
import 'dart:async';
import 'dart:developer' as developer;

import 'package:motolii/bridge/motolii.dart' show mediaInfoOf, mediaSecondsOf;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/io/host_platform.dart' show userHomeFolder;
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show makeFolder, runToolAsync;
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart'
    show drawnTime;
import 'package:motolii/workspace/state/media/media_preview_cache.dart'
    show resolveFfmpegBin;
import 'package:motolii/workspace/state/workspace_controller.dart';

export 'package:motolii/workspace/state/media/media_preview_cache.dart'
    show
        VideoPreviewSprite,
        WaveformEnvelope,
        computeWaveformFromPcm,
        configureMediaPreviewForTest,
        mediaPreviewCacheKey,
        mediaVideoPreviewSprite,
        mediaWaveformEnvelope,
        resetMediaPreviewCachesForTest,
        resolveFfmpegBin;

typedef SheetColumn = ({
  String name,
  List<(int, int)> keys,
  List<(int, String)>? drawings,
});

String mediaKindOf(WorkspaceController ws, String file) =>
    ws.inside?.kindOf(file) ?? '';

Future<String?> mediaThumbnail(
  WorkspaceController ws,
  String film,
  int step,
  int steps,
) => ws.inside?.thumbnailAt(film, step, steps) ?? Future.value(null);

Future<String> mediaInfoFor(WorkspaceController ws, String file) {
  final m = ws.inside;
  return m == null ? Future.value('') : mediaInfoOf(m.libPath, file);
}

Future<double> mediaLengthOf(WorkspaceController ws, String file) {
  final m = ws.inside;
  return m == null ? Future.value(0.0) : mediaSecondsOf(m.libPath, file);
}

Future<List<double>> mediaLengthsOf(
  WorkspaceController ws,
  List<String> files,
) => Future.wait([for (final f in files) mediaLengthOf(ws, f)]);

Map<String, int> filesOfLayers(WorkspaceController ws) {
  final m = ws.inside;
  if (m == null) return const {};
  return {
    for (final l in ws.layers.reversed)
      if (m.word(l.id, 'file') case final f
          when f.isNotEmpty &&
              !const {'camera', 'light'}.contains(m.word(l.id, 'kind')))
        m.whole(f): l.id,
  };
}

List<(int, String)> layersShowingFileOf(WorkspaceController ws, int shape) {
  final m = ws.inside;
  if (m == null) return const [];
  final file = m.whole(m.word(shape, 'file'));
  return [
    for (final t in m.layers)
      for (final w in const ['file', 'fill_media'])
        if (m.word(t, w) case final f when f.isNotEmpty && m.whole(f) == file)
          (t, w),
  ];
}

void layFilesInOrder(
  WorkspaceController ws,
  List<String> files,
  List<double> lengths,
  List<bool> fits, {
  required void Function(String file, String why) refused,
  required void Function(List<int> placed) placed,
}) {
  final m = ws.inside;
  if (m == null || files.isEmpty) return;
  m.beginUndoGroup();
  final made = <Future<int>>[];
  for (final (i, f) in files.indexed) {
    final asked = Completer<int>();
    ws.after(m.addLater(word: f), (done, why) {
      if (done) return;
      refused(f, why);
      asked.complete(0);
    }, asked.complete);
    if (fits[i]) m.later('fit', layer: -1, word: 'fit');
    if (lengths[i] > 0) {
      m.setLater(
        -1,
        'duration',
        lengths[i],
      ); // Applies to the layer just added.
    }
    made.add(asked.future);
  }
  ws.after(m.endUndoGroup());
  Future.wait(made).then((ids) {
    if (!identical(ws.inside, m) || m.isClosed) return;
    final all = [
      for (final i in ids)
        if (i > 0) i,
    ];
    if (all.length > 1 && lengths.every((s) => s > 0)) {
      ws.after(
        m.timeAlignLater('stagger ${all.join(' ')}'),
        (_, _) => ws.reread(),
      );
    }
    placed(all);
  });
}

void placeLevel(
  WorkspaceController ws,
  List<(int, String)> drawings,
  double from, {
  required void Function(String file, String why) refused,
}) {
  final m = ws.inside;
  if (m == null || drawings.isEmpty) return;
  final first = drawings.first.$1;
  m.beginUndoGroup();
  ws.after(m.addLater(word: drawings.first.$2), (done, why) {
    if (!done) refused(drawings.first.$2, why);
  }, (made) => ws.select(made));
  m.later('fit', layer: -1, word: 'fit');
  m.setLater(-1, 'duration', (drawings.last.$1 - first + 1) / 24);
  for (final (n, _) in drawings) {
    final at = '${from + (n - first) / 24}';
    m.keyLater(-1, 'cel', word: at, number: n.toDouble());
    m.later(
      'easing',
      layer: -1,
      name: 'cel',
      number: double.parse(at),
      word: 'hold',
    );
  }
  ws.after(m.endUndoGroup(), (_, _) => ws.reread());
}

void placeFileLayer(
  WorkspaceController ws, {
  required String file,
  required String verb,
  required bool fit,
  required double? stillSeconds,
  (double, double)? cut,
  required void Function(bool done, String why) settled,
}) {
  final m = ws.inside;
  if (m == null) return;
  void place({double? cutLen}) {
    // Re-check that the same engine is still attached after awaiting mediaSecondsOf.
    if (!identical(ws.inside, m)) return;
    final grouped = stillSeconds != null || cut != null || fit;
    if (grouped) {
      m.beginUndoGroup(); // Adding, fitting and setting the length are one undo step.
    }
    ws.after(m.later(verb, word: file), settled, (made) => ws.select(made));
    if (fit) m.later('fit', layer: -1, word: 'fit');
    if (stillSeconds case final seconds?) {
      m.setLater(-1, 'duration', seconds); // Applies to the layer just added.
    }
    if (cut case (final a, final b)) {
      final len = cutLen ?? 0.0;
      m.setLater(-1, 'begin', a * len);
      m.setLater(-1, 'duration', (b - a) * len);
    }
    if (grouped) {
      ws.after(m.endUndoGroup(), (_, _) => ws.reread());
    }
  }

  if (cut != null) {
    // Await GStreamer duration before opening a `together` transaction so no undo group spans an async gap.
    mediaSecondsOf(m.libPath, file).then(
      (len) => place(cutLen: len),
      onError: (Object err, StackTrace st) {
        developer.log(
          'mediaSecondsOf failed for $file: $err',
          name: 'motolii.media',
          error: err,
          stackTrace: st,
        );
        place(cutLen: 0.0);
      },
    );
  } else {
    place();
  }
}

Future<List<int>> layOutSheet(
  WorkspaceController ws, {
  required double from,
  required int frames,
  required List<SheetColumn> columns,
}) async {
  final m = ws.inside;
  if (m == null) return const [];
  final made = <Future<int>>[];
  m.beginUndoGroup();
  for (final column in columns) {
    if (column.drawings case final drawings? when drawings.isNotEmpty) {
      final asked = Completer<int>();
      ws.after(m.addLater(word: drawings.first.$2), (done, why) {
        if (!done) asked.complete(0);
      }, asked.complete);
      m.later('fit', layer: -1, word: 'fit');
      m.sayLater(-1, 'name', column.name);
      m.setLater(-1, 'duration', frames / 24);
      for (final (f, n) in column.keys) {
        final at = '${from + f / 24}';
        m.keyLater(-1, 'cel', word: at, number: n.toDouble());
        m.later(
          'easing',
          layer: -1,
          name: 'cel',
          number: double.parse(at),
          word: 'hold',
        );
      }
      made.add(asked.future);
    }
  }
  ws.after(m.endUndoGroup(), (_, _) => ws.reread());
  return [
    for (final i in await Future.wait(made))
      if (i > 0) i,
  ];
}

void replaceSourcesIn(
  WorkspaceController ws,
  List<(int, String)> all,
  String file, {
  required void Function(String why) refused,
}) {
  final m = ws.inside;
  if (m == null) return;
  m.beginUndoGroup();
  for (final (t, w) in all) {
    ws.after(m.sayLater(t, w, file), (done, why) {
      if (!done) refused(why);
    });
  }
  ws.after(m.endUndoGroup(), (_, _) => ws.reread());
}

void fillShapeWith(WorkspaceController ws, int shape, String file) {
  final m = ws.inside;
  if (m == null) return;
  ws.after(m.sayLater(shape, 'fill_media', file));
}

/// Applies a media file to an aimed stage/environment file parameter
/// (`hdr_file` or `background_media`), auto-selecting the matching `behind` mode.
void applyAimedMedia(
  WorkspaceController ws,
  int targetLayer,
  String prop,
  String file,
) {
  final m = ws.inside;
  if (m == null) return;
  m.beginUndoGroup();
  m.sayLater(targetLayer, prop, file);
  if (prop == 'background_media') {
    m.sayLater(targetLayer, 'behind', 'image');
  } else if (prop == 'hdr_file') {
    m.sayLater(targetLayer, 'behind', 'hdr');
  }
  ws.after(m.endUndoGroup(), (_, _) {
    ws.aim = null;
    ws.reread();
  });
}

void replaceLayerSource(
  WorkspaceController ws,
  int layer,
  String file, {
  required void Function(String why) refused,
}) {
  final m = ws.inside;
  if (m == null) return;
  ws.after(m.sayLater(layer, 'file', file), (done, why) {
    if (done) {
      ws.reread();
    } else {
      refused(why);
    }
  });
}

/// Extracts the audio stream of [file] into [outDir] using async ffmpeg (copy -> AAC 192k -> WAV).
/// Returns the written audio path on success, or null when extraction fails.
Future<String?> extractDetachedAudioFile(
  String file, {
  required String outDir,
  required String stem,
  String? ffmpegBin,
}) async {
  final bin = ffmpegBin ?? resolveFfmpegBin();
  if (bin == null) {
    developer.log(
      'ffmpeg not found — cannot detach audio from $file',
      name: 'motolii.media',
    );
    return null;
  }
  makeFolder(outDir);
  final safeStem = stem
      .replaceAll(RegExp(r'[^\w\-ぁ-んァ-ヶ一-龠]+'), '_')
      .replaceAll(RegExp(r'_+'), '_');
  final stamp = DateTime.now().millisecondsSinceEpoch;
  final base = '$outDir/${safeStem.isEmpty ? 'audio' : safeStem}_$stamp';
  final m4aPath = '$base.m4a';
  final wavPath = '$base.wav';
  const timeout = Duration(seconds: 30);

  final errors = <String>[];
  final attempts = <(String, List<String>, String)>[
    (
      'copy',
      [
        '-hide_banner',
        '-loglevel',
        'error',
        '-y',
        '-i',
        file,
        '-vn',
        '-c:a',
        'copy',
        m4aPath,
      ],
      m4aPath,
    ),
    (
      'aac',
      [
        '-hide_banner',
        '-loglevel',
        'error',
        '-y',
        '-i',
        file,
        '-vn',
        '-c:a',
        'aac',
        '-b:a',
        '192k',
        m4aPath,
      ],
      m4aPath,
    ),
    (
      'wav',
      [
        '-hide_banner',
        '-loglevel',
        'error',
        '-y',
        '-i',
        file,
        '-vn',
        '-c:a',
        'pcm_s16le',
        wavPath,
      ],
      wavPath,
    ),
  ];

  for (final (stage, args, outPath) in attempts) {
    final run = await runToolAsync(bin, args, timeout: timeout);
    if (run != null && run.exitCode == 0) return outPath;
    errors.add(
      '$stage(${run?.exitCode}): ${run?.stderr.trim() ?? 'cannot start'}',
    );
  }
  developer.log(
    'detach audio failed for $file: ${errors.join(' | ')}',
    name: 'motolii.media',
  );
  return null;
}

/// Extracts the audio stream of video [layerId] into a standalone `.m4a`/`.wav` audio layer
/// aligned with the video's start/begin/duration/speed/volume/audio_fx, and mutes the video.
Future<void> detachAudioFromLayer(WorkspaceController ws, int layerId) async {
  final m = ws.inside;
  if (m == null || m.isClosed) return;
  final rawFile = m.word(layerId, 'file');
  if (rawFile.isEmpty) return;
  final file = m.whole(rawFile);
  final name = m.word(layerId, 'name').trim().isNotEmpty
      ? m.word(layerId, 'name').trim()
      : file.split('/').last.replaceFirst(RegExp(r'\.[^.]+$'), '');
  final bin = resolveFfmpegBin();
  if (bin == null) {
    ws.notice = 'ffmpeg not found — cannot detach audio';
    return;
  }
  final outDir = '$userHomeFolder/.motolii/detached_audio';
  ws.notice = 'Detaching audio from $name…';
  final extracted = await extractDetachedAudioFile(
    file,
    outDir: outDir,
    stem: name,
    ffmpegBin: bin,
  );
  if (!identical(ws.inside, m) || m.isClosed) return;
  if (extracted == null) {
    ws.notice = 'No audio track found in $name';
    return;
  }
  if (!ws.layers.any((l) => l.id == layerId)) {
    ws.notice = 'Layer removed while detaching audio';
    return;
  }
  // Re-read fresh clip timing & audio properties after the async ffmpeg run.
  final at = drawnTime(ws);
  final curStart = m.value(layerId, 'start', 0) ?? 0.0;
  final curBegin = m.value(layerId, 'begin', 0) ?? 0.0;
  final curDuration = m.value(layerId, 'duration', 0) ?? -1.0;
  final speedTimes = m.keyTimes(layerId, 'speed');
  final speedVals = m.keyValues(layerId, 'speed');
  final speedEasings = [
    for (final kt in speedTimes) m.easingOf(layerId, 'speed', kt),
  ];
  final curSpeed = m.value(layerId, 'speed', at) ?? 1.0;
  final volTimes = m.keyTimes(layerId, 'volume');
  final volVals = m.keyValues(layerId, 'volume');
  final volEasings = [
    for (final kt in volTimes) m.easingOf(layerId, 'volume', kt),
  ];
  final curVolume = m.value(layerId, 'volume', at) ?? 1.0;
  final curAudioFx = m.word(layerId, 'audio_fx');
  final outPath = extracted;
  m.beginUndoGroup();
  ws.after(m.addLater(word: outPath), (_, _) {}, (made) => ws.select(made));
  m.sayLater(-1, 'name', '$name Audio');
  m.setLater(-1, 'start', curStart);
  if (curBegin > 0) m.setLater(-1, 'begin', curBegin);
  if (curDuration > 0) {
    m.setLater(-1, 'duration', curDuration);
  }
  if (speedTimes.isNotEmpty && speedVals.length == speedTimes.length) {
    for (var i = 0; i < speedTimes.length; i++) {
      m.keyLater(-1, 'speed', word: '${speedTimes[i]}', number: speedVals[i]);
      if (speedEasings[i].isNotEmpty) {
        m.later(
          'easing',
          layer: -1,
          name: 'speed',
          number: speedTimes[i],
          word: speedEasings[i],
        );
      }
    }
  } else if ((curSpeed - 1.0).abs() > 1e-4) {
    m.setLater(-1, 'speed', curSpeed);
  }
  if (volTimes.isNotEmpty && volVals.length == volTimes.length) {
    for (var i = 0; i < volTimes.length; i++) {
      m.keyLater(-1, 'volume', word: '${volTimes[i]}', number: volVals[i]);
      if (volEasings[i].isNotEmpty) {
        m.later(
          'easing',
          layer: -1,
          name: 'volume',
          number: volTimes[i],
          word: volEasings[i],
        );
      }
    }
  } else {
    m.setLater(-1, 'volume', curVolume > 0.01 ? curVolume : 1.0);
  }
  if (curAudioFx.isNotEmpty) {
    m.sayLater(-1, 'audio_fx', curAudioFx);
  }
  m.setLater(layerId, 'volume', 0.0);
  ws.after(m.endUndoGroup(), (_, _) {
    ws.reread();
    ws.notice = 'Detached audio: $name Audio';
  });
}
