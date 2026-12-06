// Real-path integration tests for audio waveforms, video sprite sheets, and detached audio extraction.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/shelf/shelf_disk.dart'
    show fileStatBrief, runToolAsync;
import 'package:motolii/workspace/state/media/media_preview_cache.dart';
import 'package:motolii/workspace/state/media/media_service.dart'
    show extractDetachedAudioFile;

/// Writes a valid 16-bit PCM mono WAV file with dynamic amplitude sections (quiet -> loud -> decay).
void _writeDynamicWav(
  String path, {
  int sampleRate = 8000,
  double seconds = 1.5,
}) {
  final numSamples = (sampleRate * seconds).round();
  final dataBytes = numSamples * 2;
  final buf = ByteData(44 + dataBytes);

  void writeAscii(int offset, String s) {
    for (var i = 0; i < s.length; i++) {
      buf.setUint8(offset + i, s.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  buf.setUint32(4, 36 + dataBytes, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  buf.setUint32(16, 16, Endian.little);
  buf.setUint16(20, 1, Endian.little); // PCM
  buf.setUint16(22, 1, Endian.little); // mono
  buf.setUint32(24, sampleRate, Endian.little);
  buf.setUint32(28, sampleRate * 2, Endian.little);
  buf.setUint16(32, 2, Endian.little);
  buf.setUint16(34, 16, Endian.little);
  writeAscii(36, 'data');
  buf.setUint32(40, dataBytes, Endian.little);

  for (var i = 0; i < numSamples; i++) {
    final t = i / numSamples;
    final amp = t < 0.25
        ? 0.12
        : t < 0.65
        ? 0.92
        : 0.45 * (1.0 - (t - 0.65) / 0.35);
    final sample =
        (math.sin(2 * math.pi * 440.0 * (i / sampleRate)) * amp * 32000)
            .round()
            .clamp(-32768, 32767);
    buf.setInt16(44 + i * 2, sample, Endian.little);
  }
  File(path).writeAsBytesSync(buf.buffer.asUint8List());
}

Uint8List _pcmFromSamples(List<int> samples) {
  final bd = ByteData(samples.length * 2);
  for (var i = 0; i < samples.length; i++) {
    bd.setInt16(i * 2, samples[i].clamp(-32768, 32767), Endian.little);
  }
  return bd.buffer.asUint8List();
}

void main() {
  late Directory tempDir;
  late String cacheRoot;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('motolii_media_cache_test_');
    cacheRoot = '${tempDir.path}/cache';
    resetMediaPreviewCachesForTest(clearOverrides: true);
    configureMediaPreviewForTest(cacheRoot: cacheRoot);
  });

  tearDown(() {
    resetMediaPreviewCachesForTest(clearOverrides: true);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('mediaPreviewCacheKey', () {
    test(
      'is deterministic 24-hex and changes when schema, size, or mtime changes',
      () {
        final k1 = mediaPreviewCacheKey(
          'wave_v2',
          '/tmp/demo.wav',
          stat: (size: 1024, mtimeMicros: 1700000000000000),
        );
        final k2 = mediaPreviewCacheKey(
          'wave_v2',
          '/tmp/demo.wav',
          stat: (size: 1024, mtimeMicros: 1700000000000000),
        );
        final kSize = mediaPreviewCacheKey(
          'wave_v2',
          '/tmp/demo.wav',
          stat: (size: 2048, mtimeMicros: 1700000000000000),
        );
        final kMtime = mediaPreviewCacheKey(
          'wave_v2',
          '/tmp/demo.wav',
          stat: (size: 1024, mtimeMicros: 1700000000000001),
        );
        final kSchema = mediaPreviewCacheKey(
          'sprite_v1',
          '/tmp/demo.wav',
          stat: (size: 1024, mtimeMicros: 1700000000000000),
        );

        expect(k1, hasLength(24));
        expect(RegExp(r'^[0-9a-f]{24}$').hasMatch(k1), isTrue);
        expect(k1, equals(k2));
        expect(k1, isNot(equals(kSize)));
        expect(k1, isNot(equals(kMtime)));
        expect(k1, isNot(equals(kSchema)));
      },
    );
  });

  group('computeWaveformFromPcm', () {
    test('handles empty and 1-byte inputs gracefully', () {
      expect(computeWaveformFromPcm(Uint8List(0)).peaks, isEmpty);
      expect(computeWaveformFromPcm(Uint8List(1)).peaks, isEmpty);
    });

    test('produces 64 zero bars for pure silence', () {
      final env = computeWaveformFromPcm(Uint8List(4000));
      expect(env.peaks, hasLength(64));
      expect(env.rms, hasLength(64));
      expect(env.peaks.every((v) => v == 0.0), isTrue);
      expect(env.rms.every((v) => v == 0.0), isTrue);
    });

    test('normalizes sine wave with rms <= peak', () {
      final samples = List<int>.generate(
        2048,
        (i) => (math.sin(2 * math.pi * i / 16) * 20000).round(),
      );
      final env = computeWaveformFromPcm(_pcmFromSamples(samples));
      expect(env.peaks, hasLength(64));
      expect(env.rms, hasLength(64));
      for (var i = 0; i < 64; i++) {
        expect(env.peaks[i], greaterThan(0.8));
        expect(env.rms[i], greaterThan(0.5));
        expect(env.rms[i], lessThanOrEqualTo(env.peaks[i]));
      }
    });

    test(
      '98th percentile prevents a single spike from crushing steady audio',
      () {
        final samples = List<int>.filled(6400, 4000);
        samples[10] = 32767; // Single loud transient in bar 0 only
        final env = computeWaveformFromPcm(_pcmFromSamples(samples));
        // Steady bars should still remain strong (~1.0 after p98 normalization), not ~0.12.
        expect(env.peaks[32], greaterThan(0.9));
        expect(env.peaks[0], equals(1.0));
      },
    );

    test('proportional boundaries preserve tail samples on uneven lengths', () {
      final samples = List<int>.filled(1001, 0);
      samples[1000] = 28000; // Last sample sits past 64 * (1001 ~/ 64)
      final env = computeWaveformFromPcm(_pcmFromSamples(samples));
      expect(env.peaks.last, greaterThan(0.9));
    });
  });

  group('real ffmpeg integration', () {
    final ffmpeg = resolveFfmpegBin();

    test('extracts 64-bin waveform envelope via real ffmpeg and restores from disk cache without ffmpeg', () async {
      expect(
        ffmpeg,
        isNotNull,
        reason: 'ffmpeg must be available in test environment',
      );
      final wavPath = '${tempDir.path}/tone.wav';
      _writeDynamicWav(wavPath);

      final env = await mediaWaveformEnvelope(wavPath);
      expect(env.peaks, hasLength(64));
      expect(env.rms, hasLength(64));
      for (var i = 0; i < 64; i++) {
        expect(env.peaks[i], inInclusiveRange(0.0, 1.0));
        expect(env.rms[i], inInclusiveRange(0.0, env.peaks[i]));
      }
      // Quiet intro (bar 4) should be clearly lower than loud middle (bar 30).
      expect(env.peaks[4], lessThan(env.peaks[30]));

      final key = mediaPreviewCacheKey(
        'wave_v2',
        wavPath,
        stat: fileStatBrief(wavPath),
      );
      final cacheFile = File('$cacheRoot/media_waveforms/$key.json');
      expect(cacheFile.existsSync(), isTrue);

      // Clear RAM cache & remove ffmpeg to prove disk cache hit works offline.
      resetMediaPreviewCachesForTest();
      configureMediaPreviewForTest(
        cacheRoot: cacheRoot,
        resolveFfmpeg: () => null,
      );
      final cached = await mediaWaveformEnvelope(wavPath);
      expect(cached.peaks, equals(env.peaks));
      expect(cached.rms, equals(env.rms));
    });

    test('generates single JPEG sprite sheets for landscape, portrait, and short MP4s via real ffmpeg', () async {
      expect(
        ffmpeg,
        isNotNull,
        reason: 'ffmpeg must be available in test environment',
      );
      final landPath = '${tempDir.path}/land.mp4';
      final portPath = '${tempDir.path}/port.mp4';
      final shortPath = '${tempDir.path}/short.mp4';

      Future<void> makeVideo(String out, String spec) async {
        final r = await runToolAsync(ffmpeg!, [
          '-hide_banner',
          '-loglevel',
          'error',
          '-y',
          '-f',
          'lavfi',
          '-i',
          spec,
          '-c:v',
          'mpeg4',
          out,
        ]);
        expect(
          r?.exitCode,
          equals(0),
          reason: 'failed to generate $out: ${r?.stderr}',
        );
      }

      await makeVideo(landPath, 'testsrc=duration=3.5:size=160x120:rate=24');
      await makeVideo(portPath, 'testsrc=duration=2.0:size=120x240:rate=24');
      await makeVideo(shortPath, 'testsrc=duration=0.5:size=160x120:rate=24');

      final land = await mediaVideoPreviewSprite(landPath);
      expect(land, isNotNull);
      expect(land!.cols, equals(8));
      expect(land.rows, equals(6));
      expect(land.fps, equals(16.0));
      expect(land.frameCount, equals(48));
      expect(land.frameWidth, equals(160));
      expect(land.frameHeight, equals(120));
      final landBytes = File(land.path).readAsBytesSync();
      expect(landBytes.length, greaterThan(100));
      expect(landBytes[0], equals(0xFF));
      expect(landBytes[1], equals(0xD8));

      final port = await mediaVideoPreviewSprite(portPath);
      expect(port, isNotNull);
      expect(port!.frameWidth, equals(120));
      expect(port.frameHeight, equals(240));
      expect(port.frameCount, inInclusiveRange(28, 36));

      final short = await mediaVideoPreviewSprite(shortPath);
      expect(short, isNotNull);
      expect(short!.frameCount, inInclusiveRange(6, 10));
      expect(short.frameCount, lessThan(48));

      // Verify zero leftover .tmp folders in preview cache.
      final leftovers = Directory('$cacheRoot/media_previews')
          .listSync()
          .where((e) => e.path.contains('.tmp'));
      expect(leftovers, isEmpty);

      // Clear RAM cache & disable ffmpeg to prove disk cache hit.
      resetMediaPreviewCachesForTest();
      configureMediaPreviewForTest(
        cacheRoot: cacheRoot,
        resolveFfmpeg: () => null,
      );
      final cachedLand = await mediaVideoPreviewSprite(landPath);
      expect(cachedLand, equals(land));
    });

    test('extractDetachedAudioFile extracts real .m4a without Isolate errors and returns null on silent video', () async {
      expect(
        ffmpeg,
        isNotNull,
        reason: 'ffmpeg must be available in test environment',
      );
      final avPath = '${tempDir.path}/clip_with_audio.mp4';
      final videoOnlyPath = '${tempDir.path}/video_only.mp4';
      final detachDir = '${tempDir.path}/detached_audio';

      final genAv = await runToolAsync(ffmpeg!, [
        '-hide_banner',
        '-loglevel',
        'error',
        '-y',
        '-f',
        'lavfi',
        '-i',
        'testsrc=duration=1.0:size=160x120:rate=24',
        '-f',
        'lavfi',
        '-i',
        'sine=frequency=440:duration=1.0',
        '-c:v',
        'mpeg4',
        '-c:a',
        'aac',
        '-b:a',
        '128k',
        avPath,
      ]);
      expect(genAv?.exitCode, equals(0), reason: genAv?.stderr);

      final outPath = await extractDetachedAudioFile(
        avPath,
        outDir: detachDir,
        stem: 'Demo Clip',
      );
      expect(outPath, isNotNull);
      expect(outPath!.endsWith('.m4a') || outPath.endsWith('.wav'), isTrue);
      expect(File(outPath).existsSync(), isTrue);
      expect(File(outPath).lengthSync(), greaterThan(512));

      final genSilent = await runToolAsync(ffmpeg, [
        '-hide_banner',
        '-loglevel',
        'error',
        '-y',
        '-f',
        'lavfi',
        '-i',
        'testsrc=duration=0.5:size=160x120:rate=24',
        '-c:v',
        'mpeg4',
        videoOnlyPath,
      ]);
      expect(genSilent?.exitCode, equals(0), reason: genSilent?.stderr);

      final noAudio = await extractDetachedAudioFile(
        videoOnlyPath,
        outDir: detachDir,
        stem: 'Silent',
      );
      expect(noAudio, isNull);
    });
  });
}
