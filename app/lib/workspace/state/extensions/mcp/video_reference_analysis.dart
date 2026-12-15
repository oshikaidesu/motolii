// Deterministic optical & temporal motion analyzer for video references:
// measures frame-to-frame cadence (ones/twos/threes), motion/cut spikes,
// highlight Bloom/Glow clipping, shadow fade, RGB chromatic aberration,
// high-frequency film/paper grain, and transient flash/slit spikes from pixels.
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:motolii/storage/agent/reference_video_intake.dart'
    show ExtractedVideoReference;
import 'package:motolii/storage/io/disk.dart' show readBytesOrNullAsync;
import 'package:motolii/workspace/state/extensions/mcp/reference_analysis.dart'
    show ReferenceAnalysis, analyzeReferenceImage;

typedef _DecodedFrame = ({int w, int h, Uint8List rgba});
typedef _FrameRecord = ({
  int origIndex,
  double time,
  String path,
  _DecodedFrame frame,
});

class MotionSpike {
  const MotionSpike({
    required this.time,
    required this.deltaPct,
    required this.kind,
  });

  final double time;
  final double deltaPct;
  final String kind;

  Map<String, Object?> toJson() => {
    'time': time,
    'deltaPct': _r2(deltaPct),
    'kind': kind,
  };
}

class OpticalMetrics {
  const OpticalMetrics({
    required this.highlightClipPct,
    required this.peakHighlightClipPct,
    required this.shadowFloor,
    required this.chromaticAberrationPx,
    required this.highFreqGrain,
    required this.flashFrames,
  });

  final double highlightClipPct;
  final double peakHighlightClipPct;
  final double shadowFloor;
  final double chromaticAberrationPx;
  final double highFreqGrain;
  final List<double> flashFrames;

  Map<String, Object?> toJson() => {
    'highlightClipPct': _r2(highlightClipPct),
    'peakHighlightClipPct': _r2(peakHighlightClipPct),
    'shadowFloor': _r3(shadowFloor),
    'chromaticAberrationPx': _r2(chromaticAberrationPx),
    'highFreqGrain': _r4(highFreqGrain),
    'flashFrames': flashFrames,
  };
}

class VideoReferenceAnalysis {
  const VideoReferenceAnalysis({
    required this.video,
    required this.representativeFramePath,
    required this.still,
    required this.detectedCadence,
    required this.meanFrameDeltaPct,
    required this.motionSpikes,
    required this.optical,
    required this.suggestedEffects,
  });

  final ExtractedVideoReference video;
  final String representativeFramePath;
  final ReferenceAnalysis? still;
  final String detectedCadence;
  final double meanFrameDeltaPct;
  final List<MotionSpike> motionSpikes;
  final OpticalMetrics optical;
  final List<String> suggestedEffects;

  Map<String, Object?> toJson() => {
    'kind': 'video',
    'videoPath': video.videoPath,
    if (video.sourceUrl != null) 'sourceUrl': video.sourceUrl,
    'contactSheetPath': video.contactSheetPath,
    if (video.diffSheetPath.isNotEmpty) 'diffSheetPath': video.diffSheetPath,
    'representativeFramePath': representativeFramePath,
    'timing': {
      'fromSec': video.fromSec,
      'durationSec': video.durationSec,
      'sampledFps': video.sampledFps,
      'sourceFps': video.sourceFps,
      if (video.totalDurationSec != null)
        'totalDurationSec': video.totalDurationSec,
      'frameCount': video.framePaths.length,
      'frameTimes': video.frameTimes,
    },
    'size': {'width': video.width, 'height': video.height},
    'motionMetrics': {
      'detectedCadence': detectedCadence,
      'meanFrameDeltaPct': _r2(meanFrameDeltaPct),
      'motionSpikes': [for (final s in motionSpikes) s.toJson()],
      'audioOnsets': video.audioOnsets,
    },
    'opticalMetrics': optical.toJson(),
    'suggestedEffects': suggestedEffects,
    if (still != null) 'stillAnalysis': still!.toJson(),
  };

