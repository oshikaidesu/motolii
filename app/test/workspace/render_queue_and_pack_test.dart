import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/project/motolii_pack.dart'
    show isMotoliiPackPath;
import 'package:motolii/workspace/state/document/render_queue.dart';
import 'package:motolii/workspace/state/extensions/pack_service.dart'
    show isDroppedShelfPluginPath;

void main() {
  test(
    'RenderQueueController runs pending jobs sequentially and retries failures',
    () async {
      final q = RenderQueueController();
      final a = q.enqueue(
        outputPath: '/tmp/mv_16x9.mp4',
        height: 1080,
        rate: 60,
        mbps: 16,
        blur: 8,
        alpha: 0,
      );
      final b = q.enqueue(
        outputPath: '/tmp/mv_audio.wav',
        height: 0,
        rate: 0,
        mbps: 0,
        blur: 0,
        alpha: 0,
      );
      expect(q.pendingCount, 2);

      var failOnce = true;
      final executed = <String>[];
      final firstPass = await q.runAll((item) async {
        executed.add(item.fileName);
        if (item.id == b.id && failOnce) {
          failOnce = false;
          return (ok: false, cancelled: false, error: 'disk full');
        }
        return (ok: true, cancelled: false, error: '');
      });

      expect(firstPass, 1);
      expect(executed, ['mv_16x9.mp4', 'mv_audio.wav']);
      expect(a.status, RenderJobStatus.done);
      expect(b.status, RenderJobStatus.failed);
      expect(b.error, 'disk full');

      q.retry(b.id);
      expect(b.status, RenderJobStatus.pending);
      final secondPass = await q.runAll(
        (_) async => (ok: true, cancelled: false, error: ''),
      );
      expect(secondPass, 1);
      expect(b.status, RenderJobStatus.done);

      q.clearFinished();
      expect(q.items, isEmpty);
    },
  );

  test('isMotoliiPackPath accepts both .vism and .motoliipack', () {
    expect(isMotoliiPackPath('/tmp/fx.vism'), isTrue);
    expect(isMotoliiPackPath('/tmp/mv_bundle.motoliipack'), isTrue);
    expect(isMotoliiPackPath('/tmp/MV_BUNDLE.MOTOLIIPACK'), isTrue);
    expect(isMotoliiPackPath('/tmp/video.mp4'), isFalse);
  });

  test('isDroppedShelfPluginPath matches AviUtl2 scripts and AE plugins', () {
    expect(isDroppedShelfPluginPath('/tmp/glitch.anm2'), isTrue);
    expect(isDroppedShelfPluginPath('/tmp/particle.obj2'), isTrue);
    expect(isDroppedShelfPluginPath('/tmp/DeepGlow2.plugin'), isTrue);
    expect(isDroppedShelfPluginPath('/tmp/OpticalFlares.aex'), isTrue);
    expect(isDroppedShelfPluginPath('/tmp/footage.mov'), isFalse);
  });
}
