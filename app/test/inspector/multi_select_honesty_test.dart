// Unit and widget tests for multi-select Inspector honesty cleanup:
// common-card filtering, multi unlock/show target collection, Δ vs = mode,
// read-only mixed indicators, and hiding Lead-only actions during multi-select.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_protocol.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/skin/tokens.dart' show Grey, Shade;
import 'package:motolii/workspace/inspector_feed/panel.dart';
import 'package:motolii/workspace/state/inspector/inspector_actions.dart';
import 'package:motolii/workspace/state/inspector/inspector_values_service.dart';
import 'package:motolii/workspace/state/layer.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

Color _tone() => const Color(0xFF7FB8B0);

CardDeclaration _card(String name, List<String> paramIds) =>
    CardDeclaration.fromParams(name, [
      for (final id in paramIds)
        Parameter(
          id: id,
          label: id,
          look: ParameterLook.bar,
          min: 0,
          max: 100,
          def: 50,
          dec: 0,
        ),
    ], toneOf: _tone);

Layer _layer(
  int id, {
  int? parent,
  bool locked = false,
  bool hidden = false,
  LayerKind kind = LayerKind.shape,
}) => Layer(
  id,
  'Layer $id',
  kind,
  0,
  60,
  const [],
  parent: parent,
  locked: locked,
  hidden: hidden,
);

Widget _surface(Widget child, {double width = 400}) => MediaQuery(
  data: MediaQueryData(size: Size(width, 800)),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: DefaultTextStyle(
      style: const TextStyle(),
      child: _LiveOverlay(child: child),
    ),
  ),
);

/// Keeps a single [Overlay] mounted while forwarding widget updates into its entry,
/// so [InspectorHost.didUpdateWidget] is genuinely exercised across [pumpWidget] calls.
class _LiveOverlay extends StatefulWidget {
  const _LiveOverlay({required this.child});
  final Widget child;

  @override
  State<_LiveOverlay> createState() => _LiveOverlayState();
}

class _LiveOverlayState extends State<_LiveOverlay> {
  late final _entry = OverlayEntry(
    builder: (_) => Align(alignment: Alignment.topLeft, child: widget.child),
  );

  @override
  void didUpdateWidget(_LiveOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    _entry.markNeedsBuild();
  }

  @override
  Widget build(BuildContext context) => Overlay(initialEntries: [_entry]);
}

InspectorEdits _noopEdits() => InspectorEdits(
  onRoute: (_) {},
  onAim: (_) {},
  onWords: (_, {required live}) => true,
  onAnimateAll: (_) {},
  onValues: (_, {required live}) {},
  onDrop: () {},
  onKey: (_, _) {},
  together: (tells) => tells(),
);

String _allRichText(WidgetTester tester) => tester
    .widgetList<RichText>(find.byType(RichText))
    .map((r) => r.text.toPlainText())
    .join('\n');

