// Off-thread audio waveform envelopes and single-sheet video preview sprites cached on disk.
import 'dart:async';
import 'dart:convert' show jsonEncode, utf8;
import 'dart:developer' as developer;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:motolii/bridge/engine_paths.dart'
    show motoliiDir, pathSeparator;
import 'package:motolii/storage/io/bounded_map.dart' show putBounded;
import 'package:motolii/storage/io/disk.dart' show existsFile, existsFolder;
import 'package:motolii/storage/io/host_platform.dart'
    show resolveProgramPath, userCacheFolder;
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show
        envVar,
        fileStatBrief,
        keepText,
        makeFolder,
        pruneCacheEntries,
        readBytesAt,
        readJsonFile,
        removeFolder,
        replaceFolderAtomically,
        runToolAsync;

/// Normalized 64-bin audio amplitude envelope (peak outer + RMS inner, 0..1).
typedef WaveformEnvelope = ({List<double> peaks, List<double> rms});

/// Single-image tiled video preview sprite sheet and its frame geometry.
typedef VideoPreviewSprite = ({
  String path,
  int cols,
  int rows,
  int frameCount,
  int frameWidth,
  int frameHeight,
  double fps,
});

const _spriteCols = 8;
const _spriteRows = 6;
const _spriteMaxFrames = _spriteCols * _spriteRows;
const _spriteFps = 16.0;
const _maxConcurrent = 2;

String? _testCacheRoot;
String? Function()? _testFfmpegResolver;

/// Overrides cache root and/or ffmpeg lookup in tests.
void configureMediaPreviewForTest({
  String? cacheRoot,
  String? Function()? resolveFfmpeg,
}) {
  _testCacheRoot = cacheRoot;
  _testFfmpegResolver = resolveFfmpeg;
}

/// Clears in-memory preview caches and optionally resets test overrides.
void resetMediaPreviewCachesForTest({bool clearOverrides = false}) {
  _waveLoader.clear();
  _spriteLoader.clear();
  _waveWrites = 0;
  _spriteWrites = 0;
  if (clearOverrides) {
    _testCacheRoot = null;
    _testFfmpegResolver = null;
  }
}

String get _cacheRoot => _testCacheRoot ?? userCacheFolder;
String get _waveDir => '$_cacheRoot/media_waveforms';
String get _previewDir => '$_cacheRoot/media_previews';

/// Resolves an executable `ffmpeg` path: bundled LGPL build first, then PATH and common system bins.
String? resolveFfmpegBin() {
  if (_testFfmpegResolver case final custom?) return custom();
  final bundledDir = '$motoliiDir/third_party/ffmpeg_lgpl/bin';
  final pathEnv = [
    bundledDir,
    envVar('PATH') ?? '',
  ].where((s) => s.isNotEmpty).join(pathSeparator);
  return resolveProgramPath(
    'ffmpeg',
    pathEnv: pathEnv,
    fallbacks: const ['/opt/homebrew/bin', '/usr/local/bin', '/usr/bin'],
  );
}

/// Deterministic 24-hex cache key derived from schema, path, file size, and mtime.
String mediaPreviewCacheKey(
  String schema,
  String file, {
  ({int size, int mtimeMicros})? stat,
}) {
  final s = stat ?? fileStatBrief(file) ?? (size: 0, mtimeMicros: 0);
  final digest = sha256.convert(
    utf8.encode('$schema|$file|${s.size}|${s.mtimeMicros}'),
  );
  return digest.toString().substring(0, 24);
}

