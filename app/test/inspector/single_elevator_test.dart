// Widget tests for Step 1 Single Elevator alignment:
// - Compound .x/.y and unconnected compact fields expose Signal sockets
// - Regular ValuesCard signal footer expands inline for direct editing
// - Group(Each) exposes non-destructive Delay / Timing / From controls
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/cards/text/text_typeset_bar.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/inspector/values_card.dart';

typedef _Live =
    ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>;

InspectorEdits _edits({
  void Function(Map<String, double> changed)? onValues,
  void Function(Map<String, String> changed)? onWords,
}) => InspectorEdits(
  onValues: (m, {required live}) => onValues?.call(m),
  onDrop: () {},
  onKey: (_, _) {},
  onWords: (m, {required live}) {
    onWords?.call(m);
    return true;
  },
  onAnimateAll: (_) {},
  together: (fn) => fn(),
  onRoute: (_) {},
  onAim: (_) {},
);

Widget _wrapHost({
  required InspectedLayer layer,
  required InspectorSnapshot snapshot,
  required _Live live,
  required Widget child,
  CardActions actions = const CardActions(),
  InspectorEdits? edits,
}) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(size: Size(360, 800)),
    child: SizedBox(
      width: 320,
      child: InspectorHost(
        layer: layer,
        snapshot: snapshot,
        actions: actions,
        edits: edits ?? _edits(),
        live: live,
        child: child,
      ),
    ),
  ),
);