  String toPromptSummary() {
    final buf = StringBuffer()
      ..writeln(
        'VIDEO REFERENCE (${video.width}x${video.height} @ ${video.sourceFps}fps, '
        'sampled ${video.framePaths.length}f at ${video.sampledFps}fps '
        'from ${video.fromSec}s..${(video.fromSec + video.durationSec).toStringAsFixed(2)}s):',
      )
      ..writeln(
        '- Cadence: $detectedCadence | mean frame delta: ${_r2(meanFrameDeltaPct)}% '
        '| spikes: ${motionSpikes.length} | audio onsets: ${video.audioOnsets.length}',
      )
      ..writeln(
        '- Optical/FX: highlight clip ${_r2(optical.highlightClipPct)}% '
        '(peak ${_r2(optical.peakHighlightClipPct)}%), shadow floor ${_r3(optical.shadowFloor)}, '
        'RGB split ~${_r2(optical.chromaticAberrationPx)}px, '
        'grain ${_r4(optical.highFreqGrain)}, flash spikes: ${optical.flashFrames.length}',
      );
    if (suggestedEffects.isNotEmpty) {
      buf.writeln('- Detected FX hints: ${suggestedEffects.join("; ")}');
    }
    if (still != null) {
      buf.writeln(still!.toPromptSummary());
    }
    return buf.toString().trimRight();
  }
}

Future<_DecodedFrame?> _decodeFrame(String path, {int? targetWidth}) async {
  final raw = await readBytesOrNullAsync(path);
  if (raw == null || raw.isEmpty) return null;
  ui.Codec? codec;
  ui.Image? img;
  try {
    codec = await ui.instantiateImageCodec(raw, targetWidth: targetWidth);
    final frame = await codec.getNextFrame();
    img = frame.image;
    final bytes = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (bytes == null) return null;
    final view = bytes.buffer.asUint8List(
      bytes.offsetInBytes,
      bytes.lengthInBytes,
    );
    return (w: img.width, h: img.height, rgba: Uint8List.fromList(view));
  } catch (_) {
    return null;
  } finally {
    img?.dispose();
    codec?.dispose();
  }
}

double _frameMeanAbsDiff(_DecodedFrame a, _DecodedFrame b) {
  if (a.w != b.w || a.h != b.h || a.rgba.length != b.rgba.length) return 0.0;
  final n = a.w * a.h;
  if (n == 0) return 0.0;
  var sum = 0.0;
  for (var i = 0; i < a.rgba.length; i += 4) {
    sum +=
        (a.rgba[i] - b.rgba[i]).abs() +
        (a.rgba[i + 1] - b.rgba[i + 1]).abs() +
        (a.rgba[i + 2] - b.rgba[i + 2]).abs();
  }
  return (sum / (n * 3 * 255.0)) * 100.0;
}

({double lumaMean, double clipPct, double shadowFloor, double grain})
_measureOpticalFrame(_DecodedFrame f) {
  final w = f.w, h = f.h, rgba = f.rgba;
  final n = w * h;
  if (n == 0) return (lumaMean: 0, clipPct: 0, shadowFloor: 0, grain: 0);
  final hist = List<int>.filled(256, 0);
  var lumaSum = 0.0;
  var clipCount = 0;
  final luma = Float32List(n);
  for (var i = 0, p = 0; p < n; i += 4, p++) {
    final y = 0.2126 * rgba[i] + 0.7152 * rgba[i + 1] + 0.0722 * rgba[i + 2];
    luma[p] = y / 255.0;
    lumaSum += luma[p];
    final bin = y.round().clamp(0, 255);
    hist[bin]++;
    if (bin >= 240) clipCount++;
  }
  // 5th-percentile shadow floor (detects lifted film blacks).
  var acc = 0;
  var p5 = 0;
  final target = (n * 0.05).round();
  for (var b = 0; b < 256; b++) {
    acc += hist[b];
    if (acc >= target) {
      p5 = b;
      break;
    }
  }
  // High-frequency grain via 4-neighbor Laplacian on non-edge interior pixels.
  var grainSum = 0.0;
  var grainN = 0;
  for (var y = 1; y < h - 1; y += 2) {
    for (var x = 1; x < w - 1; x += 2) {
      final p = y * w + x;
      final avg =
          0.25 * (luma[p - 1] + luma[p + 1] + luma[p - w] + luma[p + w]);
      final lap = (luma[p] - avg).abs();
      if (lap < 0.12) {
        grainSum += lap;
        grainN++;
      }
    }
  }
  return (
    lumaMean: lumaSum / n,
    clipPct: (clipCount / n) * 100.0,
    shadowFloor: p5 / 255.0,
    grain: grainN > 0 ? grainSum / grainN : 0.0,
  );
}

