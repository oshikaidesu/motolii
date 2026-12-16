// characterization: InspectorHost, the widget that owns the inspector's values: when it makes new values, when what is
// under it is built again, and that it uses what its caller gives as it is now. The expected values are what the code
// gave when this was written, so a move that changes one fails here. Needs no engine.
import 'dart:convert';

import 'package:flutter/widgets.dart';

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_scope.dart' show InspectorScope;
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/widgets/custom_ui/panel_renderer.dart'
    show PanelTreeView;
import 'package:motolii/widgets/primitives/number_field.dart' show NumberField;
import 'package:motolii/workspace/inspector_feed/custom_card_body.dart';

import 'wgsl_card_fixture.dart' show wgslCard;

// One card: v_amount (default 4) and v_x (default 0). The second text differs from the first only in a default,
// the third declares one more value.
const _card = '''
struct First {
  amount: f32, // @range(0, 10) @default(4)
  x: f32,
}
''';
const _cardOtherDefault = '''
struct First {
  amount: f32, // @range(0, 10) @default(6)
  x: f32,
}
''';
const _cardOneMore = '''
struct First {
  amount: f32, // @range(0, 10) @default(4)
  x: f32,
  y: f32,
}
''';

InspectedLayer _layer({
  LayerKind kind = LayerKind.shape,
  String wgsl = _card,
  String? title,
  String? kindWord,
  List<String> cardsOff = const [],
}) => InspectedLayer(
  kind: kind,
  title: title,
  kindWord: kindWord,
  cardsOff: cardsOff,
  cards: [wgslCard('First', wgsl, toneOf: () => const Color(0xFF000000))],
);

typedef _Live =
    ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>;

_Live _newLive() {
  final live = _Live((const {}, const {}));
  addTearDown(live.dispose);
  return live;
}

/// Stands where the Inspector's panel stands. It keeps the values it was last built with and counts its builds.
class _Probe extends StatelessWidget {
  const _Probe(this.seen);
  final _Seen seen;
  @override
  Widget build(BuildContext context) {
    seen
      ..doc = InspectorScope.of(context).doc
      ..builds += 1;
    return const SizedBox.shrink();
  }
}

class _Seen {
  late InspectorValues doc;
  int builds = 0;
}

/// The owner of the values. It writes down what it is told, in order; '{' and '}' are the ends of one undo step.
class _Owner {
  final told = <Object>[];
  late final edits = InspectorEdits(
    onValues: (changed, {required live}) =>
        told.add([live ? 'values, live' : 'values', Map.of(changed)]),
    onDrop: () => told.add('drop'),
    onKey: (prop, mark) => told.add(['key', prop, mark]),
    onWords: (changed, {required live}) {
      told.add(['words', Map.of(changed)]);
      return true;
    },
    onAnimateAll: (on) => told.add(['animate all', on]),
    together: (tells) {
      told.add('{');
      tells();
      told.add('}');
    },
    onRoute: (panel) => told.add(['route', panel]),
    onAim: (slot) => told.add(['aim', slot]),
  );
}

/// One host in the tester, built again with whatever a test changes. The widget under it is the same one every time,
/// so that widget is built again only when the host says so.
class _Bench {
  _Bench(this.tester) : live = _newLive();
  final WidgetTester tester;
  final seen = _Seen();
  late final _probe = _Probe(seen);
  final owner = _Owner();
  _Live live;

  Future<void> pump({
    InspectedLayer? layer,
    InspectorSnapshot snapshot = const InspectorSnapshot(),
    CardActions actions = const CardActions(),
    InspectorEdits? edits,
  }) => tester.pumpWidget(
    InspectorHost(
      layer: layer ?? _layer(),
      snapshot: snapshot,
      actions: actions,
      edits: edits ?? owner.edits,
      live: live,
      child: _probe,
    ),
  );
}

