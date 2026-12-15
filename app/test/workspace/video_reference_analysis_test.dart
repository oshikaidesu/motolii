import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/agent/reference_video_intake.dart';
import 'package:motolii/workspace/state/extensions/mcp/motolii_mcp_bridge.dart';
import 'package:motolii/workspace/state/extensions/mcp/motolii_ops_schema.dart';
import 'package:motolii/workspace/state/extensions/mcp/video_reference_analysis.dart';

Future<String?> _findFfmpeg() async {
  for (final c in const [
    '/opt/homebrew/bin/ffmpeg',
    '/usr/local/bin/ffmpeg',
    '/usr/bin/ffmpeg',
  ]) {
    if (File(c).existsSync()) return c;
  }
  return null;
}

void main() {
  test('isReferenceVideoUrl, platform URI, and container magic block unsafe inputs', () {
    expect(isReferenceVideoUrl('https://youtu.be/-_kqphBRMRo'), isTrue);
    expect(
      isReferenceVideoUrl('https://www.youtube.com/watch?v=-_kqphBRMRo'),
      isTrue,
    );
    expect(isReferenceVideoUrl('https://youtube.com/shorts/abc123'), isTrue);
    expect(isReferenceVideoUrl('https://vimeo.com/123456789'), isTrue);
    expect(isReferenceVideoUrl('https://example.com/clip.mp4?t=1'), isTrue);

    // Reject redirect/non-video paths, userinfo, non-http, and .gif (kept on image path).
    expect(
      isReferenceVideoUrl('https://youtube.com/redirect?q=http://127.0.0.1'),
      isFalse,
    );
    expect(isReferenceVideoUrl('https://user:pass@youtu.be/abc'), isFalse);
    expect(isReferenceVideoUrl('https://vimeo.com/about'), isFalse);
    expect(isReferenceVideoUrl('https://example.com/anim.gif'), isFalse);
    expect(isReferenceVideoUrl('https://example.com/poster.png'), isFalse);
    expect(isReferenceVideoUrl('file:///tmp/clip.mp4'), isFalse);
    expect(isReferenceVideoUrl('javascript:alert(1)'), isFalse);
    expect(isReferenceVideoUrl(''), isFalse);

    expect(isReferenceVideoPath('/tmp/demo.mp4'), isTrue);
    expect(isReferenceVideoPath('shot.MOV'), isTrue);
    expect(isReferenceVideoPath('anim.webm'), isTrue);
    expect(isReferenceVideoPath('anim.gif'), isFalse);
    expect(isReferenceVideoPath('still.png'), isFalse);

    // Container magic blocks HLS/ffconcat/HTML disguised as .mp4.
    expect(
      hasValidVideoContainerMagic(
        Uint8List.fromList('#EXTM3U\nhttp://127.0.0.1/a'.codeUnits),
      ),
      isFalse,
    );
    expect(
      hasValidVideoContainerMagic(
        Uint8List.fromList('ffconcat version 1.0\n'.codeUnits),
      ),
      isFalse,
    );
    expect(
      hasValidVideoContainerMagic(
        Uint8List.fromList('<html>nope</html>'.codeUnits),
      ),
      isFalse,
    );
    expect(
      hasValidVideoContainerMagic(
        Uint8List.fromList([
          0,
          0,
          0,
          24,
          0x66,
          0x74,
          0x79,
          0x70,
          0x69,
          0x73,
          0x6F,
          0x6D,
        ]),
      ),
      isTrue,
    );
    expect(
      hasValidVideoContainerMagic(
        Uint8List.fromList([0x1A, 0x45, 0xDF, 0xA3, 0, 0, 0, 0, 0, 0, 0, 0]),
      ),
      isTrue,
    );
  });

  test('extractReferenceVideoAssets blocks SSRF private URLs and disguised playlist files', () async {
    final tmp = await Directory.systemTemp.createTemp('motolii_vid_sec_test_');
    addTearDown(() async {
      if (tmp.existsSync()) await tmp.delete(recursive: true);
    });

    final ssrf = await extractReferenceVideoAssets(
      url: 'http://127.0.0.1:8080/internal.mp4',
      cacheDir: '${tmp.path}/cache',
    );
    expect(ssrf.data, isNull);
    expect(ssrf.error, isNotNull);

    final imds = await extractReferenceVideoAssets(
      url: 'http://169.254.169.254/latest/meta-data/x.mp4',
      cacheDir: '${tmp.path}/cache',
    );
    expect(imds.data, isNull);
    expect(imds.error, isNotNull);

    final fakeMp4 = File('${tmp.path}/evil.mp4')
      ..writeAsStringSync('#EXTM3U\n#EXTINF:1,\nhttp://127.0.0.1/secret\n');
    final playlist = await extractReferenceVideoAssets(
      localPath: fakeMp4.path,
      cacheDir: '${tmp.path}/cache',
    );
    expect(playlist.data, isNull);
    expect(playlist.error, contains('container'));
  });

  test('classifyVideoCadence distinguishes ones, twos, threes, holds, and undersampled', () {
    expect(
      classifyVideoCadence(List.filled(12, 3.0), 24, 24),
      startsWith('ones'),
    );
    // 2s: alternating move/hold (50% held)
    final twos = [for (var i = 0; i < 12; i++) i.isEven ? 4.0 : 0.05];
    expect(classifyVideoCadence(twos, 24, 24), startsWith('twos'));
    // 3s: 1 move, 2 holds (66.7% held)
    final threes = [for (var i = 0; i < 12; i++) i % 3 == 0 ? 4.0 : 0.05];
    expect(classifyVideoCadence(threes, 24, 24), startsWith('threes'));
    // Mostly static
    expect(
      classifyVideoCadence(List.filled(12, 0.05), 24, 24),
      startsWith('mostly_static'),
    );
    // Undersampled (6fps sample of 24fps source)
    expect(
      classifyVideoCadence(List.filled(12, 3.0), 6, 24),
      startsWith('undersampled'),
    );
  });

  test(
    'analyze_reference schema and instructions advertise video FX tools',
    () {
      final schemas = MotoliiMcpBridge.toolSchemas();
      final ref = schemas.firstWhere((s) => s['name'] == 'analyze_reference');
      final props =
          (ref['inputSchema'] as Map<String, Object?>)['properties']
              as Map<String, Object?>;
      expect(
        props.keys,
        containsAll(['path', 'url', 'from', 'duration', 'fps', 'crop']),
      );
      expect(motoliiMcpInstructions, contains('diffSheetPath'));
      expect(motoliiMcpInstructions, contains('opticalMetrics'));
    },
  );

  test('extractReferenceVideoAssets and analyzeExtractedVideoReference measure flash, bloom, and diff sheet', () async {
    final ffmpeg = await _findFfmpeg();
    if (ffmpeg == null) return;

    final tmp = await Directory.systemTemp.createTemp('motolii_vid_ref_test_');
    addTearDown(() async {
      if (tmp.existsSync()) await tmp.delete(recursive: true);
    });

    // Generate a 1s 12fps synthetic clip: dark gray frames with a bright white
    // flash burst between t=0.40s and t=0.55s, plus a brief audio pulse.
    final videoPath = '${tmp.path}/synthetic.mp4';
    final gen = await Process.run(ffmpeg, [
      '-y',
      '-v',
      'error',
      '-f',
      'lavfi',
      '-i',
      "color=c=#18181c:s=320x180:r=12:d=1.0,drawbox=x=80:y=40:w=160:h=100:color=white:t=fill:enable='between(t,0.40,0.55)'",
      '-f',
      'lavfi',
      '-i',
      "aevalsrc=if(between(t\\,0.40\\,0.50)\\,0.8*sin(2*PI*440*t)\\,0):s=8000:d=1.0",
      '-c:v',
      'libx264',
      '-pix_fmt',
      'yuv420p',
      '-c:a',
      'aac',
      '-shortest',
      videoPath,
    ]);
    expect(gen.exitCode, 0, reason: '${gen.stderr}');

    final extracted = await extractReferenceVideoAssets(
      localPath: videoPath,
      cacheDir: '${tmp.path}/cache',
      fromSec: 0.0,
      durationSec: 1.0,
      requestedFps: 12.0,
    );
    expect(extracted.error, isNull);
    final data = extracted.data!;
    expect(data.framePaths.length, greaterThanOrEqualTo(8));
    expect(File(data.contactSheetPath).existsSync(), isTrue);
    expect(File(data.diffSheetPath).existsSync(), isTrue);
    expect(data.audioOnsets, isNotEmpty);

    final analysis = await analyzeExtractedVideoReference(data);
    expect(analysis.optical.peakHighlightClipPct, greaterThan(15.0));
    expect(analysis.optical.flashFrames, isNotEmpty);
    expect(analysis.motionSpikes, isNotEmpty);
    expect(analysis.suggestedEffects, isNotEmpty);
    expect(analysis.still, isNotNull);

    final json = analysis.toJson();
    expect(json['kind'], 'video');
    expect(json['diffSheetPath'], isNotEmpty);
    expect(analysis.toPromptSummary(), contains('VIDEO REFERENCE'));
  });
}
