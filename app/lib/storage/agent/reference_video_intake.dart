// Reference video intake & ffmpeg frame/diff/audio extraction for MCP `analyze_reference`.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha1;
import 'package:motolii/storage/io/safe_http.dart'
    show fetchBoundedBytes, isBlockedPrivateAddress;

final _videoExtPattern = RegExp(
  r'\.(mp4|mov|webm|mkv|m4v|avi)(\?.*)?$',
  caseSensitive: false,
);

/// True when [raw] looks like a video file path (excludes `.gif` so animated
/// GIFs continue through the lightweight image intake when ffmpeg is absent).
bool isReferenceVideoPath(String raw) => _videoExtPattern.hasMatch(raw.trim());

/// True when [raw] is a supported public YouTube/Vimeo video page URL.
bool isSupportedVideoPlatformUri(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') return false;
  if (uri.userInfo.isNotEmpty) return false;
  final host = uri.host.toLowerCase();
  final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
  if (host == 'youtu.be') return segs.length == 1;
  if (host == 'youtube.com' ||
      host == 'www.youtube.com' ||
      host == 'm.youtube.com') {
    if (segs.isEmpty) return false;
    final head = segs.first.toLowerCase();
    if (head == 'watch') return (uri.queryParameters['v'] ?? '').isNotEmpty;
    return (head == 'shorts' || head == 'embed' || head == 'live') &&
        segs.length >= 2;
  }
  if (host == 'vimeo.com' || host == 'www.vimeo.com') {
    return segs.isNotEmpty && RegExp(r'^\d+$').hasMatch(segs.first);
  }
  return false;
}

/// True when [raw] is a supported video page (YouTube/Vimeo) or direct video URL.
bool isReferenceVideoUrl(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  if (uri.userInfo.isNotEmpty || uri.host.isEmpty) return false;
  if (isSupportedVideoPlatformUri(uri)) return true;
  return _videoExtPattern.hasMatch(uri.path);
}

/// Normalized crop rectangle in `[0, 1]` coordinates (`x, y, w, h`).
typedef NormalizedCrop = ({double x, double y, double w, double h});

/// Extracted visual/audio artifacts ready for deterministic Dart optical & motion analysis.
class ExtractedVideoReference {
  const ExtractedVideoReference({
    required this.videoPath,
    required this.contactSheetPath,
    required this.diffSheetPath,
    required this.framePaths,
    required this.frameTimes,
    required this.fromSec,
    required this.durationSec,
    required this.sampledFps,
    required this.sourceFps,
    required this.width,
    required this.height,
    required this.audioOnsets,
    this.totalDurationSec,
    this.sourceUrl,
  });

  final String videoPath;
  final String contactSheetPath;
  final String diffSheetPath;
  final List<String> framePaths;
  final List<double> frameTimes;
  final double fromSec;
  final double durationSec;
  final double sampledFps;
  final double sourceFps;
  final int width;
  final int height;
  final double? totalDurationSec;
  final List<double> audioOnsets;
  final String? sourceUrl;
}

typedef VideoIntakeResult = ({ExtractedVideoReference? data, String? error});

typedef _ProcResult = ({
  int exitCode,
  Uint8List stdout,
  String stderr,
  bool timedOut,
});