/// Estimates opposite horizontal R-vs-G and B-vs-G edge shift (symmetric RGB
/// split / chromatic aberration) at native extracted width (~480px) and scales
/// back to source video pixels.
double _estimateSymmetricChromaticShiftPx(_DecodedFrame f, int sourceWidth) {
  final w = f.w, h = f.h, rgba = f.rgba;
  if (w < 24 || h < 12) return 0.0;
  var bestShift = 0;
  var bestScore = double.infinity;
  var zeroScore = double.infinity;
  for (var shift = -4; shift <= 4; shift++) {
    var diffSum = 0.0;
    var edgeCount = 0;
    for (var y = 2; y < h - 2; y += 3) {
      for (var x = 5; x < w - 5; x += 2) {
        final p = (y * w + x) * 4;
        final gxG = rgba[p + 5] - rgba[p - 3];
        if (gxG.abs() < 32) continue;
        final pr = (y * w + (x + shift)) * 4;
        final pb = (y * w + (x - shift)) * 4;
        final gxR = rgba[pr + 4] - rgba[pr - 4];
        final gxB = rgba[pb + 6] - rgba[pb - 2];
        diffSum += (gxR - gxG).abs() + (gxB - gxG).abs();
        edgeCount++;
      }
    }
    if (edgeCount < 30) return 0.0;
    final score = diffSum / (edgeCount * 2);
    if (shift == 0) zeroScore = score;
    if (score < bestScore) {
      bestScore = score;
      bestShift = shift;
    }
  }
  if (bestShift == 0 || bestScore > zeroScore * 0.84) return 0.0;
  final scale = sourceWidth > w ? sourceWidth / w : 1.0;
  return (bestShift.abs() * scale).clamp(0.0, 40.0);
}

Future<double> _measureMedianChromaticShiftPx(
  List<_FrameRecord> frames,
  int repIdx,
  int sourceWidth,
) async {
  if (frames.isEmpty) return 0.0;
  final probeIndices = <int>{
    repIdx.clamp(0, frames.length - 1),
    (frames.length ~/ 3).clamp(0, frames.length - 1),
    ((frames.length * 2) ~/ 3).clamp(0, frames.length - 1),
  };
  final samples = <double>[];
  for (final idx in probeIndices) {
    final full = await _decodeFrame(frames[idx].path);
    if (full != null) {
      samples.add(_estimateSymmetricChromaticShiftPx(full, sourceWidth));
    }
  }
  if (samples.isEmpty) return 0.0;
  samples.sort();
  return samples[samples.length ~/ 2];
}

/// Classifies animation cadence (`ones`, `twos`, `threes`, `mostly_static`, or
/// `undersampled` when sampling FPS is too coarse to resolve 2s/3s).
String classifyVideoCadence(
  List<double> deltas,
  double sampledFps,
  double sourceFps,
) {
  if (deltas.length < 4) return 'short_sample (${sampledFps.round()}fps)';
  if (sourceFps > 0 && sampledFps < sourceFps * 0.75) {
    return 'undersampled (${sampledFps.round()}fps of ${sourceFps.round()}fps '
        '— re-sample short cut at 12..24fps)';
  }
  var held = 0;
  for (final d in deltas) {
    if (d < 0.35) held++;
  }
  final heldRatio = held / deltas.length;
  if (heldRatio >= 0.85) return 'mostly_static / holds';
  if (heldRatio >= 0.58) {
    return 'threes (~${(sampledFps / 3).round().clamp(1, 240)}fps stepped)';
  }
  if (heldRatio >= 0.38) {
    return 'twos (~${(sampledFps / 2).round().clamp(1, 240)}fps stepped)';
  }
  return 'ones (${sampledFps.round().clamp(1, 240)}fps continuous)';
}