/// Pure top-level PCM s16le mono -> normalized (peaks, rms) waveform envelope.
/// Safe to pass directly to [Isolate.run] with zero captured closures.
WaveformEnvelope computeWaveformFromPcm(Uint8List pcmBytes, {int bars = 64}) {
  final samples = pcmBytes.length ~/ 2;
  if (samples <= 0 || bars <= 0) {
    return const (peaks: <double>[], rms: <double>[]);
  }
  final data = ByteData.sublistView(pcmBytes);
  final rawPeaks = List<double>.filled(bars, 0.0);
  final rawRms = List<double>.filled(bars, 0.0);

  for (var b = 0; b < bars; b++) {
    var start = (b * samples) ~/ bars;
    var end = ((b + 1) * samples) ~/ bars;
    if (end <= start) {
      start = math.min(start, samples - 1);
      end = start + 1;
    }
    var peak = 0.0;
    var sumSq = 0.0;
    for (var i = start; i < end; i++) {
      final v = data.getInt16(i * 2, Endian.little).abs() / 32768.0;
      if (v > peak) peak = v;
      sumSq += v * v;
    }
    rawPeaks[b] = peak;
    rawRms[b] = math.sqrt(sumSq / (end - start));
  }

  final sorted = List<double>.from(rawPeaks)..sort();
  final maxPeak = sorted.last;
  if (maxPeak < 1e-5) {
    return (
      peaks: List<double>.filled(bars, 0.0),
      rms: List<double>.filled(bars, 0.0),
    );
  }
  final p98 = sorted[((bars - 1) * 0.98).round()];
  final scale = p98 > 1e-4 ? p98 : maxPeak;

  double compress(double v) {
    final norm = (v / scale).clamp(0.0, 1.0);
    final curved = math.pow(norm, 0.72).toDouble();
    return double.parse(curved.toStringAsFixed(3));
  }

  final peaks = [for (final v in rawPeaks) compress(v)];
  final rms = [
    for (var i = 0; i < bars; i++) math.min(peaks[i], compress(rawRms[i])),
  ];
  return (peaks: peaks, rms: rms);
}

class _AsyncCacheQueue<T> {
  _AsyncCacheQueue({
    required this.tag,
    required this.emptyValue,
    required this.shouldCache,
    required this.compute,
    this.isHitValid,
  });

  final String tag;
  final T emptyValue;
  final bool Function(T value) shouldCache;
  final Future<T> Function(String file, String key) compute;
  final bool Function(T value)? isHitValid;

  static const _maxCacheEntries = 256;
  final _cache = <String, T>{};
  final _inFlight = <String, Future<T>>{};
  final _queue = <(({String file, String key}), Completer<T>)>[];
  int _running = 0;

  void _putCache(String key, T value) {
    putBounded(
      _cache,
      key,
      value,
      maxEntries: _maxCacheEntries,
      refreshOrder: true,
    );
  }

  void clear() {
    _cache.clear();
    _inFlight.clear();
    for (final (_, c) in _queue) {
      if (!c.isCompleted) c.complete(emptyValue);
    }
    _queue.clear();
  }

  Future<T> fetch(String prefix, String file) {
    final stat = fileStatBrief(file);
    if (stat == null) {
      developer.log(
        '$tag skipped (file missing): $file',
        name: 'motolii.media',
      );
      return Future.value(emptyValue);
    }
    final key = mediaPreviewCacheKey(prefix, file, stat: stat);
    if (_cache[key] case final hit? when (isHitValid?.call(hit) ?? true)) {
      // Touch entry for LRU recency.
      _cache.remove(key);
      _cache[key] = hit;
      return Future.value(hit);
    }
    if (_inFlight[key] case final pend?) return pend;
    final c = Completer<T>();
    _inFlight[key] = c.future;
    _queue.add(((file: file, key: key), c));
    _pump();
    return c.future;
  }

  void _pump() {
    while (_running < _maxConcurrent && _queue.isNotEmpty) {
      final (job, comp) = _queue.removeLast();
      _running++;
      unawaited(
        compute(job.file, job.key)
            .then((value) {
              if (shouldCache(value)) _putCache(job.key, value);
              _inFlight.remove(job.key);
              if (!comp.isCompleted) comp.complete(value);
            })
            .catchError((Object error, StackTrace stack) {
              developer.log(
                '$tag job failed for ${job.file}: $error',
                name: 'motolii.media',
                error: error,
                stackTrace: stack,
              );
              _inFlight.remove(job.key);
              if (!comp.isCompleted) comp.complete(emptyValue);
            })
            .whenComplete(() {
              _running--;
              _pump();
            }),
      );
    }
  }
}

final _waveLoader = _AsyncCacheQueue<WaveformEnvelope>(
  tag: 'waveform',
  emptyValue: const (peaks: <double>[], rms: <double>[]),
  shouldCache: (env) => env.peaks.isNotEmpty,
  compute: _computeWaveJob,
);
int _waveWrites = 0;