/// Runs [exe] with hard timeout kill and bounded stdout/stderr buffers so hung
/// subprocesses never leak orphan processes or exhaust memory.
Future<_ProcResult> _runBoundedProcess(
  String exe,
  List<String> args, {
  required Duration timeout,
  String? workingDirectory,
  int maxStdoutBytes = 4 * 1024 * 1024,
  int maxStderrBytes = 64 * 1024,
}) async {
  Process proc;
  try {
    proc = await Process.start(exe, args, workingDirectory: workingDirectory);
  } catch (e) {
    return (exitCode: -1, stdout: Uint8List(0), stderr: '$e', timedOut: false);
  }
  var timedOut = false;
  var overflow = false;
  final outBuf = BytesBuilder(copy: false);
  final errBuf = BytesBuilder(copy: false);
  final timer = Timer(timeout, () {
    timedOut = true;
    proc.kill(ProcessSignal.sigkill);
  });
  final outSub = proc.stdout.listen((chunk) {
    if (outBuf.length + chunk.length <= maxStdoutBytes) {
      outBuf.add(chunk);
    } else if (!overflow) {
      overflow = true;
      proc.kill(ProcessSignal.sigkill);
    }
  });
  final errSub = proc.stderr.listen((chunk) {
    if (errBuf.length < maxStderrBytes) {
      final keep = math.min(chunk.length, maxStderrBytes - errBuf.length);
      errBuf.add(keep == chunk.length ? chunk : chunk.sublist(0, keep));
    }
  });
  final outDone = outSub.asFuture<void>();
  final errDone = errSub.asFuture<void>();
  try {
    final code = await proc.exitCode;
    await Future.wait([outDone, errDone]);
    return (
      exitCode: code,
      stdout: outBuf.takeBytes(),
      stderr: utf8.decode(errBuf.takeBytes(), allowMalformed: true),
      timedOut: timedOut,
    );
  } catch (e) {
    proc.kill(ProcessSignal.sigkill);
    return (
      exitCode: -1,
      stdout: Uint8List(0),
      stderr: '$e',
      timedOut: timedOut,
    );
  } finally {
    timer.cancel();
    await outSub.cancel();
    await errSub.cancel();
  }
}

String _sanitizeErr(String raw) {
  final cleaned = raw
      .replaceAll(RegExp(r'https?://[^\s]+'), '<url>')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return cleaned.length > 220 ? '${cleaned.substring(0, 220)}...' : cleaned;
}

/// Rejects text playlists (`#EXTM3U`, `ffconcat`) and HTML payloads before
/// passing any file to `ffprobe`/`ffmpeg`.
bool hasValidVideoContainerMagic(Uint8List head) {
  if (head.length < 12) return false;
  // Reject ASCII text playlists/HTML disguised with a video extension.
  final asciiPrefix = latin1.decode(head.sublist(0, math.min(32, head.length)));
  if (asciiPrefix.startsWith('#EXTM3U') ||
      asciiPrefix.startsWith('ffconcat') ||
      asciiPrefix.trimLeft().startsWith('<')) {
    return false;
  }
  // MP4 / MOV / M4V ISO BMFF (`....ftyp`, `....moov`, `....mdat`, `....wide`, `....free`)
  final box = latin1.decode(head.sublist(4, 8));
  if (box == 'ftyp' ||
      box == 'moov' ||
      box == 'mdat' ||
      box == 'wide' ||
      box == 'free') {
    return true;
  }
  // WebM / Matroska EBML header (0x1A 0x45 0xDF 0xA3)
  if (head[0] == 0x1A &&
      head[1] == 0x45 &&
      head[2] == 0xDF &&
      head[3] == 0xA3) {
    return true;
  }
  // AVI (`RIFF....AVI `)
  if (latin1.decode(head.sublist(0, 4)) == 'RIFF' &&
      latin1.decode(head.sublist(8, 12)) == 'AVI ') {
    return true;
  }
  return false;
}

bool _fileHasValidVideoMagic(String path) {
  try {
    final raf = File(path).openSync();
    try {
      return hasValidVideoContainerMagic(raf.readSync(64));
    } finally {
      raf.closeSync();
    }
  } catch (_) {
    return false;
  }
}

Future<String?> _findExecutable(String name) async {
  final candidates = <String>[
    '/opt/homebrew/bin/$name',
    '/usr/local/bin/$name',
    '/usr/bin/$name',
    name,
  ];
  for (final c in candidates) {
    if (c.contains('/')) {
      if (File(c).existsSync()) return c;
      continue;
    }
    final res = await _runBoundedProcess(
      Platform.isWindows ? 'where' : 'which',
      [name],
      timeout: const Duration(seconds: 3),
      maxStdoutBytes: 4096,
    );
    if (res.exitCode == 0) {
      final out = utf8.decode(res.stdout, allowMalformed: true).trim();
      final first = out.split('\n').first.trim();
      if (first.isNotEmpty) return first;
    }
  }
  return null;
}