List<String> _buildSuggestedEffects(
  OpticalMetrics optical,
  String cadence,
  List<MotionSpike> spikes,
) {
  final hints = <String>[];
  if (optical.peakHighlightClipPct >= 3.0 || optical.highlightClipPct >= 1.5) {
    hints.add('Bloom/Glow present (try Bloom.fs or am_softglow.wgsl)');
  }
  if (optical.chromaticAberrationPx >= 1.0) {
    hints.add(
      'RGB split ~${_r2(optical.chromaticAberrationPx)}px (try am_rgbsplit.wgsl)',
    );
  }
  if (optical.highFreqGrain >= 0.014) {
    hints.add(
      'Fine grain/paper texture (try am_filmgrain.wgsl or nf_paper.wgsl)',
    );
  }
  if (optical.shadowFloor >= 0.08) {
    hints.add(
      'Lifted blacks (${_r3(optical.shadowFloor)}) — matte/film fade look',
    );
  }
  if (optical.flashFrames.isNotEmpty) {
    hints.add(
      'Transient flash/slit glare spikes at ${optical.flashFrames.take(4).join(", ")}s',
    );
  }
  if (cadence.startsWith('twos') || cadence.startsWith('threes')) {
    hints.add(
      'Stepped animation cadence ($cadence) — set layer/group frame_rate',
    );
  }
  if (spikes.any((s) => s.kind == 'impact')) {
    hints.add('Crisp 1-2f impact accents detected — check diff_sheet.png');
  }
  return hints;
}

List<double> _detectTransientFlashes(
  List<_FrameRecord> frames,
  List<double> lumaSeries,
  List<double> clipSeries,
  Map<int, double> deltaByFrameIdx,
) {
  final flashes = <double>[];
  for (var i = 1; i < lumaSeries.length; i++) {
    if (frames[i].origIndex != frames[i - 1].origIndex + 1) continue;
    final lumaJump = lumaSeries[i] - lumaSeries[i - 1];
    final clipJump = clipSeries[i] - clipSeries[i - 1];
    if (lumaJump < 0.08 && clipJump < 2.5) continue;
    final delta = deltaByFrameIdx[i] ?? 0.0;
    final isFullCut = delta >= 18.0;
    // Exclude sustained dark->bright scene cuts unless brightness snaps back
    // within 1-2 frames (characteristic of a flash/slit glare burst).
    var recovers = false;
    for (var k = 1; k <= 2 && i + k < lumaSeries.length; k++) {
      if (lumaSeries[i] - lumaSeries[i + k] >= 0.04 ||
          clipSeries[i] - clipSeries[i + k] >= 1.5) {
        recovers = true;
        break;
      }
    }
    if (!isFullCut || recovers) {
      flashes.add(frames[i].time);
      if (flashes.length >= 12) break;
    }
  }
  return flashes;
}