void main() {
  testWidgets(
    'compound .x/.y and unconnected compact fields show Signal sockets',
    (tester) async {
      final live = _Live((const {}, const {}));
      addTearDown(live.dispose);

      const pCenter = Parameter(
        id: 'center',
        label: 'Center',
        look: ParameterLook.scrub,
        min: 0,
        max: 1,
        def: 0.5,
        dec: 2,
      );
      const pX = Parameter(
        id: 'x',
        label: 'X',
        look: ParameterLook.scrub,
        min: -1000,
        max: 1000,
        def: 0,
      );
      final card = CardDeclaration.fromParams('Effect', const [
        pCenter,
        pX,
      ], toneOf: () => const Color(0xFF5588FF));

      await tester.pumpWidget(
        _wrapHost(
          layer: InspectedLayer(kind: LayerKind.shape, cards: [card]),
          snapshot: const InspectorSnapshot(
            numbers: {'v_center.x': 0.5, 'v_x': 12.0},
          ),
          live: live,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: const [
              RowInfo(
                keys: KeyframeState.off,
                child: InspectorNumberField(
                  pCenter,
                  id: 'v_center.x',
                  caption: 'Center X',
                ),
              ),
              RowInfo(
                keys: KeyframeState.off,
                child: InspectorNumberField(
                  pX,
                  id: 'v_x',
                  caption: 'X',
                  compact: true,
                ),
              ),
            ],
          ),
        ),
      );

      expect(
        find.byKey(const ValueKey('signal-dot:v_center.x')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('signal-dot:v_x')), findsOneWidget);
    },
  );

  testWidgets(
    'CardSignalFooter expands inline on click and edits mode, mute, and removal',
    (tester) async {
      final live = _Live((const {}, const {}));
      addTearDown(live.dispose);

      final writes = <Map<String, String>>[];
      final promoted = <(int, String)>[];
      const pRadius = Parameter(
        id: 'radius',
        label: 'Radius',
        look: ParameterLook.bar,
        min: 0,
        max: 100,
        def: 10,
      );
      final card = CardDeclaration.fromParams('Blur', const [
        pRadius,
      ], toneOf: () => const Color(0xFF5588FF));

      await tester.pumpWidget(
        _wrapHost(
          layer: InspectedLayer(kind: LayerKind.shape, cards: [card]),
          snapshot: const InspectorSnapshot(
            numbers: {'v_radius': 10.0},
            words: {'v_signals': 'radius + 0 12 wave sine 1 0 0'},
          ),
          live: live,
          actions: CardActions(
            onPromoteSignalToJs: (idx, raw) => promoted.add((idx, raw)),
          ),
          edits: _edits(onWords: writes.add),
          child: SingleChildScrollView(child: ValuesCard(card)),
        ),
      );

      final chip = find.byKey(const ValueKey('card-signal-chip:radius:0'));
      expect(chip, findsOneWidget);
      expect(
        find.byKey(const ValueKey('card-signal-editor:radius:0')),
        findsNothing,
      );

      // Clicking the chip expands the inline editor rather than muting blindly.
      await tester.tap(chip);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('card-signal-editor:radius:0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('card-signal-lo:radius:0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('card-signal-hi:radius:0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('card-signal-hz:radius:0')),
        findsOneWidget,
      );

      // Cycling mode updates the signal line in place.
      await tester.tap(find.byKey(const ValueKey('card-signal-op:radius:0')));
      await tester.pump();
      expect(writes.last, {
        InspectorKey.value('signals'): 'radius * 0 12 wave sine 1 0 0',
      });

      // Toggling 1f Pulse writes the pulse modifier and Ease/JS buttons are present.
      expect(
        find.byKey(const ValueKey('card-signal-ease:radius:0')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('card-signal-pulse:radius:0')),
      );
      await tester.pump();
      expect(writes.last, {
        InspectorKey.value('signals'):
            'radius * 0 12 wave sine 1 0 0 pulse=0.5',
      });

      // Promoting to JS invokes the host callback and closes the inline fold.
      await tester.tap(
        find.byKey(const ValueKey('card-signal-promote:radius:0')),
      );
      await tester.pump();
      expect(promoted.length, 1);
      expect(promoted.single.$1, 0);
      expect(
        find.byKey(const ValueKey('card-signal-editor:radius:0')),
        findsNothing,
      );

      // Re-open and remove clears the signal cleanly.
      await tester.tap(chip);
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('card-signal-remove:radius:0')),
      );
      await tester.pump();
      expect(writes.last, {InspectorKey.value('signals'): ''});
      expect(
        find.byKey(const ValueKey('card-signal-editor:radius:0')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'Group card shows Delay / Timing / From only in Each mode and writes updates',
    (tester) async {
      final live = _Live((const {}, const {}));
      addTearDown(live.dispose);

      final numWrites = <Map<String, double>>[];
      var addedJsMotion = 0;
      final groupCard = CardDeclaration.fromParams('Group', const [
        Parameter(
          id: 'group_apply',
          label: 'Apply',
          look: ParameterLook.choice,
          options: ['Composite', 'Each'],
        ),
        Parameter(id: 'group_links', label: 'Links', look: ParameterLook.scrub),
        Parameter(
          id: 'stagger',
          label: 'Delay',
          look: ParameterLook.bar,
          min: 0,
          max: 3,
          def: 0,
          dec: 2,
          unit: 's',
        ),
        Parameter(
          id: 'stagger_mode',
          label: 'Timing',
          look: ParameterLook.choice,
          options: ['Total', 'Step'],
        ),
        Parameter(
          id: 'stagger_from',
          label: 'From',
          look: ParameterLook.choice,
          options: ['Start', 'Centre', 'End', 'Edges'],
        ),
      ], toneOf: () => const Color(0xFF88AA66));

      await tester.pumpWidget(
        _wrapHost(
          layer: InspectedLayer(kind: LayerKind.group, cards: [groupCard]),
          snapshot: const InspectorSnapshot(
            numbers: {
              'v_group_apply': 0.0,
              'v_stagger': 0.0,
              'v_stagger_mode': 0.0,
              'v_stagger_from': 0.0,
            },
          ),
          live: live,
          actions: CardActions(onAddGroupMotionJs: () => addedJsMotion++),
          edits: _edits(onValues: numWrites.add),
          child: SingleChildScrollView(child: ValuesCard(groupCard)),
        ),
      );

      // Hidden in Composite mode.
      expect(find.byKey(const ValueKey('group-stagger-delay')), findsNothing);
      expect(find.byKey(const ValueKey('group-add-js-motion')), findsNothing);

      // Switching to Each reveals Delay, Total/Step, From, and JS Motion trigger.
      await tester.tap(find.byKey(const ValueKey('group-apply-each')));
      await tester.pump();
      expect(find.byKey(const ValueKey('group-stagger-delay')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-stagger-step')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-stagger-from')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-add-js-motion')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('group-stagger-step')));
      await tester.pump();
      expect(numWrites.any((m) => m['v_stagger_mode'] == 1.0), isTrue);

      await tester.tap(find.byKey(const ValueKey('group-add-js-motion')));
      await tester.pump();
      expect(addedJsMotion, 1);
    },
  );

  testWidgets('TextDetailsPopover exposes Contours split option (index 4)', (
    tester,
  ) async {
    final live = _Live((const {}, const {}));
    addTearDown(live.dispose);

    final numWrites = <Map<String, double>>[];
    const splitParam = Parameter(
      id: 'split',
      label: 'Split',
      look: ParameterLook.choice,
      options: ['None', 'Letters', 'Words', 'Lines', 'Contours'],
    );
    final textCard = CardDeclaration.fromParams('Text', const [
      splitParam,
    ], toneOf: () => const Color(0xFF7799CC));

    await tester.pumpWidget(
      _wrapHost(
        layer: InspectedLayer(kind: LayerKind.text, cards: [textCard]),
        snapshot: const InspectorSnapshot(numbers: {'v_split': 0.0}),
        live: live,
        edits: _edits(onValues: numWrites.add),
        child: Builder(
          builder: (context) => TextDetailsPopover(
            doc: InspectorScope.of(context).doc,
            layer: const {'split': splitParam},
            scoped: false,
            supportedFeatures: const {},
            featureNames: const {},
            fontFamily: null,
            fontFile: '',
            onClose: () {},
          ),
        ),
      ),
    );

    final contoursBtn = find.byKey(const ValueKey('text:split:4'));
    expect(contoursBtn, findsOneWidget);
    await tester.tap(contoursBtn);
    await tester.pump();
    expect(numWrites.any((m) => m['v_split'] == 4.0), isTrue);
  });
}