Future<String?> _validatePublicHost(Uri uri) async {
  final host = uri.host.trim().toLowerCase();
  if (host.isEmpty ||
      host == 'localhost' ||
      host.endsWith('.localhost') ||
      host.endsWith('.local')) {
    return 'Blocked local video host: $host';
  }
  final literal = InternetAddress.tryParse(host);
  if (literal != null) {
    return isBlockedPrivateAddress(literal)
        ? 'Blocked private IP video host: $host'
        : null;
  }
  try {
    final addrs = await InternetAddress.lookup(host)
        .timeout(const Duration(seconds: 5));
    if (addrs.isEmpty) return 'Could not resolve video host: $host';
    for (final a in addrs) {
      if (isBlockedPrivateAddress(a)) {
        return 'Blocked private IP resolution for $host';
      }
    }
    return null;
  } catch (_) {
    return 'Could not resolve video host: $host';
  }
}

Future<({String? path, bool sectioned, String? error})> _downloadDirectVideo(
  Uri uri,
  String cacheDir,
) async {
  final digest = sha1
      .convert(utf8.encode(uri.toString()))
      .toString()
      .substring(0, 12);
  final dir = Directory(cacheDir)..createSync(recursive: true);
  final extMatch = _videoExtPattern.firstMatch(uri.path);
  final ext = (extMatch?.group(1) ?? 'mp4').toLowerCase();
  final outPath = '${dir.path}/vid_direct_$digest.$ext';
  if (File(outPath).existsSync() && _fileHasValidVideoMagic(outPath)) {
    return (path: outPath, sectioned: false, error: null);
  }
  final fetched = await fetchBoundedBytes(
    uri,
    maxBytes: 80 * 1024 * 1024,
    timeout: const Duration(seconds: 35),
  );
  if (fetched.error != null || fetched.bytes == null) {
    return (
      path: null,
      sectioned: false,
      error:
          'Direct video download failed: ${fetched.error ?? "empty response"}',
    );
  }
  if (!hasValidVideoContainerMagic(fetched.bytes!)) {
    return (
      path: null,
      sectioned: false,
      error: 'Downloaded URL is not a supported binary video container.',
    );
  }
  final tmpPath = '$outPath.tmp';
  await File(tmpPath).writeAsBytes(fetched.bytes!, flush: true);
  await File(tmpPath).rename(outPath);
  return (path: outPath, sectioned: false, error: null);
}

Future<({String? path, bool sectioned, String? error})> _downloadVideoUrl(
  String rawUrl,
  String cacheDir,
  double fromSec,
  double durationSec,
) async {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || !isReferenceVideoUrl(rawUrl)) {
    return (
      path: null,
      sectioned: false,
      error: 'Unsupported or unsafe video URL.',
    );
  }
  if (!isSupportedVideoPlatformUri(uri)) {
    return _downloadDirectVideo(uri, cacheDir);
  }
  final hostErr = await _validatePublicHost(uri);
  if (hostErr != null) {
    return (path: null, sectioned: false, error: hostErr);
  }
  final ytdlp = await _findExecutable('yt-dlp');
  if (ytdlp == null) {
    return (
      path: null,
      sectioned: false,
      error: 'yt-dlp not found on PATH; install yt-dlp or pass a local video path.',
    );
  }
  final clipStart = math.max(0.0, fromSec - 0.5);
  final clipEnd = fromSec + durationSec + 1.0;
  final key =
      '${uri.toString()}|${clipStart.toStringAsFixed(1)}-${clipEnd.toStringAsFixed(1)}';
  final digest = sha1.convert(utf8.encode(key)).toString().substring(0, 12);
  final dir = Directory(cacheDir)..createSync(recursive: true);
  final outPath = '${dir.path}/vid_$digest.mp4';
  if (File(outPath).existsSync() &&
      File(outPath).lengthSync() > 1024 &&
      _fileHasValidVideoMagic(outPath)) {
    return (path: outPath, sectioned: true, error: null);
  }
  final tmpPath = '${dir.path}/vid_${digest}_tmp.mp4';
  void cleanTmp() {
    for (final suffix in const ['', '.part', '.ytdl']) {
      final f = File('$tmpPath$suffix');
      if (f.existsSync()) {
        try {
          f.deleteSync();
        } catch (_) {}
      }
    }
  }

  cleanTmp();
  final section =
      '*${clipStart.toStringAsFixed(2)}-${clipEnd.toStringAsFixed(2)}';
  final res = await _runBoundedProcess(
    ytdlp,
    [
      '--ignore-config',
      '--no-cookies',
      '--no-netrc',
      '--no-exec',
      '--no-playlist',
      '--no-warnings',
      '--no-progress',
      '--proto',
      'https',
      '--use-extractors',
      'youtube,vimeo,-generic',
      '--match-filter',
      '!is_live',
      '--max-filesize',
      '80M',
      '--force-keyframes-at-cuts',
      '-f',
      'bestvideo[height<=720][ext=mp4]+bestaudio[ext=m4a]/best[height<=720][ext=mp4]/best[height<=720]',
      '--merge-output-format',
      'mp4',
      '--download-sections',
      section,
      '-o',
      tmpPath,
      '--',
      uri.toString(),
    ],
    timeout: const Duration(seconds: 50),
    maxStdoutBytes: 256 * 1024,
  );
  if (res.exitCode == 0 &&
      File(tmpPath).existsSync() &&
      File(tmpPath).lengthSync() > 1024 &&
      _fileHasValidVideoMagic(tmpPath)) {
    await File(tmpPath).rename(outPath);
    return (path: outPath, sectioned: true, error: null);
  }
  cleanTmp();
  final reason = res.timedOut ? 'timed out' : _sanitizeErr(res.stderr);
  return (path: null, sectioned: true, error: 'yt-dlp failed: $reason');
}