/// Runs deterministic temporal + optical + representative-still analysis on [video].
Future<VideoReferenceAnalysis> analyzeExtractedVideoReference(
  ExtractedVideoReference video,
) async {
  final frames = <_FrameRecord>[];
  for (var i = 0; i < video.framePaths.length; i++) {
    final decoded = await _decodeFrame(video.framePaths[i], targetWidth: 192);
    if (decoded == null) continue;
    final time = i < video.frameTimes.length ? video.frameTimes[i] : 0.0;
    frames.add((
      origIndex: i,
      time: time,
      path: video.framePaths[i],
      frame: decoded,
    ));
  }

  final deltas = <double>[];
  final deltaFrameIndices = <int>[];
  final deltaByFrameIdx = <int, double>{};
  for (var i = 1; i < frames.length; i++) {
    if (frames[i].origIndex != frames[i - 1].origIndex + 1) continue;
    final d = _frameMeanAbsDiff(frames[i - 1].frame, frames[i].frame);
    deltas.add(d);
    deltaFrameIndices.add(i);
    deltaByFrameIdx[i] = d;
  }
  final meanDelta = deltas.isEmpty
      ? 0.0
      : deltas.reduce((a, b) => a + b) / deltas.length;
  final spikes = <MotionSpike>[];
  for (var j = 0; j < deltas.length; j++) {
    final d = deltas[j];
    final frameIdx = deltaFrameIndices[j];
    final time = frames[frameIdx].time;
    if (d >= 18.0) {
      spikes.add(MotionSpike(time: time, deltaPct: d, kind: 'cut'));
    } else if (d >= math.max(2.5, meanDelta * 1.30)) {
      final prev = j > 0 ? deltas[j - 1] : 0.0;
      final next = j + 1 < deltas.length ? deltas[j + 1] : 0.0;
      if (d >= prev && d >= next) {
        spikes.add(MotionSpike(time: time, deltaPct: d, kind: 'impact'));
      }
    }
  }

  var clipSum = 0.0, clipPeak = 0.0, shadowSum = 0.0, grainSum = 0.0;
  final lumaSeries = <double>[];
  final clipSeries = <double>[];
  var bestRepIdx = frames.isEmpty ? 0 : frames.length ~/ 2;
  var bestRepScore = -1.0;

  for (var i = 0; i < frames.length; i++) {
    final m = _measureOpticalFrame(frames[i].frame);
    clipSum += m.clipPct;
    if (m.clipPct > clipPeak) clipPeak = m.clipPct;
    shadowSum += m.shadowFloor;
    grainSum += m.grain;
    lumaSeries.add(m.lumaMean);
    clipSeries.add(m.clipPct);
    final repScore =
        (1.0 - (m.lumaMean - 0.5).abs()) +
        (i / math.max(1, frames.length)) * 0.4;
    if (repScore > bestRepScore) {
      bestRepScore = repScore;
      bestRepIdx = i;
    }
  }

  final flashFrames = _detectTransientFlashes(
    frames,
    lumaSeries,
    clipSeries,
    deltaByFrameIdx,
  );
  final caPx = await _measureMedianChromaticShiftPx(
    frames,
    bestRepIdx,
    video.width,
  );
  final n = math.max(1, frames.length);
  final optical = OpticalMetrics(
    highlightClipPct: clipSum / n,
    peakHighlightClipPct: clipPeak,
    shadowFloor: shadowSum / n,
    chromaticAberrationPx: caPx,
    highFreqGrain: grainSum / n,
    flashFrames: flashFrames,
  );
  final cadence = classifyVideoCadence(
    deltas,
    video.sampledFps,
    video.sourceFps,
  );
  final repPath = frames.isNotEmpty
      ? frames[bestRepIdx].path
      : (video.framePaths.isNotEmpty ? video.framePaths.first : '');
  final still = repPath.isNotEmpty
      ? await analyzeReferenceImage(repPath, sourceUrl: video.sourceUrl)
      : null;
  final hints = _buildSuggestedEffects(optical, cadence, spikes);

  return VideoReferenceAnalysis(
    video: video,
    representativeFramePath: repPath,
    still: still,
    detectedCadence: cadence,
    meanFrameDeltaPct: meanDelta,
    motionSpikes: spikes.take(16).toList(),
    optical: optical,
    suggestedEffects: hints,
  );
}

double _r2(double v) => (v * 100).round() / 100.0;
double _r3(double v) => (v * 1000).round() / 1000.0;
double _r4(double v) => (v * 10000).round() / 10000.0;