/// Returns a cached 64-bin `(peaks, rms)` envelope for audio [file].
Future<WaveformEnvelope> mediaWaveformEnvelope(String file) =>
    _waveLoader.fetch('wave_v2', file);

WaveformEnvelope? _readWaveDisk(String cachePath) {
  if (!existsFile(cachePath)) return null;
  final raw = readJsonFile(cachePath);
  if (raw is Map) {
    final rawPeaks = raw['peaks'];
    final rawRms = raw['rms'];
    if (rawPeaks is List &&
        rawPeaks.isNotEmpty &&
        rawRms is List &&
        rawRms.length == rawPeaks.length) {
      return (
        peaks: [
          for (final v in rawPeaks) (v as num).toDouble().clamp(0.0, 1.0),
        ],
        rms: [for (final v in rawRms) (v as num).toDouble().clamp(0.0, 1.0)],
      );
    }
  }
  return null;
}

Future<WaveformEnvelope> _computeWaveJob(String file, String key) async {
  final cachePath = '$_waveDir/$key.json';
  if (_readWaveDisk(cachePath) case final cached?) {
    return cached;
  }
  final bin = resolveFfmpegBin();
  if (bin == null) {
    developer.log(
      'ffmpeg not found for waveform: $file',
      name: 'motolii.media',
    );
    return const (peaks: <double>[], rms: <double>[]);
  }
  final run = await runToolAsync(
    bin,
    [
      '-hide_banner',
      '-loglevel',
      'error',
      '-i',
      file,
      '-vn',
      '-sn',
      '-dn',
      '-t',
      '120',
      '-ac',
      '1',
      '-ar',
      '2000',
      '-f',
      's16le',
      '-',
    ],
    raw: true,
    timeout: const Duration(seconds: 15),
    maxStdoutBytes: 1024 * 1024,
  );
  if (run == null || run.exitCode != 0 || run.bytes.length < 2) {
    developer.log(
      'ffmpeg waveform failed (${run?.exitCode}) for $file: ${run?.stderr ?? 'cannot start'}',
      name: 'motolii.media',
    );
    return const (peaks: <double>[], rms: <double>[]);
  }
  final pcm = Uint8List.fromList(run.bytes);
  final env = await Isolate.run(() => computeWaveformFromPcm(pcm));
  if (env.peaks.isEmpty) return env;
  keepText(cachePath, jsonEncode({'v': 2, 'peaks': env.peaks, 'rms': env.rms}));
  if ((++_waveWrites) % 20 == 1) {
    pruneCacheEntries(_waveDir);
  }
  return env;
}

final _spriteLoader = _AsyncCacheQueue<VideoPreviewSprite?>(
  tag: 'sprite',
  emptyValue: null,
  shouldCache: (sprite) => sprite != null,
  isHitValid: (hit) => hit != null && existsFile(hit.path),
  compute: _computeSpriteJob,
);
int _spriteWrites = 0;

/// Extracts and caches a single 8x6 JPEG sprite sheet (up to 3s @ 16fps) for video [file].
Future<VideoPreviewSprite?> mediaVideoPreviewSprite(String file) =>
    _spriteLoader.fetch('sprite_v1', file);

bool _hasJpegHeader(String path) {
  final head = readBytesAt(path, 0, 2);
  return head != null && head.length == 2 && head[0] == 0xFF && head[1] == 0xD8;
}

VideoPreviewSprite? _readSpriteDisk(String targetDir) {
  final spritePath = '$targetDir/sprite.jpg';
  final metaPath = '$targetDir/meta.json';
  if (!existsFile(spritePath) || !existsFile(metaPath)) return null;
  if (!_hasJpegHeader(spritePath)) return null;
  final raw = readJsonFile(metaPath);
  if (raw is! Map) return null;
  final cols = (raw['cols'] as num?)?.toInt() ?? 0;
  final rows = (raw['rows'] as num?)?.toInt() ?? 0;
  final frameCount = (raw['frameCount'] as num?)?.toInt() ?? 0;
  final frameWidth = (raw['frameWidth'] as num?)?.toInt() ?? 0;
  final frameHeight = (raw['frameHeight'] as num?)?.toInt() ?? 0;
  final fps = (raw['fps'] as num?)?.toDouble() ?? 0.0;
  if (cols <= 0 ||
      rows <= 0 ||
      frameCount < 1 ||
      frameCount > cols * rows ||
      frameWidth <= 0 ||
      frameHeight <= 0 ||
      fps <= 0) {
    return null;
  }
  return (
    path: spritePath,
    cols: cols,
    rows: rows,
    frameCount: frameCount,
    frameWidth: frameWidth,
    frameHeight: frameHeight,
    fps: fps,
  );
}

