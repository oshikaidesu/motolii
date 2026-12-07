import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/controls/signal_pipe_parser.dart';
import 'package:motolii/widgets/path_morph_shapes.dart';

void main() {
  test('parses numeric beat, solved, muted, and discrete @ pipes', () {
    const raw = '''
scale_x + 1 1.6 beat pulse 0.5
!rotate = -45 45 solved 2 speed 0 12
shape @ circle|star|hexagon|diamond beat step 0.5
''';
    final pipes = parseSignalPipes(raw);
    expect(pipes.length, 3);

    expect(pipes[0].prop, 'scale_x');
    expect(pipes[0].op, '+');
    expect(pipes[0].source, SignalSourceKind.beat);
    expect(pipes[0].badgeShape, PathMorphShape.bloatFlower);
    expect(pipes[0].railKind, WavyRailKind.pulse);
    expect(pipes[0].pillLabel(), '♩ 1/8');

    expect(pipes[1].prop, 'rotate');
    expect(pipes[1].muted, isTrue);
    expect(pipes[1].source, SignalSourceKind.solved);
    expect(pipes[1].railKind, WavyRailKind.zigzag);
    expect(pipes[1].pillLabel(layerNames: const {2: 'Ball'}), '← Ball · Speed');

    expect(pipes[2].isDiscrete, isTrue);
    expect(pipes[2].discreteTags, ['circle', 'star', 'hexagon', 'diamond']);
    expect(pipes[2].badgeShape, PathMorphShape.scallopCookie);
    expect(pipes[2].railKind, WavyRailKind.step);
    expect(pipes[2].pillLabel(), '↻ 1/8');
  });

  test('upsert and remove preserve untouched pipes cleanly', () {
    const initial = 'scale_x + 1 2 beat pulse 0.5';
    final updated = upsertSignalPipe(
      initial,
      const SignalPipeSpec(
        prop: 'rotate',
        op: '=',
        outLo: -30,
        outHi: 30,
        source: SignalSourceKind.wave,
        args: ['sin', '2'],
      ),
    );
    expect(parseSignalPipes(updated).length, 2);
    expect(signalPipeFor(updated, 'rotate')?.pillLabel(), '~ Sin 2Hz');

    final removed = removeSignalPipe(updated, 'scale_x');
    expect(parseSignalPipes(removed).length, 1);
    expect(signalPipeFor(removed, 'scale_x'), isNull);
  });

  test('buildLayerFlowSummary is empty at rest and compact when connected', () {
    expect(buildLayerFlowSummary(signalsRaw: ''), '');
    final summary = buildLayerFlowSummary(
      signalsRaw:
          'scale_x + 1 2 beat pulse 0.5\nrotate = 0 90 solved 2 speed 0 8',
      temporalMode: 'slitscan',
      depositField: 'mask_bus',
      depositHide: true,
      layerNames: const {2: 'Ball'},
    );
    expect(summary, contains('IN ← ♩ 1/8, Ball · Speed'));
    expect(summary, contains('BUF · Slitscan'));
    expect(summary, contains('OUT → mask_bus (Bus Only)'));
  });
}