void main() {
  group('commonMultiSelectCards & instance-specific exclusion', () {
    test('keeps only cards shared across all selected layers and drops <6-hex>: effect cards', () {
      final transform = _card('Transform', ['x', 'y', 'opacity']);
      final fill = _card('Fill', ['fill', 'stroke_width']);
      final text = _card('Text', ['text', 'size']);
      final blur = _card('Blur', ['a1b2c3:js_blur_size']);
      final extraStroke = _card('Stroke', [
        'f012ab:stroke',
        'f012ab:stroke_width',
      ]);
      final pathsWithDupOp = _card('Paths', ['round', 'a1b2c3:round', 'trim']);

      expect(isInstanceSpecificCard(transform), isFalse);
      expect(isInstanceSpecificCard(blur), isTrue);
      expect(isInstanceSpecificCard(extraStroke), isTrue);
      expect(isInstanceSpecificCard(pathsWithDupOp), isFalse);

      final common = commonMultiSelectCards(
        [transform, fill, text, blur, extraStroke, pathsWithDupOp],
        [
          {'Transform', 'Fill', 'Blur', 'Stroke', 'Paths'},
          {'Transform', 'Fill', 'Paths'},
        ],
      );

      expect(common.map((c) => c.name).toList(), [
        'Transform',
        'Fill',
        'Paths',
      ]);
    });
  });

  group('flagClearTargets (multi-select unlock & show)', () {
    test('collects every locked/hidden layer and deduplicates shared ancestor groups', () {
      final group = _layer(
        1,
        kind: LayerKind.group,
        locked: true,
        hidden: true,
      );
      final childA = _layer(2, parent: 1, locked: true, hidden: false);
      final childB = _layer(3, parent: 1, locked: false, hidden: false);
      final soloLocked = _layer(4, locked: true, hidden: true);
      final byId = {
        for (final l in [group, childA, childB, soloLocked]) l.id: l,
      };

      expect(flagClearTargets([2, 3, 4], byId, hasFlag: (l) => l.locked), {
        1,
        2,
        4,
      });
      expect(flagClearTargets([2, 3], byId, hasFlag: (l) => l.hidden), {1});
    });
  });

  group('MultiEditOp (Δ vs =) state and math', () {
    test('multiEditOpOf defaults to delta and tracks ws.view updates', () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);

      expect(multiEditOpOf(ws), MultiEditOp.delta);
      ws.setView(multiEditOpViewKey, MultiEditOp.set.name);
      expect(multiEditOpOf(ws), MultiEditOp.set);
      ws.setView(multiEditOpViewKey, MultiEditOp.delta.name);
      expect(multiEditOpOf(ws), MultiEditOp.delta);
    });

    test('multiEditPeerValue preserves peer differences in delta mode and aligns in set mode', () {
      // Delta mode: lead 10 -> 25 (+15) shifts peer 50 -> 65.
      expect(
        multiEditPeerValue(
          op: MultiEditOp.delta,
          peerCurrent: 50,
          oldLead: 10,
          newLead: 25,
          open: true,
        ),
        65,
      );

      // Delta mode clamps bounded non-open parameters (e.g. opacity 0..1).
      expect(
        multiEditPeerValue(
          op: MultiEditOp.delta,
          peerCurrent: 0.8,
          oldLead: 0.5,
          newLead: 1.0,
          range: (0.0, 1.0),
          open: false,
        ),
        1.0,
      );

      // Set mode aligns peer directly to target value.
      expect(
        multiEditPeerValue(
          op: MultiEditOp.set,
          peerCurrent: 50,
          oldLead: 10,
          newLead: 25,
          range: (0.0, 100.0),
        ),
        25,
      );
    });
  });

  group('computeMixedKeys', () {
    test(
      'detects numeric diffs > 1e-4 and word mismatches across shown cards',
      () {
        final cards = [
          _card('Transform', ['x', 'y', 'opacity']),
          _card('Fill', ['fill', 'stroke']),
        ];

        final mixed = computeMixedKeys(
          cards: cards,
          leadNumbers: {
            InspectorKey.value('x'): 10.0,
            InspectorKey.value('y'): 20.0,
            InspectorKey.value('opacity'): 100.0,
            InspectorKey.value('unshown_prop'): 1.0,
          },
          leadWords: {
            InspectorKey.value('fill'): '#FF0000',
            InspectorKey.value('stroke'): '#000000',
          },
          peers: [
            (
              numbers: {
                InspectorKey.value('x'): 10.00005, // within 1e-4 -> not mixed
                InspectorKey.value('y'): 45.0, // differs -> mixed
                InspectorKey.value('opacity'): 100.0,
                InspectorKey.value('unshown_prop'): 999.0, // not on shown cards
              },
              words: {
                InspectorKey.value('fill'): '#00FF00', // differs -> mixed
                InspectorKey.value('stroke'): '#000000',
              },
            ),
          ],
        );

        expect(mixed, {InspectorKey.value('y'), InspectorKey.value('fill')});
      },
    );
  });

  group('InspectorHeader [Δ | =] toggle & Lead-only chrome hiding', () {
    testWidgets(
      'hides [Δ | =] for single selection and renders interactive toggle for multi-select',
      (tester) async {
        final card = _card('Look', ['amount']);
        final live =
            ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
              const {},
              const {},
            ));
        addTearDown(live.dispose);
        final chosen = <MultiEditOp>[];

        Widget buildHost({
          required int pickedCount,
          required MultiEditOp op,
          bool locked = false,
        }) => _surface(
          InspectorHost(
            layer: InspectedLayer(
              kind: LayerKind.shape,
              title: 'Shape A',
              cards: [card],
              pickedCount: pickedCount,
              locked: locked,
              multiOp: op,
            ),
            snapshot: const InspectorSnapshot(numbers: {'v_amount': 50}),
            actions: CardActions(
              onMultiOp: pickedCount > 1 ? chosen.add : null,
            ),
            edits: _noopEdits(),
            live: live,
            child: const InspectorPanel(width: 320, height: 300),
          ),
        );

        // Single selection: no multi-op toggle.
        await tester.pumpWidget(
          buildHost(pickedCount: 1, op: MultiEditOp.delta),
        );
        expect(find.byKey(const ValueKey('inspector-multi-op')), findsNothing);
        expect(find.byKey(const ValueKey('add-effect')), findsNothing);

        // Multi-selection: shows '3 layers' and [Δ | =] toggle; tapping '=' notifies callback.
        await tester.pumpWidget(
          buildHost(pickedCount: 3, op: MultiEditOp.delta),
        );
        expect(find.text('3 layers'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('inspector-multi-op')),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('add-effect')), findsNothing);
        expect(find.byKey(const ValueKey('effects-copy')), findsNothing);
        expect(find.byKey(const ValueKey('effects-paste')), findsNothing);

        await tester.tap(find.byKey(const ValueKey('inspector-multi-op-set')));
        await tester.pump();
        expect(chosen, [MultiEditOp.set]);

        // Updating multiOp rebuilds InspectorHost and switches active segment; tapping Δ switches back.
        await tester.pumpWidget(buildHost(pickedCount: 3, op: MultiEditOp.set));
        await tester.tap(
          find.byKey(const ValueKey('inspector-multi-op-delta')),
        );
        await tester.pump();
        expect(chosen, [MultiEditOp.set, MultiEditOp.delta]);

        // Locked multi-select shows pluralized strip text.
        await tester.pumpWidget(
          buildHost(pickedCount: 3, op: MultiEditOp.delta, locked: true),
        );
        expect(find.text('Layers are locked'), findsOneWidget);

        // Renders cleanly in Light shade and compact 260px width without layout exceptions.
        final prevShade = Grey.shade.value;
        addTearDown(() => Grey.shade.value = prevShade);
        Grey.shade.value = Shade.light;
        await tester.pumpWidget(
          _surface(
            InspectorHost(
              layer: InspectedLayer(
                kind: LayerKind.shape,
                title: 'Shape A',
                cards: [card],
                pickedCount: 2,
                multiOp: MultiEditOp.set,
              ),
              snapshot: const InspectorSnapshot(numbers: {'v_amount': 50}),
              actions: CardActions(onMultiOp: chosen.add),
              edits: _noopEdits(),
              live: live,
              child: const InspectorPanel(width: 260, height: 300),
            ),
            width: 260,
          ),
        );
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const ValueKey('inspector-multi-op')),
          findsOneWidget,
        );
      },
    );
  });

  group('InspectorNumberField mixed cue', () {
    testWidgets(
      'shows ~ prefix at rest when mixed, strips ~ in text editor, and updates when mixed clears',
      (tester) async {
        final card = _card('Look', ['amount']);
        final live =
            ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
              const {},
              const {},
            ));
        addTearDown(live.dispose);

        Widget buildHost(Set<String> mixed) => _surface(
          InspectorHost(
            layer: InspectedLayer(
              kind: LayerKind.shape,
              title: 'Shape A',
              cards: [card],
              pickedCount: 2,
              mixed: mixed,
            ),
            snapshot: const InspectorSnapshot(numbers: {'v_amount': 50}),
            actions: const CardActions(),
            edits: _noopEdits(),
            live: live,
            child: const InspectorPanel(width: 320, height: 300),
          ),
        );

        // Not mixed: plain '50' (no '~').
        await tester.pumpWidget(buildHost(const {}));
        expect(_allRichText(tester), contains('50'));
        expect(_allRichText(tester), isNot(contains('~50')));

        // Mixed: shows '~50' at rest.
        await tester.pumpWidget(buildHost(const {'v_amount'}));
        expect(_allRichText(tester), contains('~50'));

        // Tapping to edit opens EditableText seeded with clean numeric '50' (no '~').
        await tester.tap(find.textContaining('~50').first);
        await tester.pump();
        final editable = tester.widget<EditableText>(find.byType(EditableText));
        expect(editable.controller.text, '50');

        // Clearing mixed on InspectedLayer triggers InspectorHost rebuild and removes '~'.
        await tester.pumpWidget(buildHost(const {}));
        await tester.pump();
        expect(_allRichText(tester), isNot(contains('~50')));
      },
    );

    testWidgets('hides ~ prefix during an active gesture on InspectorValues', (
      tester,
    ) async {
      final card = _card('Look', ['amount']);
      final doc = InspectorValues(LayerKind.shape, cards: [card])
        ..numbers['v_amount'] = 50
        ..layer = InspectedLayer(
          kind: LayerKind.shape,
          title: 'Shape A',
          cards: [card],
          pickedCount: 2,
          mixed: const {'v_amount'},
        );
      addTearDown(doc.dispose);

      await tester.pumpWidget(
        _surface(
          InspectorScope(
            doc: doc,
            tick: 0,
            child: const InspectorPanel(width: 320, height: 300),
          ),
        ),
      );
      expect(_allRichText(tester), contains('~50'));

      doc.beginGesture();
      doc.set('v_amount', 72);
      await tester.pump();
      expect(_allRichText(tester), contains('72'));
      expect(_allRichText(tester), isNot(contains('~72')));

      doc.endGesture();
      await tester.pump();
      expect(_allRichText(tester), contains('~72'));
    });
  });
}