final _showinfoPattern = RegExp(
  r'Parsed_showinfo[^\n]*?\bn:\s*(\d+)[^\n]*?\bs:(\d+)x(\d+)',
);

({int frameCount, int frameWidth, int frameHeight})? _parseShowinfo(
  String stderr,
) {
  var maxN = -1;
  var width = 0;
  var height = 0;
  for (final m in _showinfoPattern.allMatches(stderr)) {
    final n = int.tryParse(m.group(1) ?? '');
    final w = int.tryParse(m.group(2) ?? '');
    final h = int.tryParse(m.group(3) ?? '');
    if (n != null && n > maxN) maxN = n;
    if (w != null && h != null && w > 0 && h > 0) {
      width = w;
      height = h;
    }
  }
  if (maxN < 0 || width <= 0 || height <= 0) return null;
  return (
    frameCount: math.min(maxN + 1, _spriteMaxFrames),
    frameWidth: width,
    frameHeight: height,
  );
}

Future<VideoPreviewSprite?> _computeSpriteJob(String file, String key) async {
  final targetDir = '$_previewDir/$key';
  if (_readSpriteDisk(targetDir) case final cached?) {
    return cached;
  }
  final bin = resolveFfmpegBin();
  if (bin == null) {
    developer.log(
      'ffmpeg not found for video sprite: $file',
      name: 'motolii.media',
    );
    return null;
  }
  final tmpDir =
      '$_previewDir/$key.${DateTime.now().microsecondsSinceEpoch}.tmp';
  makeFolder(tmpDir);
  try {
    final spriteTmp = '$tmpDir/sprite.jpg';
    final run = await runToolAsync(bin, [
      '-hide_banner',
      '-loglevel',
      'info',
      '-y',
      '-t',
      '3.0',
      '-i',
      file,
      '-an',
      '-sn',
      '-dn',
      '-vf',
      "fps=16,scale='min(240,iw)':'min(240,ih)':force_original_aspect_ratio=decrease:flags=fast_bilinear,format=yuvj420p,showinfo,tile=${_spriteCols}x$_spriteRows",
      '-frames:v',
      '1',
      '-q:v',
      '6',
      '-threads',
      '2',
      spriteTmp,
    ], timeout: const Duration(seconds: 15));
    if (run == null || run.exitCode != 0 || !_hasJpegHeader(spriteTmp)) {
      developer.log(
        'ffmpeg sprite failed (${run?.exitCode}) for $file: ${run?.stderr ?? 'cannot start'}',
        name: 'motolii.media',
      );
      return null;
    }
    final info = _parseShowinfo(run.stderr);
    if (info == null || info.frameCount < 1) {
      developer.log(
        'ffmpeg sprite produced no frames for $file',
        name: 'motolii.media',
      );
      return null;
    }
    keepText(
      '$tmpDir/meta.json',
      jsonEncode({
        'v': 1,
        'cols': _spriteCols,
        'rows': _spriteRows,
        'frameCount': info.frameCount,
        'frameWidth': info.frameWidth,
        'frameHeight': info.frameHeight,
        'fps': _spriteFps,
      }),
    );
    replaceFolderAtomically(tmpDir, targetDir);
    if ((++_spriteWrites) % 20 == 1) {
      pruneCacheEntries(_previewDir);
    }
    return (
      path: '$targetDir/sprite.jpg',
      cols: _spriteCols,
      rows: _spriteRows,
      frameCount: info.frameCount,
      frameWidth: info.frameWidth,
      frameHeight: info.frameHeight,
      fps: _spriteFps,
    );
  } finally {
    if (existsFolder(tmpDir)) {
      try {
        removeFolder(tmpDir);
      } catch (e) {
        developer.log(
          'failed to remove temp sprite dir $tmpDir: $e',
          name: 'motolii.media',
        );
      }
    }
  }
}
