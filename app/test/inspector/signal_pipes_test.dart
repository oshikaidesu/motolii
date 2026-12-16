// Unit and widget tests for per-layer `signals` parsing, left-edge socket dot, hover preview, and card footer.
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart';

import 'wgsl_card_fixture.dart' show wgslCard;

const _blurCard = '''
struct Params {
  /// @label(Radius) @ui(bar) @range(0, 64) @unit(px) @default(12)
  radius: f32,
  /// @label(Intensity) @ui(bar) @range(0, 1) @default(0.5)
  intensity: f32,
}
''';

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
  });

  group('ValuesCard + left-edge signal dot UX', () {
    Widget harness({
      required String initialSignals,
      required ValueChanged<String> onCommitted,
      required ValueChanged<String?> onPreview,
      List<MacroLayerChoice> layers = const [
        (id: 2, name: 'Drums', hasAudio: true),
        (id: 3, name: 'Hero', hasAudio: false),
      ],
      double? Function(String prop)? baseValueOf,
    }) {
      final card = wgslCard(
        'Blur',
        _blurCard,
        toneOf: () => const Color(0xFF9AA4B2),
      );
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      return Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(
          initialEntries: [
            OverlayEntry(
              builder: (_) => Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 300,
                  child: InspectorHost(
                    layer: InspectedLayer(
                      kind: LayerKind.shape,
                      title: 'Card',
                      cards: [card],
                    ),
                    snapshot: InspectorSnapshot(
                      numbers: {'v_radius': 18.0, 'v_intensity': 0.5},
                      words: {InspectorKey.value('signals'): initialSignals},
                    ),
                    actions: CardActions(
                      layerChoices: () => layers,
                      onPreviewSignals: onPreview,
                      baseValueOf: baseValueOf,
                    ),
                    edits: InspectorEdits(
                      onValues: (_, {required live}) {},
                      onDrop: () {},
                      onKey: (_, _) {},
                      onWords: (changed, {required live}) {
                        if (!live) {
                          final s = changed[InspectorKey.value('signals')];
                          if (s != null) onCommitted(s);
                        }
                        return true;
                      },
                      onAnimateAll: (_) {},
                      together: (f) => f(),
                      onRoute: (_) {},
                      onAim: (_) {},
                    ),
                    live: live,
                    child: ValuesCard(card),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    testWidgets(
      'hides footer when empty, previews on menu hover, commits on click',
      (tester) async {
        String? committed;
        final previews = <String?>[];
        await tester.pumpWidget(
          harness(
            initialSignals: '',
            onCommitted: (s) => committed = s,
            onPreview: previews.add,
          ),
        );
        await tester.pump();

        expect(find.byKey(const ValueKey('card-signals:Blur')), findsNothing);
        expect(
          find.byKey(const ValueKey('signal-dot:v_radius')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const ValueKey('signal-dot:v_radius')));
        await tester.pumpAndSettle();

        final waveItem = find.byKey(const ValueKey('sig-add-wave-sine:radius'));
        expect(waveItem, findsOneWidget);

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(tester.getCenter(waveItem));
        await tester.pump();
        expect(
          previews.any((p) => p != null && p.contains('radius +')),
          isTrue,
        );

        await tester.tap(waveItem);
        await tester.pumpAndSettle();
        expect(committed, contains('radius + 0 16 wave sine 1 0 0'));
        expect(previews.last, isNull);
      },
    );

    testWidgets(
      'renders 1-line footer, toggles mute on click, and repairs broken ref',
      (tester) async {
        String? committed;
        await tester.pumpWidget(
          harness(
            initialSignals: 'radius + 0 16 wave sine 1 0 0\nintensity + 0 0.5 ref 99 x 0 100',
            onCommitted: (s) => committed = s,
            onPreview: (_) {},
            baseValueOf: (p) => p == 'radius' ? 12.0 : null,
          ),
        );
        await tester.pump();

        expect(find.byKey(const ValueKey('card-signals:Blur')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('card-signal-dot:Blur')),
          findsOneWidget,
        );

        // Left-click first chip toggles `!` mute.
        await tester.tap(
          find.byKey(const ValueKey('card-signal-chip:radius:0')),
        );
        await tester.pump();
        expect(committed, contains('radius !+ 0 16 wave sine 1 0 0'));

        // Left-click broken chip opens Fix menu and repairs reference.
        await tester.tap(
          find.byKey(const ValueKey('card-signal-chip:intensity:1')),
        );
        await tester.pumpAndSettle();
        final fixItem = find.byKey(const ValueKey('footer-fix-1-2'));
        expect(fixItem, findsOneWidget);
        await tester.tap(fixItem);
        await tester.pumpAndSettle();
        expect(committed, contains('intensity + 0 0.5 ref 2 x 0 100'));
      },
    );

    testWidgets(
      'Option-clicking left-edge dot connects last used signal in 1 click',
      (tester) async {
        String? committed;
        SignalPipeMemory.remember(
          'Beat · Pulse',
          const SignalPipe(
            prop: 'radius',
            muted: false,
            op: '+',
            lo: 0,
            hi: 16,
            source: 'beat',
            args: ['pulse', '1', '0', '4'],
          ),
        );
        await tester.pumpWidget(
          harness(
            initialSignals: '',
            onCommitted: (s) => committed = s,
            onPreview: (_) {},
          ),
        );
        await tester.pump();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.tap(find.byKey(const ValueKey('signal-dot:v_intensity')));
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.pump();

        expect(committed, contains('intensity + 0 0.25 beat pulse 1 0 4'));
      },
    );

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
}
