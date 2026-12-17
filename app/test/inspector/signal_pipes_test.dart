// Pure-Dart unit tests for per-layer `signals` parsing, repair, presets, diff merging, and noise modulators.
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart';

void main() {
  setUp(() {
    SignalPipeMemory.last = null;
  });

  group('signal_pipes parser/serializer', () {
    test(
      'round-trips all operators, muted lines, comments, and unknown lines',
      () {
        const raw = '''
# user note
radius + 0 12 wave sine 1 0 0
intensity !* 0.5 1.5 beat pulse 2 0 4
mode ~ morph circle 0 1 audio 3 1.5 0.05
state @ a|b|c 0 1 ref 4 rotate 0 100
unknown_syntax_kept_verbatim
''';
        final lines = parseSignalLines(raw);
        expect(lines.length, 6);
        expect(lines[0].pipe, isNull);
        expect(lines[1].pipe?.op, '+');
        expect(lines[1].pipe?.muted, isFalse);
        expect(lines[2].pipe?.op, '*');
        expect(lines[2].pipe?.muted, isTrue);
        expect(lines[3].pipe?.op, '~');
        expect(lines[3].pipe?.extraTokens, ['morph', 'circle']);
        expect(lines[3].pipe?.refLayerId, 3);
        expect(lines[4].pipe?.op, '@');
        expect(lines[4].pipe?.extraTokens, ['a|b|c']);
        expect(lines[4].pipe?.refLayerId, 4);
        expect(lines[5].pipe, isNull);
        expect(serializeSignalLines(lines), raw.trim());
      },
    );

    test('detects and batch-repairs broken layer references', () {
      const raw =
          'radius + 0 12 ref 9 x 0 100\nintensity + 0 0.5 audio 9 1.5 0.05';
      final lines = parseSignalLines(raw);
      expect(lines[0].pipe!.isBroken({1, 2}), isTrue);
      expect(lines[0].pipe!.isBroken({9}), isFalse);

      final fixed = repairSignalLayerRef(raw, 9, 2);
      expect(
        fixed,
        'radius + 0 12 ref 2 x 0 100\nintensity + 0 0.5 audio 2 1.5 0.05',
      );
    });

    test('defaultSignalRange converts display px/% into engine units', () {
      final (xLo, xHi) = defaultSignalRange(
        current: 960.0,
        unitScale: 540.0,
        unitOffset: 960.0,
      );
      expect(xLo, 0.0);
      expect(xHi, greaterThan(0.05));
      expect(xHi, lessThan(1.0));

      final (oLo, oHi) = defaultSignalRange(
        min: 0.0,
        max: 100.0,
        current: 100.0,
        unitScale: 100.0,
        unitOffset: 0.0,
      );
      expect(oLo, 0.0);
      expect(oHi, closeTo(0.25, 1e-6));

      final (yLo, yHi) = defaultSignalRange(
        min: 0.0,
        max: 1080.0,
        op: '=',
        unitScale: -540.0,
        unitOffset: 540.0,
      );
      expect(yLo, closeTo(-1.0, 1e-6));
      expect(yHi, closeTo(1.0, 1e-6));

      final presets = signalPresetsFor(
        current: 960.0,
        unitScale: 540.0,
        unitOffset: 960.0,
        layers: const [(id: 7, name: 'Target', hasAudio: false)],
      );
      final refPreset = presets.firstWhere((p) => p.source == 'ref');
      expect(refPreset.args, ['7', 'x', '-1', '1']);
      expect(refPreset.hi, lessThan(1.0));
    });

    test('mergeSignalsDiff preserves unrelated peer pipes and patches only changed props', () {
      const oldLead = 'x + 0 10 wave sine 1 0 0';
      const newLead =
          'x + 0 10 wave sine 1 0 0\nopacity + 0 0.5 beat pulse 1 0 4';
      const peerExisting =
          'rotate + 0 45 wave noise 2 0 0\nopacity + 0 0.2 wave tri 1 0 0';

      final merged = mergeSignalsDiff(oldLead, newLead, peerExisting);
      expect(
        merged,
        'rotate + 0 45 wave noise 2 0 0\nopacity + 0 0.5 beat pulse 1 0 4',
      );

      final removed = mergeSignalsDiff(
        oldLead,
        '',
        'rotate + 0 45 wave noise 2 0 0\nx + 0 5 wave sine 1 0 0',
      );
      expect(removed, 'rotate + 0 45 wave noise 2 0 0');
    });

    test('signalPresetsFor emits valid engine wave/index sub-modes', () {
      final presets = signalPresetsFor(min: 0, max: 100);
      final waveRandom = presets.firstWhere((p) => p.id == 'wave-random');
      expect(waveRandom.args.first, 'noise');
      final indexStagger = presets.firstWhere((p) => p.id == 'index-stagger');
      expect(indexStagger.args.first, 'stagger');
    });

    test('audio bands, field layer follow, and solved presets round-trip', () {
      final bass = parseSignalLine('x + 0 100 audio bass 7 1.5 0.05')!;
      expect(bass.refLayerId, 7);
      expect(bass.shortSource({7: 'BGM'}), 'audio:bass:BGM');
      expect(
        repairSignalLayerRef(bass.serialize(), 7, 12),
        'x + 0 100 audio bass 12 1.5 0.05',
      );

      final field = parseSignalLine('y + 0 50 field radial layer:9 1.5')!;
      expect(field.refLayerId, 9);
      expect(field.shortSource({9: 'Null'}), 'field:Null');
      expect(
        repairSignalLayerRef(field.serialize(), 9, 14),
        'y + 0 50 field radial layer:14 1.5',
      );

      final presets = signalPresetsFor(
        min: 0,
        max: 100,
        layers: const [(id: 3, name: 'Drums', hasAudio: true)],
      );
      expect(presets.any((p) => p.id == 'audio-bass'), isTrue);
      expect(presets.any((p) => p.id == 'audio-onset'), isTrue);
      expect(presets.any((p) => p.id == 'solved-impact'), isTrue);
      expect(presets.any((p) => p.id == 'field-layer-3'), isTrue);
    });
  });

  group('Noise modulator pipes (Scatter / Wiggle)', () {
    test('SignalPipe round-trips amt= and phase= modulator modifiers', () {
      final p = buildNoiseModPipe(
        prop: 'x',
        amtProp: 'position_mod_amount',
        phaseProp: 'position_mod_phase',
        speed: 0.5,
        seed: 12.25,
      );
      final raw = p.serialize();
      expect(raw, contains('amt=position_mod_amount'));
      expect(raw, contains('phase=position_mod_phase'));

      final parsed = parseSignalLine(raw)!;
      expect(parsed.prop, 'x');
      expect(parsed.source, 'wave');
      expect(parsed.amtProp, 'position_mod_amount');
      expect(parsed.phaseProp, 'position_mod_phase');
      expect(isNoiseModPipe(parsed), isTrue);
      expect(parsed.serialize(), raw);
    });

    test('upsertNoiseModPipes writes and removes Noise pipes while preserving other signals', () {
      final posRaw = upsertNoiseModPipes(
        rawSignals: 'opacity + 0 1 beat pulse 1 0 4',
        props: const ['x', 'y'],
        groupKey: 'position',
        speed: 0,
        seed: 1.25,
      );
      final posLines = parseSignalLines(posRaw);
      expect(posLines.length, 3);
      expect(posLines[0].pipe!.prop, 'opacity');
      expect(posLines[1].pipe!.prop, 'x');
      expect(posLines[2].pipe!.prop, 'y');
      expect(posLines[1].pipe!.minProp, 'position_mod_min');
      expect(posLines[1].pipe!.amtProp, 'position_mod_amount');
      expect(posLines[2].pipe!.amtProp, 'position_mod_amount');
      expect(posLines[1].pipe!.phaseProp, 'position_mod_phase');

      final removed = upsertNoiseModPipes(
        rawSignals: posRaw,
        props: const ['x', 'y'],
        groupKey: 'position',
        speed: 0,
        seed: 1.25,
        remove: true,
      );
      expect(parseSignalLines(removed).length, 1);
      expect(parseSignalLines(removed).single.pipe!.prop, 'opacity');
    });

    test('formatModLaneLabel & modAmountRangeFor handle effects and transforms cleanly', () {
      expect(formatModLaneLabel('position_mod_min'), 'Position Min');
      expect(formatModLaneLabel('position_mod_amount'), 'Position Max');
      expect(formatModLaneLabel('position_mod_phase'), 'Position Evolution');
      expect(formatModLaneLabel('rotate_mod_amount'), 'Rotation Max');
      expect(formatModLaneLabel('scale_mod_phase'), 'Scale Evolution');
      expect(
        formatModLaneLabel('a1b2c3:js_blur_size_mod_amount'),
        'Blur Size Max',
      );
      expect(
        formatModLaneLabel('a1b2c3:effect_opacity_mod_phase'),
        'Effect Opacity Evolution',
      );

      final fxRange = modAmountRangeFor('a1b2c3:js_strength', min: 0, max: 1);
      expect(fxRange.max, 1.0);
      expect(fxRange.dec, 2);
      expect(defaultModAmountFor('a1b2c3:js_strength', min: 0, max: 1), 0.25);

      final scatterPipe = buildNoiseModPipe(
        prop: 'a1b2c3:js_strength',
        amtProp: 'a1b2c3:js_strength_mod_amount',
        phaseProp: 'a1b2c3:js_strength_mod_phase',
        speed: 0.0,
      );
      expect(scatterPipe.shortSource(), 'scatter');
      final wigglePipe = buildNoiseModPipe(
        prop: 'a1b2c3:js_strength',
        amtProp: 'a1b2c3:js_strength_mod_amount',
        phaseProp: 'a1b2c3:js_strength_mod_phase',
        speed: 1.0,
      );
      expect(wigglePipe.shortSource(), 'wiggle');
    });

    test('round-trips compound .x/.y axes and updates source args cleanly', () {
      const raw = 'center.x + 0 0.5 wave sine 1.5 0.25 0';
      final pipe = parseSignalLine(raw)!;
      expect(pipe.prop, 'center.x');
      expect(pipe.serialize(), raw);

      final waveArgs = signalArgFieldsOf(pipe);
      expect(waveArgs.map((a) => a.key).toList(), ['hz', 'phase']);
      expect(waveArgs[0].value, 1.5);
      expect(waveArgs[1].value, 0.25);

      final faster = updateSignalArg(pipe, waveArgs[0].argIndex, 3.0);
      expect(faster.serialize(), 'center.x + 0 0.5 wave sine 3 0.25 0');

      final bass = parseSignalLine('scale_x + 0 0.4 audio bass 2 1.5 0.05')!;
      final bassArgs = signalArgFieldsOf(bass);
      expect(bassArgs.map((a) => a.key).toList(), ['gain', 'smooth']);
      expect(
        updateSignalArg(bass, bassArgs[1].argIndex, 0.12).serialize(),
        'scale_x + 0 0.4 audio bass 2 1.5 0.12',
      );
    });

    test('round-trips ease=, pulse, syncs schema JSON, and promotes to JS', () {
      const raw =
          'scale_x + 0 0.5 audio bass 0 1.5 0.05 ease=outBack pulse=0.5';
      final pipe = parseSignalLine(raw)!;
      expect(pipe.ease, 'outBack');
      expect(pipe.pulse, 0.5);
      expect(pipe.serialize(), raw);

      final customPulse = pipe.copyWith(pulse: 0.75);
      expect(
        customPulse.serialize(),
        'scale_x + 0 0.5 audio bass 0 1.5 0.05 ease=outBack pulse=0.75',
      );
      expect(parseSignalLine(customPulse.serialize())?.pulse, 0.75);

      addTearDown(SignalSchema.resetDefaults);
      SignalSchema.syncFromSchemaJson(
        '{"signals":{"sources":["wave","audio","custom_src"],"audio_bands":["rms","bass"],"easings":["linear","outBack","elastic"]}}',
      );
      expect(SignalSchema.sources, contains('custom_src'));
      expect(SignalSchema.easings, contains('outBack'));

      final js = generateJsFromSignalPipe(pipe);
      expect(js, contains('function each(i, n, t, k, at)'));
      expect(js, contains('audio.bass'));
      expect(js, contains("ease('Overshoot', raw)"));
      expect(js, contains('scale_x: 1 + v'));
    });
  });
}