Future<({int width, int height, double fps, double duration, bool hasAudio})>
_probeVideo(String ffprobe, String videoPath) async {
  final res = await _runBoundedProcess(
    ffprobe,
    [
      '-v',
      'error',
      '-protocol_whitelist',
      'file',
      '-print_format',
      'json',
      '-show_streams',
      '-show_format',
      '-i',
      videoPath,
    ],
    timeout: const Duration(seconds: 10),
    maxStdoutBytes: 512 * 1024,
  );
  if (res.exitCode != 0) {
    return (width: 0, height: 0, fps: 24.0, duration: 0.0, hasAudio: false);
  }
  try {
    final decoded = jsonDecode(utf8.decode(res.stdout, allowMalformed: true));
    if (decoded is! Map) {
      return (width: 0, height: 0, fps: 24.0, duration: 0.0, hasAudio: false);
    }
    var width = 0, height = 0;
    var fps = 24.0;
    var hasAudio = false;
    final streams = decoded['streams'];
    if (streams is List) {
      for (final s in streams) {
        if (s is! Map) continue;
        if (s['codec_type'] == 'video' && width == 0) {
          width = (s['width'] is num) ? (s['width'] as num).toInt() : 0;
          height = (s['height'] is num) ? (s['height'] as num).toInt() : 0;
          fps = _parseRate('${s['avg_frame_rate'] ?? s['r_frame_rate'] ?? ''}');
        } else if (s['codec_type'] == 'audio') {
          hasAudio = true;
        }
      }
    }
    var dur = 0.0;
    final fmt = decoded['format'];
    if (fmt is Map && fmt['duration'] != null) {
      dur = double.tryParse('${fmt['duration']}') ?? 0.0;
    }
    return (
      width: width,
      height: height,
      fps: fps,
      duration: dur,
      hasAudio: hasAudio,
    );
  } catch (_) {
    return (width: 0, height: 0, fps: 24.0, duration: 0.0, hasAudio: false);
  }
}

double _parseRate(String raw) {
  final parts = raw.split('/');
  if (parts.length == 2) {
    final a = double.tryParse(parts[0]) ?? 0;
    final b = double.tryParse(parts[1]) ?? 1;
    if (a > 0 && b > 0) return (a / b).clamp(1.0, 240.0);
  }
  return (double.tryParse(raw) ?? 24.0).clamp(1.0, 240.0);
}

