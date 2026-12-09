// Tests unified Noise (Scatter/Wiggle) signal pipe helpers, keyframeable Amount/Evolution popover, and Transform row entry.
import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/noise_modulator.dart';
import 'package:motolii/inspector/group/group_body.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/signal_pipes.dart';
import 'package:motolii/inspector/values_card.dart';

InspectorEdits _noopEdits({
  void Function(Map<String, String> changed)? onWords,
  void Function(Map<String, double> changed)? onValues,
}) => InspectorEdits(
  onRoute: (_) {},
  onAim: (_) {},
  onWords: (w, {required live}) {
    if (!live) onWords?.call(w);
    return true;
  },
  onAnimateAll: (_) {},
  onValues: (v, {required live}) {
    if (!live) onValues?.call(v);
  },
  onDrop: () {},
  onKey: (_, _) {},
  together: (tells) => tells(),
);

void main() {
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

  test('upsertNoiseModPipes writes synchronized independent seeds for Position and shared seed for linked Scale', () {
    final posRaw = upsertNoiseModPipes(
      rawSignals: 'opacity + 0 1 beat pulse 1 0 4',
      props: const ['x', 'y'],
      groupKey: 'position',
      speed: 0,
      seed: 1.25,
      independentSeeds: true,
    );
    final posLines = parseSignalLines(posRaw);
    expect(posLines.length, 3);
    expect(posLines[0].pipe!.prop, 'opacity');
    expect(posLines[1].pipe!.prop, 'x');
    expect(posLines[2].pipe!.prop, 'y');
    expect(posLines[1].pipe!.amtProp, 'position_mod_amount');
    expect(posLines[2].pipe!.amtProp, 'position_mod_amount');
    expect(posLines[1].pipe!.phaseProp, 'position_mod_phase');
    expect(posLines[1].pipe!.args[2], isNot(posLines[2].pipe!.args[2]));

    final scaleRaw = upsertNoiseModPipes(
      rawSignals: '',
      props: const ['scale_x', 'scale_y'],
      groupKey: 'scale',
      speed: 1.5,
      seed: 5.0,
      independentSeeds: false,
    );
    final scaleLines = parseSignalLines(scaleRaw);
    expect(scaleLines[0].pipe!.args[2], scaleLines[1].pipe!.args[2]);

    final removed = upsertNoiseModPipes(
      rawSignals: posRaw,
      props: const ['x', 'y'],
      groupKey: 'position',
      speed: 0,
      seed: 1.25,
      independentSeeds: true,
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

  testWidgets(
    'InlineNoiseModulator shuffles seed, mutes, removes, and commits Hz scrub once on drop',
    (tester) async {
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);

      var latestSignals = upsertNoiseModPipes(
        rawSignals: '',
        props: const ['x'],
        groupKey: 'x',
        speed: 0.0,
        seed: 1.25,
        independentSeeds: false,
      );
      final previews = <String?>[];
      var wordCommits = 0;

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 260,
            child: InspectorHost(
              layer: const InspectedLayer(kind: Kind.group, title: 'Group'),
              snapshot: InspectorSnapshot(
                numbers: {
                  InspectorKey.value('x_mod_amount'): 120.0,
                  InspectorKey.value('x_mod_phase'): 0.0,
                },
                words: {InspectorKey.value('signals'): latestSignals},
              ),
              actions: CardActions(onPreviewSignals: previews.add),
              edits: _noopEdits(
                onWords: (w) {
                  wordCommits++;
                  latestSignals =
                      w[InspectorKey.value('signals')] ?? latestSignals;
                },
              ),
              live: live,
              child: const InlineNoiseModulator(
                showTargetLabel: true,
                target: SignalPopoverTarget(
                  label: 'Position X',
                  props: ['x'],
                  groupKey: 'x',
                  unit: 'px',
                ),
              ),
            ),
          ),
        ),
      );

      // 1. Scrubbing Hz previews live without committing until pointer-up (1 commit total).
      final hz = find.byKey(const ValueKey('inline-speed:x'));
      final start = tester.getCenter(hz);
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryButton,
      );
      await mouse.addPointer(location: start);
      await mouse.down(start);
      await tester.pump();
      await mouse.moveTo(start + const Offset(20, 0));
      await tester.pump();
      await mouse.moveTo(start + const Offset(40, 0));
      await tester.pump();
      expect(wordCommits, 0);
      await mouse.up();
      await tester.pump();
      expect(
        previews.any((p) => p != null && p.contains('wave noise')),
        isTrue,
      );
      expect(wordCommits, 1);

      // 2. Shuffle changes seed.
      final beforeShuffle = latestSignals;
      await tester.tap(find.byKey(const ValueKey('inline-reseed:x')));
      await tester.pump();
      expect(latestSignals, isNot(beforeShuffle));

      // 3. Mute toggles !+ prefix.
      await tester.tap(find.byKey(const ValueKey('inline-noise-mute:x')));
      await tester.pump();
      expect(latestSignals, contains('!+'));

      // 4. Remove clears noise line.
      await tester.tap(find.byKey(const ValueKey('inline-noise-remove:x')));
      await tester.pump();
      expect(latestSignals, isEmpty);
    },
  );

  testWidgets(
    'GroupBody renders 1-property collapsible Noise rows and InspectorPanel supports multi-card pinning',
    (tester) async {
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);

      var latestSignals = upsertNoiseModPipes(
        rawSignals: '',
        props: const ['x'],
        groupKey: 'x',
        speed: 0.0,
        seed: 1.25,
        independentSeeds: false,
      );
      latestSignals = upsertNoiseModPipes(
        rawSignals: latestSignals,
        props: const ['y'],
        groupKey: 'y',
        speed: 0.5,
        seed: 72.55,
        independentSeeds: false,
      );

      final groupCard = CardDeclaration('Group', '''
struct Params {
  /// @label(Apply) @ui(select) @words(composite each)
  group_apply: f32,
}
''', toneOf: () => const Color(0xFF7B9DFF));
      final blurCard = CardDeclaration('Blur', '''
struct Params {
  /// @label(Radius) @ui(bar) @range(0, 100) @unit(px) @default(12)
  radius: f32,
}
''', toneOf: () => const Color(0xFF7B9DFF));

      final pinned = <String>{'Group', 'Blur'};
      var picking = false;
      final pickedProps = <String>[];

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (_) => StatefulBuilder(
                  builder: (context, setState) => Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 280,
                      height: 600,
                      child: InspectorHost(
                        layer: InspectedLayer(
                          kind: Kind.group,
                          title: 'Group',
                          cards: [groupCard, blurCard],
                        ),
                        snapshot: InspectorSnapshot(
                          numbers: {
                            InspectorKey.value('group_apply'): 1.0,
                            InspectorKey.value('x_mod_amount'): 120.0,
                            InspectorKey.value('x_mod_phase'): 0.0,
                            InspectorKey.value('y_mod_amount'): 80.0,
                            InspectorKey.value('y_mod_phase'): 0.5,
                            InspectorKey.value('radius'): 12.0,
                          },
                          words: {InspectorKey.value('signals'): latestSignals},
                        ),
                        actions: CardActions(
                          isCardPinned: pinned.contains,
                          onToggleCardPin: (name) => setState(() {
                            if (!pinned.remove(name)) pinned.add(name);
                          }),
                          pickingProp: picking,
                          propPickActive: picking,
                          onTogglePickProp: () =>
                              setState(() => picking = !picking),
                          onCancelPickProp: () =>
                              setState(() => picking = false),
                          onPickProp: (prop, {min, max, keepPicking = false}) =>
                              setState(() {
                                pickedProps.add(prop);
                                if (!keepPicking) picking = false;
                              }),
                        ),
                        edits: _noopEdits(
                          onWords: (w) => latestSignals =
                              w[InspectorKey.value('signals')] ?? latestSignals,
                        ),
                        live: live,
                        child: InspectorPanel(width: 280, height: 600),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();

      // Both Group and Blur cards live inside the top pinned dock simultaneously.
      final dock = find.byKey(const ValueKey('inspector-pinned-dock'));
      expect(dock, findsOneWidget);
      expect(
        find.descendant(
          of: dock,
          matching: find.byKey(const ValueKey('card-pin:Group')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: dock,
          matching: find.byKey(const ValueKey('card-pin:Blur')),
        ),
        findsOneWidget,
      );

      // Separate 1-property rows for X and Y inside GroupBody.
      expect(find.byKey(const ValueKey('inline-noise:x')), findsOneWidget);
      expect(find.byKey(const ValueKey('inline-noise:y')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('inline-amt:v_x_mod_amount')),
        findsOneWidget,
      );

      // Folding X hides only X's fields while Y stays expanded.
      await tester.tap(find.byKey(const ValueKey('inline-noise-fold:x')));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('inline-amt:v_x_mod_amount')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('inline-amt:v_y_mod_amount')),
        findsOneWidget,
      );

      // Removing X clears only X, leaving Y intact.
      await tester.tap(find.byKey(const ValueKey('inline-noise-remove:x')));
      await tester.pump();
      expect(find.byKey(const ValueKey('inline-noise:x')), findsNothing);
      expect(find.byKey(const ValueKey('inline-noise:y')), findsOneWidget);

      // Unpinning Blur moves it out of the top dock into the lower stack while Group remains pinned.
      await tester.tap(find.byKey(const ValueKey('card-pin:Blur')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: dock,
          matching: find.byKey(const ValueKey('card-pin:Blur')),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: dock,
          matching: find.byKey(const ValueKey('card-pin:Group')),
        ),
        findsOneWidget,
      );
      expect(find.byType(GroupBody), findsOneWidget);
      expect(find.byType(ValuesCard), findsNWidgets(2));

      // Click-to-Pick arms pick mode; clicking Blur's Radius in the lower list links it and exits pick mode.
      final pickBtn = find.byKey(const ValueKey('group-pick-prop'));
      await tester.ensureVisible(pickBtn);
      await tester.pumpAndSettle();
      await tester.tap(pickBtn);
      await tester.pump();
      expect(picking, isTrue);
      await tester.tap(find.text('Radius'));
      await tester.pump();
      expect(pickedProps, ['radius']);
      expect(picking, isFalse);
    },
  );
}
