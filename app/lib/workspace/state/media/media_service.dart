// What the Media shelf asks of the engine: what a file makes, the files the layers use, a file's length and info, and
// placing files, levels and timesheets as layers, and replacing what a layer shows.
import 'dart:async';
import 'dart:convert' show jsonEncode;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:motolii/bridge/engine_paths.dart'
    show findProgram, motoliiDir, pathSeparator;
import 'package:motolii/bridge/motolii.dart' show mediaInfoOf, mediaSecondsOf;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/bridge/motolii_moment.dart';
import 'package:motolii/bridge/motolii_questions.dart';
import 'package:motolii/bridge/motolii_shelves.dart';
import 'package:motolii/bridge/motolii_writes.dart';
import 'package:motolii/storage/disk.dart' show existsFile;
import 'package:motolii/storage/host_platform.dart' show homeFolder;
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show
        envVar,
        keepText,
        listFilesIn,
        makeFolder,
        readJsonList,
        runToolIfThere;
import 'package:motolii/workspace/state/workspace_controller.dart';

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
              !const {
                'behaviour',
                'camera',
                'light',
              }.contains(m.word(l.id, 'kind')))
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
  m.later('together', number: 1);
  final made = <Future<int>>[];
  for (final (i, f) in files.indexed) {
    final asked = Completer<int>();
    ws.after(m.later('add', word: f), (done, why) {
      if (done) return;
      refused(f, why);
      asked.complete(0);
    }, asked.complete);
    if (fits[i]) m.later('fit', layer: -1, word: 'fit');
    if (lengths[i] > 0) {
      m.later(
        'set',
        layer: -1,
        name: 'duration',
        number: lengths[i],
      ); // Applies to the layer just added.
    }
    made.add(asked.future);
  }
  ws.after(m.later('together'));
  Future.wait(made).then((ids) {
    if (!identical(ws.inside, m) || m.isClosed) return;
    final all = [
      for (final i in ids)
        if (i > 0) i,
    ];
    if (all.length > 1 && lengths.every((s) => s > 0)) {
      ws.after(
        m.later('time_align', word: 'stagger ${all.join(' ')}'),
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
  m.later('together', number: 1);
  ws.after(m.later('add', word: drawings.first.$2), (done, why) {
    if (!done) refused(drawings.first.$2, why);
  }, (made) => ws.select(made));
  m.later('fit', layer: -1, word: 'fit');
  m.later(
    'set',
    layer: -1,
    name: 'duration',
    number: (drawings.last.$1 - first + 1) / 24,
  );
  for (final (n, _) in drawings) {
    final at = '${from + (n - first) / 24}';
    m.later('key', layer: -1, name: 'cel', word: at, number: n.toDouble());
    m.later(
      'easing',
      layer: -1,
      name: 'cel',
      number: double.parse(at),
      word: 'hold',
    );
  }
  ws.after(m.later('together'), (_, _) => ws.reread());
}

void placeFileLayer(
  WorkspaceController ws, {
  required String file,
  required String verb,
  required bool fit,
  required double? stillSeconds,
  required (double, double)? cut,
  required void Function(bool done, String why) settled,
}) {
  final m = ws.inside;
  if (m == null) return;
  void place({double? cutLen}) {
    // Re-check that the same engine is still attached after awaiting mediaSecondsOf.
    if (!identical(ws.inside, m)) return;
    final grouped = stillSeconds != null || cut != null || fit;
    if (grouped) {
      m.later(
        'together',
        number: 1,
      ); // Adding, fitting and setting the length are one undo step.
    }
    ws.after(m.later(verb, word: file), settled, (made) => ws.select(made));
    if (fit) m.later('fit', layer: -1, word: 'fit');
    if (stillSeconds case final seconds?) {
      m.later(
        'set',
        layer: -1,
        name: 'duration',
        number: seconds,
      ); // Applies to the layer just added.
    }
    if (cut case (final a, final b)) {
      final len = cutLen ?? 0.0;
      m.later('set', layer: -1, name: 'begin', number: a * len);
      m.later('set', layer: -1, name: 'duration', number: (b - a) * len);
    }
    if (grouped) {
      ws.after(m.later('together'), (_, _) => ws.reread());
    }
  }

  if (cut != null) {
    // Await GStreamer duration before opening a `together` transaction so no undo group spans an async gap.
    mediaSecondsOf(
      m.libPath,
      file,
    ).then((len) => place(cutLen: len), onError: (_, _) => place(cutLen: 0.0));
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
  m.later('together', number: 1);
  for (final column in columns) {
    if (column.drawings case final drawings? when drawings.isNotEmpty) {
      final asked = Completer<int>();
      ws.after(m.later('add', word: drawings.first.$2), (done, why) {
        if (!done) asked.complete(0);
      }, asked.complete);
      m.later('fit', layer: -1, word: 'fit');
      m.later('say', layer: -1, name: 'name', word: column.name);
      m.later('set', layer: -1, name: 'duration', number: frames / 24);
      for (final (f, n) in column.keys) {
        final at = '${from + f / 24}';
        m.later('key', layer: -1, name: 'cel', word: at, number: n.toDouble());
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
  ws.after(m.later('together'), (_, _) => ws.reread());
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
  m.later('together', number: 1);
  for (final (t, w) in all) {
    ws.after(m.later('say', layer: t, name: w, word: file), (done, why) {
      if (!done) refused(why);
    });
  }
  ws.after(m.later('together'), (_, _) => ws.reread());
}

void fillShapeWith(WorkspaceController ws, int shape, String file) {
  final m = ws.inside;
  if (m == null) return;
  ws.after(m.later('say', layer: shape, name: 'fill_media', word: file));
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
  m.later('together', number: 1);
  m.later('say', layer: targetLayer, name: prop, word: file);
  if (prop == 'background_media') {
    m.later('say', layer: targetLayer, name: 'behind', word: 'image');
  } else if (prop == 'hdr_file') {
    m.later('say', layer: targetLayer, name: 'behind', word: 'hdr');
  }
  ws.after(m.later('together'), (_, _) {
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
  ws.after(m.later('say', layer: layer, name: 'file', word: file), (done, why) {
    if (done) {
      ws.reread();
    } else {
      refused(why);
    }
  });
}

/// Extracts the audio stream of video [layerId] into a standalone `.m4a` audio layer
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
  final start = m.value(layerId, 'start', 0) ?? 0.0;
  final begin = m.value(layerId, 'begin', 0) ?? 0.0;
  final duration = m.value(layerId, 'duration', 0) ?? -1.0;
  final speed = m.value(layerId, 'speed', 0) ?? 1.0;
  final volume = m.value(layerId, 'volume', 0) ?? 1.0;
  final audioFx = m.word(layerId, 'audio_fx');
  // Prefer full system ffmpeg (e.g. Homebrew) over the stripped LGPL tile-helper build
  // which lacks MP4/M4A muxers and software AAC encoding.
  final searchPath = [
    envVar('PATH') ?? '',
    '/opt/homebrew/bin',
    '/usr/local/bin',
    '/usr/bin',
    '$motoliiDir/third_party/ffmpeg_lgpl/bin',
  ].where((s) => s.isNotEmpty).join(pathSeparator);
  final bin = findProgram('ffmpeg', searchPath);
  if (bin.isEmpty) {
    ws.notice = 'ffmpeg not found — cannot detach audio';
    return;
  }
  final outDir = '$homeFolder/.motolii/detached_audio';
  final safeStem = name
      .replaceAll(RegExp(r'[^\w\-ぁ-んァ-ヶ一-龠]+'), '_')
      .replaceAll(RegExp(r'_+'), '_');
  final stamp = DateTime.now().millisecondsSinceEpoch;
  final base = '$outDir/${safeStem.isEmpty ? 'audio' : safeStem}_$stamp';
  final m4aPath = '$base.m4a';
  final wavPath = '$base.wav';
  ws.notice = 'Detaching audio from $name…';
  String? extracted;
  try {
    extracted = await Isolate.run<String?>(() {
      makeFolder(outDir);
      final fast = runToolIfThere(bin, [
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
      ]);
      if (fast != null && fast.exitCode == 0) return m4aPath;
      final aac = runToolIfThere(bin, [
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
      ]);
      if (aac != null && aac.exitCode == 0) return m4aPath;
      final wav = runToolIfThere(bin, [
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
      ]);
      if (wav != null && wav.exitCode == 0) return wavPath;
      return null;
    });
  } catch (_) {
    extracted = null;
  }
  if (!identical(ws.inside, m) || m.isClosed) return;
  if (extracted == null) {
    ws.notice = 'No audio track found in $name';
    return;
  }
  final outPath = extracted;
  m.later('together', number: 1);
  ws.after(m.later('add', word: outPath), (_, _) {}, (made) => ws.select(made));
  m.later('say', layer: -1, name: 'name', word: '$name Audio');
  m.later('set', layer: -1, name: 'start', number: start);
  if (begin > 0) m.later('set', layer: -1, name: 'begin', number: begin);
  if (duration > 0) {
    m.later('set', layer: -1, name: 'duration', number: duration);
  }
  if ((speed - 1.0).abs() > 1e-4) {
    m.later('set', layer: -1, name: 'speed', number: speed);
  }
  m.later(
    'set',
    layer: -1,
    name: 'volume',
    number: volume > 0.01 ? volume : 1.0,
  );
  if (audioFx.isNotEmpty) {
    m.later('say', layer: -1, name: 'audio_fx', word: audioFx);
  }
  m.later('set', layer: layerId, name: 'volume', number: 0.0);
  ws.after(m.later('together'), (_, _) {
    ws.reread();
    ws.notice = 'Detached audio: $name Audio';
  });
}

String _resolveFfmpegBin() {
  final searchPath = [
    envVar('PATH') ?? '',
    '/opt/homebrew/bin',
    '/usr/local/bin',
    '/usr/bin',
    '$motoliiDir/third_party/ffmpeg_lgpl/bin',
  ].where((s) => s.isNotEmpty).join(pathSeparator);
  return findProgram('ffmpeg', searchPath);
}

String _mediaCacheKey(String file) =>
    file.hashCode.toUnsigned(32).toRadixString(16).padLeft(8, '0');

final _waveCache = <String, List<double>>{};
final _waveInFlight = <String, Future<List<double>>>{};
final _waveQueue = <(String, Completer<List<double>>)>[];
int _waveRunning = 0;

/// Returns 48 normalized waveform peak bars (0..1) for an audio [file],
/// cached on disk and extracted off-thread with concurrency capped at 2.
Future<List<double>> mediaWaveformPeaks(String file) {
  if (_waveCache[file] case final hit?) return Future.value(hit);
  if (_waveInFlight[file] case final pend?) return pend;
  final c = Completer<List<double>>();
  _waveInFlight[file] = c.future;
  _waveQueue.add((file, c));
  _pumpWaveQueue();
  return c.future;
}

void _pumpWaveQueue() {
  while (_waveRunning < 2 && _waveQueue.isNotEmpty) {
    final (file, comp) = _waveQueue.removeLast();
    _waveRunning++;
    final bin = _resolveFfmpegBin();
    final cachePath =
        '$homeFolder/.motolii/media_waveforms/${_mediaCacheKey(file)}.json';
    Isolate.run<List<double>>(() {
          if (existsFile(cachePath)) {
            final raw = readJsonList(cachePath);
            if (raw.isNotEmpty) {
              return [
                for (final v in raw) (v as num).toDouble().clamp(0.0, 1.0),
              ];
            }
          }
          if (bin.isEmpty) return const [];
          final run = runToolIfThere(bin, [
            '-hide_banner',
            '-loglevel',
            'error',
            '-i',
            file,
            '-t',
            '180',
            '-ac',
            '1',
            '-ar',
            '2000',
            '-f',
            's16le',
            '-',
          ], raw: true);
          if (run == null || run.exitCode != 0 || run.bytes.length < 4) {
            return const [];
          }
          final data = ByteData.sublistView(Uint8List.fromList(run.bytes));
          final samples = run.bytes.length ~/ 2;
          const bars = 48;
          final step = math.max(1, samples ~/ bars);
          final rawBars = List<double>.filled(bars, 0.0);
          var maxPeak = 0.001;
          for (var b = 0; b < bars; b++) {
            final start = b * step;
            final end = math.min(samples, start + step);
            var peak = 0.0;
            for (var i = start; i < end; i++) {
              final v = data.getInt16(i * 2, Endian.little).abs() / 32768.0;
              if (v > peak) peak = v;
            }
            rawBars[b] = peak;
            if (peak > maxPeak) maxPeak = peak;
          }
          final norm = [
            for (final v in rawBars)
              double.parse((v / maxPeak).clamp(0.05, 1.0).toStringAsFixed(3)),
          ];
          keepText(cachePath, jsonEncode(norm));
          return norm;
        })
        .then(
          (peaks) {
            _waveCache[file] = peaks;
            _waveInFlight.remove(file);
            comp.complete(peaks);
          },
          onError: (_, _) {
            _waveCache[file] = const [];
            _waveInFlight.remove(file);
            comp.complete(const []);
          },
        )
        .whenComplete(() {
          _waveRunning--;
          _pumpWaveQueue();
        });
  }
}

final _videoLoopCache = <String, List<String>>{};
final _videoLoopInFlight = <String, Future<List<String>>>{};
final _videoLoopQueue = <(String, Completer<List<String>>)>[];
int _videoLoopRunning = 0;

/// Extracts and caches a smooth 16-frame 10 fps opening preview strip for video [file]
/// so Media previews play real continuous motion instead of choppy 2 fps jump-cuts.
Future<List<String>> mediaVideoLoopFrames(String file) {
  if (_videoLoopCache[file] case final hit?) return Future.value(hit);
  if (_videoLoopInFlight[file] case final pend?) return pend;
  final c = Completer<List<String>>();
  _videoLoopInFlight[file] = c.future;
  _videoLoopQueue.add((file, c));
  _pumpVideoLoopQueue();
  return c.future;
}

void _pumpVideoLoopQueue() {
  while (_videoLoopRunning < 1 && _videoLoopQueue.isNotEmpty) {
    final (file, comp) = _videoLoopQueue.removeLast();
    _videoLoopRunning++;
    final bin = _resolveFfmpegBin();
    final dir = '$homeFolder/.motolii/media_previews/${_mediaCacheKey(file)}';
    Isolate.run<List<String>>(() {
          final existing = listFilesIn(dir)
              .where((p) => p.endsWith('.jpg'))
              .toList();
          if (existing.length >= 6) return existing;
          if (bin.isEmpty) return const [];
          makeFolder(dir);
          final run = runToolIfThere(bin, [
            '-hide_banner',
            '-loglevel',
            'error',
            '-y',
            '-ss',
            '0',
            '-t',
            '1.6',
            '-i',
            file,
            '-vf',
            'fps=10,scale=240:-2',
            '-frames:v',
            '16',
            '-q:v',
            '6',
            '$dir/f_%02d.jpg',
          ]);
          if (run == null || run.exitCode != 0) return const [];
          return listFilesIn(dir).where((p) => p.endsWith('.jpg')).toList();
        })
        .then(
          (frames) {
            _videoLoopCache[file] = frames;
            _videoLoopInFlight.remove(file);
            comp.complete(frames);
          },
          onError: (_, _) {
            _videoLoopCache[file] = const [];
            _videoLoopInFlight.remove(file);
            comp.complete(const []);
          },
        )
        .whenComplete(() {
          _videoLoopRunning--;
          _pumpVideoLoopQueue();
        });
  }
}