Future<List<double>> _extractAudioOnsets(
  String ffmpeg,
  String videoPath,
  double seekSec,
  double durationSec,
) async {
  const sampleRate = 2000;
  final proc = await _runBoundedProcess(
    ffmpeg,
    [
      '-v',
      'error',
      '-protocol_whitelist',
      'file,pipe',
      '-ss',
      seekSec.toStringAsFixed(3),
      '-t',
      durationSec.toStringAsFixed(3),
      '-i',
      videoPath,
      '-vn',
      '-ac',
      '1',
      '-ar',
      '$sampleRate',
      '-f',
      'f32le',
      'pipe:1',
    ],
    timeout: const Duration(seconds: 12),
    maxStdoutBytes: 2 * 1024 * 1024,
  );
  if (proc.exitCode != 0 || proc.stdout.isEmpty) return const [];
  final raw = proc.stdout;
  final count = raw.lengthInBytes ~/ 4;
  if (count < 200) return const [];
  final samples = ByteData.sublistView(raw);
  const hop = 40; // 20ms window
  final env = <double>[];
  for (var i = 0; i + hop <= count; i += hop) {
    var sumSq = 0.0;
    for (var j = 0; j < hop; j++) {
      final v = samples.getFloat32((i + j) * 4, Endian.little);
      if (v.isFinite) sumSq += v * v;
    }
    env.add(math.sqrt(sumSq / hop));
  }
  if (env.length < 4) return const [];
  final flux = List<double>.filled(env.length, 0.0);
  var mean = 0.0;
  for (var i = 1; i < env.length; i++) {
    final d = math.max(0.0, env[i] - env[i - 1]);
    flux[i] = d;
    mean += d;
  }
  mean /= math.max(1, env.length - 1);
  final thresh = math.max(0.015, mean * 2.4);
  final peaks = <({double sec, double strength})>[];
  var lastAt = -1.0;
  for (var i = 1; i + 1 < flux.length; i++) {
    if (flux[i] > thresh && flux[i] >= flux[i - 1] && flux[i] >= flux[i + 1]) {
      final sec = seekSec + (i * hop) / sampleRate;
      if (sec - lastAt >= 0.08) {
        peaks.add((
          sec: double.parse(sec.toStringAsFixed(3)),
          strength: flux[i],
        ));
        lastAt = sec;
      }
    }
  }
  if (peaks.length > 24) {
    peaks.sort((a, b) => b.strength.compareTo(a.strength));
    peaks.removeRange(24, peaks.length);
    peaks.sort((a, b) => a.sec.compareTo(b.sec));
  }
  return [for (final p in peaks) p.sec];
}

void _cleanRunDirectory(Directory dir) {
  if (!dir.existsSync()) return;
  for (final entity in dir.listSync()) {
    if (entity is! File) continue;
    final name = entity.uri.pathSegments.last;
    if ((name.startsWith('f_') && name.endsWith('.png')) ||
        name == 'contact_sheet.png' ||
        name == 'diff_sheet.png') {
      try {
        entity.deleteSync();
      } catch (_) {}
    }
  }
}

NormalizedCrop? _sanitizeCrop(NormalizedCrop? crop) {
  if (crop == null) return null;
  if (!crop.x.isFinite ||
      !crop.y.isFinite ||
      !crop.w.isFinite ||
      !crop.h.isFinite ||
      crop.w <= 0 ||
      crop.h <= 0) {
    return null;
  }
  final cx = crop.x.clamp(0.0, 0.95);
  final cy = crop.y.clamp(0.0, 0.95);
  final cw = crop.w.clamp(0.05, 1.0 - cx);
  final ch = crop.h.clamp(0.05, 1.0 - cy);
  return (x: cx, y: cy, w: cw, h: ch);
}

String _buildFrameFilter(double actualFps, NormalizedCrop? crop) {
  final parts = <String>['fps=${actualFps.toStringAsFixed(4)}'];
  if (crop != null) {
    parts.add(
      'crop=max(2\\,trunc(iw*${crop.w.toStringAsFixed(4)}/2)*2):'
      'max(2\\,trunc(ih*${crop.h.toStringAsFixed(4)}/2)*2):'
      'trunc(iw*${crop.x.toStringAsFixed(4)}):'
      'trunc(ih*${crop.y.toStringAsFixed(4)})',
    );
  }
  parts.add("scale='min(480,iw)':-2");
  return parts.join(',');
}