void main() {
  testWidgets(
    'the first build makes the values from the layer and the snapshot, and hands them the layer and the actions',
    (tester) async {
      final bench = _Bench(tester), layer = _layer(title: 'Blob');
      const actions = CardActions();
      await bench.pump(
        layer: layer,
        snapshot: const InspectorSnapshot(numbers: {'v_amount': 7}),
        actions: actions,
      );
      final doc = bench.seen.doc;
      expect(bench.seen.builds, 1);
      expect(
        (doc.kind, doc.name, doc.numbers['v_amount'], doc.numbers['v_x']),
        (LayerKind.shape, 'Blob', 7, 0),
      );
      expect(doc.layer, same(layer));
      expect(doc.actions, same(actions));
      expect(bench.owner.told, isEmpty);
    },
  );

  testWidgets(
    'built again with nothing new, it keeps the values and builds nothing under it, and still hands over the new actions',
    (tester) async {
      final bench = _Bench(tester);
      await bench.pump();
      final doc = bench.seen.doc, actions = CardActions(onCardPaste: () {});
      await bench.pump(actions: actions);
      expect(bench.seen.doc, same(doc));
      expect(bench.seen.builds, 1);
      expect(doc.actions, same(actions));
    },
  );

  testWidgets(
    'cards declared differently, or another kind, make new values and dispose of the old; another default alone does not',
    (tester) async {
      final bench = _Bench(tester);
      await bench.pump();
      final first = bench.seen.doc;
      await bench.pump(layer: _layer(wgsl: _cardOtherDefault));
      expect(bench.seen.doc, same(first));
      expect(bench.seen.builds, 1);
      expect(
        (first.cards.single.params.first.def, first.numbers['v_amount']),
        (4, 4),
      );

      await bench.pump(layer: _layer(wgsl: _cardOneMore));
      final second = bench.seen.doc;
      expect(second, isNot(same(first)));
      expect(bench.seen.builds, 2);
      expect(second.numbers.containsKey('v_y'), isTrue);
      expect(() => first.addListener(() {}), throwsFlutterError);

      await bench.pump(
        layer: _layer(kind: LayerKind.text, wgsl: _cardOneMore),
      );
      expect(bench.seen.doc, isNot(same(second)));
      expect((bench.seen.doc.kind, bench.seen.builds), (LayerKind.text, 3));
      expect(() => second.addListener(() {}), throwsFlutterError);
    },
  );

  testWidgets(
    'a new name, word for the kind, or list of effects that are off builds again what is under it, with the same values',
    (tester) async {
      final bench = _Bench(tester);
      await bench.pump(layer: _layer(title: 'A'));
      final doc = bench.seen.doc;
      await bench.pump(layer: _layer(title: 'B'));
      expect((doc.name, bench.seen.builds), ('B', 2));
      await bench.pump(
        layer: _layer(title: 'B', kindWord: 'Film'),
      );
      expect((doc.layer.kindWord, bench.seen.builds), ('Film', 3));
      await bench.pump(
        layer: _layer(title: 'B', kindWord: 'Film', cardsOff: ['First']),
      );
      expect(doc.layer.cardsOff, ['First']);
      expect(bench.seen.builds, 4);
      await bench.pump(
        layer: _layer(title: 'B', kindWord: 'Film', cardsOff: ['First']),
      );
      expect(bench.seen.builds, 4);
      expect(bench.seen.doc, same(doc));
    },
  );

  testWidgets(
    'the owner\'s new number goes to the field that watches it and builds nothing; one no field watches builds again',
    (tester) async {
      final bench = _Bench(tester);
      await bench.pump();
      final doc = bench.seen.doc, amount = doc.watch('v_amount');
      await bench.pump(
        snapshot: const InspectorSnapshot(numbers: {'v_amount': 9}),
      );
      expect(
        (doc.numbers['v_amount'], amount.value, bench.seen.builds),
        (9, 1, 1),
      );
      await bench.pump(
        snapshot: const InspectorSnapshot(numbers: {'v_amount': 9, 'v_x': 2}),
      );
      expect((doc.numbers['v_x'], amount.value, bench.seen.builds), (2, 1, 2));
      expect(bench.owner.told, isEmpty);
    },
  );

  testWidgets(
    'an edit is told to the callbacks the host has now and builds again what is under it, but not during a drag',
    (tester) async {
      final bench = _Bench(tester), before = _Owner();
      await bench.pump(edits: before.edits);
      await bench.pump();
      final doc = bench.seen.doc;
      doc.set('v_amount', 2);
      await tester.pump();
      expect(before.told, isEmpty);
      expect(bench.owner.told, [
        '{',
        [
          'values',
          {'v_amount': 2},
        ],
        '}',
      ]);
      expect(bench.seen.builds, 2);

      bench.owner.told.clear();
      doc.beginGesture();
      doc.delta('v_amount', 1);
      await tester.pump();
      doc.endGesture();
      await tester.pump();
      expect(bench.owner.told, [
        [
          'values, live',
          {'v_amount': 3},
        ],
        '{',
        [
          'values',
          {'v_amount': 3},
        ],
        '}',
      ]);
      expect(bench.seen.builds, 2);
    },
  );

  testWidgets(
    'a panel link is passed on after the report, as an aim and then a route, and taken out of the values',
    (tester) async {
      final bench = _Bench(tester);
      await bench.pump();
      final doc = bench.seen.doc;
      doc.strings['route.at'] = 'v_tint';
      doc.str('route', 'Colors');
      expect(bench.owner.told, [
        '{',
        '}',
        ['aim', 'v_tint'],
        ['route', 'Colors'],
      ]);
      expect(doc.strings, isEmpty);
      bench.owner.told.clear();
      doc.str('route', 'Ease');
      expect(bench.owner.told, [
        '{',
        '}',
        ['aim', ''],
        ['route', 'Ease'],
      ]);
    },
  );

  testWidgets(
    'values at a new time are shown without being told back, from the listenable the host has now',
    (tester) async {
      final bench = _Bench(tester), first = bench.live;
      await bench.pump();
      final doc = bench.seen.doc, amount = doc.watch('v_amount');
      first.value = ({'v_amount': 5}, const {});
      await tester.pump();
      expect(
        (doc.numbers['v_amount'], amount.value, bench.seen.builds),
        (5, 1, 1),
      );
      first.value = ({'v_x': 3}, const {});
      await tester.pump();
      expect((doc.numbers['v_x'], bench.seen.builds), (3, 2));

      bench.live = _newLive();
      await bench.pump();
      first.value = ({'v_x': 5}, const {});
      expect(doc.numbers['v_x'], 3);
      bench.live.value = ({'v_x': 7}, const {});
      await tester.pump();
      expect((doc.numbers['v_x'], bench.seen.builds), (7, 3));
      expect(bench.owner.told, isEmpty);
    },
  );

  testWidgets('taken out of the tree, it disposes of the values', (
    tester,
  ) async {
    final bench = _Bench(tester);
    await bench.pump();
    final doc = bench.seen.doc;
    await tester.pumpWidget(const SizedBox.shrink());
    expect(() => doc.addListener(() {}), throwsFlutterError);
  });

  testWidgets(
    'ends an active gesture before disposing on card shape change, kind change, or unmount',
    (tester) async {
      final bench = _Bench(tester);
      await bench.pump();
      final firstDoc = bench.seen.doc;

      // Card shape changes mid-drag: ends gesture cleanly before disposing the old doc.
      firstDoc.beginGesture();
      firstDoc.delta('v_amount', 2);
      expect(firstDoc.inGesture, isTrue);
      bench.owner.told.clear();

      await bench.pump(layer: _layer(wgsl: _cardOneMore));
      expect(firstDoc.inGesture, isFalse);
      expect(firstDoc.isDisposed, isTrue);
      expect(bench.owner.told, [
        '{',
        [
          'values',
          {'v_amount': 6},
        ],
        '}',
      ]);

      // Layer kind changes mid-drag with new edits: outgoing gesture settles on old edits.
      final secondDoc = bench.seen.doc;
      final nextOwner = _Owner();
      secondDoc.beginGesture();
      secondDoc.delta('v_amount', 1);
      bench.owner.told.clear();

      await bench.pump(
        layer: _layer(kind: LayerKind.text, wgsl: _cardOneMore),
        edits: nextOwner.edits,
      );
      expect(secondDoc.inGesture, isFalse);
      expect(secondDoc.isDisposed, isTrue);
      expect(bench.owner.told, [
        '{',
        [
          'values',
          {'v_amount': 5},
        ],
        '}',
      ]);
      expect(nextOwner.told, isEmpty);

      // Unmounting mid-drag settles on the outgoing edits before disposing.
      final thirdDoc = bench.seen.doc;
      thirdDoc.beginGesture();
      thirdDoc.delta('v_amount', 3);
      nextOwner.told.clear();

      await tester.pumpWidget(const SizedBox.shrink());
      expect(thirdDoc.inGesture, isFalse);
      expect(thirdDoc.isDisposed, isTrue);
      expect(nextOwner.told, [
        '{',
        [
          'values',
          {'v_amount': 7},
        ],
        '}',
      ]);
    },
  );

  testWidgets(
    'pinSig change on CardActions rebuilds InspectorScope immediately',
    (tester) async {
      final bench = _Bench(tester);
      await bench.pump(actions: const CardActions(pinSig: 1));
      final before = bench.seen.builds;

      await bench.pump(actions: const CardActions(pinSig: 1));
      expect(bench.seen.builds, before);

      // Unpinning changes pinSig and must rebuild InspectorScope right away.
      await bench.pump(actions: const CardActions(pinSig: 2));
      expect(bench.seen.builds, before + 1);
    },
  );

  testWidgets('rebuilds subtree when locked, hidden, or soloDimmed changes', (
    tester,
  ) async {
    final bench = _Bench(tester);
    await bench.pump(
      layer: const InspectedLayer(kind: LayerKind.shape, title: 'A'),
    );
    expect(bench.seen.builds, 1);
    await bench.pump(
      layer: const InspectedLayer(
        kind: LayerKind.shape,
        title: 'A',
        locked: true,
      ),
    );
    expect(bench.seen.builds, 2);
    await bench.pump(
      layer: const InspectedLayer(
        kind: LayerKind.shape,
        title: 'A',
        hidden: true,
      ),
    );
    expect(bench.seen.builds, 3);
    await bench.pump(
      layer: const InspectedLayer(
        kind: LayerKind.shape,
        title: 'A',
        soloDimmed: true,
      ),
    );
    expect(bench.seen.builds, 4);
  });

  testWidgets(
    'CustomCardBody live: false ends active gesture even when numWrites is empty or action errors',
    (tester) async {
      const wgsl = '''
struct Fx {
  amount: f32, // @range(0, 10) @default(4)
}
''';
      final card = wgslCard('Fx', wgsl, toneOf: () => const Color(0xFF000000));
      final doc = InspectorValues(LayerKind.shape, cards: [card]);
      addTearDown(doc.dispose);
      var returnError = false;
      final CardCustomUi ui = (
        uiFile: '',
        render: (_) => jsonEncode({
          'ok': true,
          'ui': {
            'type': 'slider',
            'id': 'amount',
            'label': 'Amount',
            'value': 4,
            'min': 0,
            'max': 10,
          },
        }),
        action: (actionJson, _) {
          final req = jsonDecode(actionJson) as Map<String, Object?>;
          if (req['live'] == true) {
            return jsonEncode({
              'ok': true,
              'set': {'amount': 7.0},
            });
          }
          if (returnError) {
            return jsonEncode({'ok': false, 'error': 'release error'});
          }
          return jsonEncode({
            'ok': true,
            'state': {'drag': null},
          });
        },
        liveSignal: null,
        contextExtra: null,
        applyOps: null,
      );
      final eval = evaluateCardCustomUi(doc, card, ui);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 320,
            child: InspectorScope(
              doc: doc,
              tick: 0,
              child: CustomCardBody(
                doc: doc,
                card: card,
                ui: ui,
                result: eval.result,
                ctxJson: eval.ctxJson,
                names: eval.names,
              ),
            ),
          ),
        ),
      );

      final view = tester.widget<PanelTreeView>(find.byType(PanelTreeView));
      view.onAction('amount', 7.0, live: true);
      expect(doc.inGesture, isTrue);
      expect(doc.get('v_amount'), 7.0);

      view.onAction('amount', 7.0, live: false);
      expect(doc.inGesture, isFalse);

      returnError = true;
      view.onAction('amount', 8.0, live: true);
      expect(doc.inGesture, isTrue);
      view.onAction('amount', 8.0, live: false);
      await tester.pump();
      expect(doc.inGesture, isFalse);
    },
  );

  testWidgets(
    'InspectorNumberField re-subscribes watchers on id change and clamps multi-field edits',
    (tester) async {
      const wgsl = '''
struct Params {
  a: f32, // @default(10)
  b: f32, // @default(20)
  opacity: f32, // @range(0, 100) @default(50)
}
''';
      final card = wgslCard(
        'Params',
        wgsl,
        toneOf: () => const Color(0xFF000000),
      );
      final doc = InspectorValues(LayerKind.shape, cards: [card]);
      addTearDown(doc.dispose);

      Widget buildField(String id, int index) => Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          width: 320,
          child: InspectorScope(
            doc: doc,
            tick: 0,
            child: RowInfo(
              keys: KeyframeState.off,
              child: InspectorNumberField(
                card.params[index],
                id: id,
                caption: index == 0 ? 'A' : 'B',
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildField('v_a', 0));
      expect(find.textContaining('10'), findsOneWidget);

      await tester.pumpWidget(buildField('v_b', 1));
      await tester.pump();
      expect(find.textContaining('20'), findsOneWidget);

      doc.showAt({'v_b': 77}, {'v_b': KeyframeState.at});
      await tester.pump();
      expect(find.textContaining('77'), findsOneWidget);

      doc.fields.pick('v_a');
      doc.fields.pick('v_opacity', add: true);
      await tester.pumpWidget(buildField('v_a', 0));
      await tester.pump();

      final nf = tester.widget<NumberField>(find.byType(NumberField));
      nf.onType!(250);
      expect(doc.get('v_a'), 250);
      expect(doc.get('v_opacity'), 100);

      nf.onChange!(-250);
      expect(doc.get('v_a'), -250);
      expect(doc.get('v_opacity'), 0);
    },
  );
}