/// Extracts frames, contact sheet, amplified temporal diff sheet, and audio onsets
/// from either a local video path or a supported video URL (e.g. YouTube).
Future<VideoIntakeResult> extractReferenceVideoAssets({
  String? localPath,
  String? url,
  required String cacheDir,
  double fromSec = 0.0,
  double durationSec = 4.0,
  double? requestedFps,
  NormalizedCrop? crop,
}) async {
  final ffmpeg = await _findExecutable('ffmpeg');
  if (ffmpeg == null) {
    return (
      data: null,
      error: 'ffmpeg not found on PATH; install ffmpeg to inspect video references.',
    );
  }
  final ffprobe = await _findExecutable('ffprobe');
  final safeFrom = fromSec.isFinite ? fromSec.clamp(0.0, 36000.0) : 0.0;
  final safeDur = durationSec.isFinite ? durationSec.clamp(0.25, 30.0) : 4.0;
  final safeCrop = _sanitizeCrop(crop);

  var videoPath = (localPath ?? '').trim();
  var downloadedSection = false;
  if (videoPath.isEmpty && url != null && url.trim().isNotEmpty) {
    final dl = await _downloadVideoUrl(url.trim(), cacheDir, safeFrom, safeDur);
    if (dl.path == null) return (data: null, error: dl.error);
    videoPath = dl.path!;
    downloadedSection = dl.sectioned;
  }
  if (videoPath.isEmpty || !File(videoPath).existsSync()) {
    return (data: null, error: 'Video file not found: $videoPath');
  }
  final canonicalVideo = File(videoPath).absolute.path;
  if (!_fileHasValidVideoMagic(canonicalVideo)) {
    return (
      data: null,
      error: 'Unsupported or non-video container file: $canonicalVideo',
    );
  }

  final probe = ffprobe != null
      ? await _probeVideo(ffprobe, canonicalVideo)
      : (width: 0, height: 0, fps: 24.0, duration: 0.0, hasAudio: false);

  final effectiveDur = (probe.duration > 0.1 && !downloadedSection)
      ? math.min(safeDur, math.max(0.25, probe.duration - safeFrom))
      : safeDur;
  final autoFps = effectiveDur <= 1.5
      ? math.min(24.0, probe.fps)
      : effectiveDur <= 4.0
      ? 6.0
      : 2.0;
  final wantFps =
      (requestedFps != null && requestedFps.isFinite && requestedFps > 0)
      ? requestedFps.clamp(0.5, 30.0)
      : autoFps;
  // Cap total extracted frames to 24 so contact/diff sheets stay crisp and fast.
  const maxFrames = 24;
  final actualFps = math.min(wantFps, maxFrames / math.max(0.25, effectiveDur));

  final seekInside = downloadedSection ? math.min(0.5, safeFrom) : safeFrom;
  final stat = File(canonicalVideo).statSync();
  final cropKey = safeCrop == null
      ? ''
      : '${safeCrop.x.toStringAsFixed(3)}_${safeCrop.y.toStringAsFixed(3)}_'
            '${safeCrop.w.toStringAsFixed(3)}_${safeCrop.h.toStringAsFixed(3)}';
  final runKey = sha1
      .convert(
        utf8.encode(
          '$canonicalVideo|${stat.size}|${stat.modified.millisecondsSinceEpoch}|'
          '${safeFrom.toStringAsFixed(2)}|${effectiveDur.toStringAsFixed(2)}|'
          '${actualFps.toStringAsFixed(2)}|$cropKey',
        ),
      )
      .toString()
      .substring(0, 12);
  final outDir = Directory('$cacheDir/vid_run_$runKey')
    ..createSync(recursive: true);
  _cleanRunDirectory(outDir);

  final extract = await _runBoundedProcess(
    ffmpeg,
    [
      '-y',
      '-v',
      'error',
      '-protocol_whitelist',
      'file',
      '-ss',
      seekInside.toStringAsFixed(3),
      '-t',
      effectiveDur.toStringAsFixed(3),
      '-i',
      canonicalVideo,
      '-vf',
      _buildFrameFilter(actualFps, safeCrop),
      '-frames:v',
      '$maxFrames',
      'f_%03d.png',
    ],
    workingDirectory: outDir.path,
    timeout: const Duration(seconds: 25),
    maxStdoutBytes: 64 * 1024,
  );
  if (extract.exitCode != 0) {
    final msg = extract.timedOut ? 'timed out' : _sanitizeErr(extract.stderr);
    return (data: null, error: 'ffmpeg frame extraction failed: $msg');
  }

  final frameFiles =
      outDir
          .listSync()
          .whereType<File>()
          .where(
            (f) =>
                f.path.endsWith('.png') &&
                f.uri.pathSegments.last.startsWith('f_'),
          )
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  if (frameFiles.isEmpty) {
    return (data: null, error: 'ffmpeg extracted 0 frames from video.');
  }

  final n = frameFiles.length;
  final cols = n <= 4 ? n : 4;
  final rows = (n + cols - 1) ~/ cols;
  final sheetJobs = <Future<_ProcResult>>[
    _runBoundedProcess(
      ffmpeg,
      [
        '-y',
        '-v',
        'error',
        '-protocol_whitelist',
        'file',
        '-i',
        'f_%03d.png',
        '-vf',
        'tile=${cols}x$rows:padding=2:color=0x111111',
        '-frames:v',
        '1',
        'contact_sheet.png',
      ],
      workingDirectory: outDir.path,
      timeout: const Duration(seconds: 15),
    ),
    if (n >= 2)
      _runBoundedProcess(
        ffmpeg,
        [
          '-y',
          '-v',
          'error',
          '-protocol_whitelist',
          'file',
          '-i',
          'f_%03d.png',
          '-vf',
          "tblend=all_mode=difference,lutrgb=r='clip(val*3.5,0,255)':"
              "g='clip(val*3.5,0,255)':b='clip(val*3.5,0,255)',"
              'tile=${cols}x$rows:padding=2:color=0x111111',
          '-frames:v',
          '1',
          'diff_sheet.png',
        ],
        workingDirectory: outDir.path,
        timeout: const Duration(seconds: 15),
      ),
  ];
  final sheetResults = await Future.wait(sheetJobs);
  final contactPath = '${outDir.path}/contact_sheet.png';
  final diffPath = '${outDir.path}/diff_sheet.png';
  final contactOk =
      sheetResults[0].exitCode == 0 && File(contactPath).existsSync();
  final diffOk =
      n >= 2 && sheetResults[1].exitCode == 0 && File(diffPath).existsSync();

  final onsets = probe.hasAudio
      ? await _extractAudioOnsets(
          ffmpeg,
          canonicalVideo,
          seekInside,
          effectiveDur,
        )
      : const <double>[];
  final adjustedOnsets = [
    for (final s in onsets)
      double.parse((safeFrom + (s - seekInside)).toStringAsFixed(3)),
  ];
  final times = [
    for (var i = 0; i < n; i++)
      double.parse((safeFrom + i / actualFps).toStringAsFixed(3)),
  ];

  return (
    data: ExtractedVideoReference(
      videoPath: canonicalVideo,
      contactSheetPath: contactOk ? contactPath : frameFiles.first.path,
      diffSheetPath: diffOk ? diffPath : '',
      framePaths: [for (final f in frameFiles) f.path],
      frameTimes: times,
      fromSec: safeFrom,
      durationSec: effectiveDur,
      sampledFps: double.parse(actualFps.toStringAsFixed(2)),
      sourceFps: double.parse(probe.fps.toStringAsFixed(2)),
      width: probe.width,
      height: probe.height,
      totalDurationSec: downloadedSection || probe.duration <= 0
          ? null
          : double.parse(probe.duration.toStringAsFixed(2)),
      audioOnsets: adjustedOnsets,
      sourceUrl: url,
    ),
    error: null,
  );
}
