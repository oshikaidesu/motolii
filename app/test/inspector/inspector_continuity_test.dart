// Regression tests for Timeline <-> Inspector state continuity (locked, hidden, solo-dimmed).
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_header.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';

import 'wgsl_card_fixture.dart' show wgslCard;

Color _tone() => const Color(0xFF7FB8B0);

const _toggleWgsl = '''
struct Look {
  invert: u32, // @toggle @default(0)
  amount: f32, // @range(0, 100) @default(50)
}
''';

Widget _surface(Widget child, {Key? key}) => MediaQuery(
  data: const MediaQueryData(size: Size(400, 800)),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: DefaultTextStyle(
      style: const TextStyle(),
      child: Overlay(
        key: key,
        initialEntries: [
          OverlayEntry(
            builder: (_) => Align(alignment: Alignment.topLeft, child: child),
          ),
        ],
      ),
    ),
  ),
);

void main() {
  testWidgets(
    'locked InspectedLayer blocks card body with IgnorePointer + 0.48 opacity while Unlock fires',
    (tester) async {
      var unlocked = 0;
      final card = wgslCard('Look', _toggleWgsl, toneOf: _tone);
      final doc = InspectorValues(LayerKind.shape, cards: [card])
        ..layer = InspectedLayer(
          kind: LayerKind.shape,
          title: 'Hero Shape',
          cards: [card],
          locked: true,
        )
        ..actions = CardActions(onUnlock: () => unlocked++);
      addTearDown(doc.dispose);

      await tester.pumpWidget(
        _surface(
          InspectorScope(
            doc: doc,
            tick: 0,
            child: const InspectorPanel(width: 340, height: 420),
          ),
        ),
      );

      expect(find.text('Layer is locked'), findsOneWidget);
      expect(find.text('Unlock'), findsOneWidget);

      // Scrolling remains live on locked layers while card controls stay guarded.
      final guards = tester
          .widgetList<IgnorePointer>(
            find.descendant(
              of: find.byKey(const ValueKey('inspector-locked-body')),
              matching: find.byType(IgnorePointer),
            ),
          )
          .where((g) => g.ignoring);
      expect(guards, isNotEmpty);

      final opacity = tester.widget<Opacity>(
        find
            .descendant(
              of: find.byKey(const ValueKey('inspector-locked-body')),
              matching: find.byType(Opacity),
            )
            .first,
      );
      expect(opacity.opacity, closeTo(0.48, 0.001));

      // Tapping inside the locked card body is swallowed by IgnorePointer.
      expect(doc.get('v_invert'), 0);
      await tester.tap(
        find.byKey(const ValueKey('toggle:v_invert')),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(doc.get('v_invert'), 0);

      // Unlock button in InspectorHeader remains interactive.
      await tester.tap(find.byKey(const ValueKey('inspector-unlock')));
      await tester.pump();
      expect(unlocked, 1);
    },
  );

  testWidgets(
    'hidden and soloDimmed InspectedLayer render quiet status strips and Show callback',
    (tester) async {
      var shown = 0;
      final card = wgslCard('Look', _toggleWgsl, toneOf: _tone);
      final doc = InspectorValues(LayerKind.shape, cards: [card])
        ..layer = InspectedLayer(
          kind: LayerKind.shape,
          title: 'Badge',
          cards: [card],
          hidden: true,
        )
        ..actions = CardActions(onShow: () => shown++);
      addTearDown(doc.dispose);

      await tester.pumpWidget(
        _surface(
          InspectorScope(
            doc: doc,
            tick: 0,
            child: const InspectorPanel(width: 340, height: 420),
          ),
        ),
      );

      expect(find.text('Hidden on stage'), findsOneWidget);
      expect(find.text('Show'), findsOneWidget);

      // Hidden layers stay editable (no active IgnorePointer guard on card items).
      final guards = tester
          .widgetList<IgnorePointer>(
            find.descendant(
              of: find.byKey(const ValueKey('inspector-locked-body')),
              matching: find.byType(IgnorePointer),
            ),
          )
          .where((g) => g.ignoring);
      expect(guards, isEmpty);

      await tester.tap(find.byKey(const ValueKey('inspector-show')));
      await tester.pump();
      expect(shown, 1);

      // Solo-muted state (when not hidden or locked) renders Muted by Solo.
      doc.layer = InspectedLayer(
        kind: LayerKind.shape,
        title: 'Badge',
        cards: [card],
        soloDimmed: true,
      );
      await tester.pumpWidget(
        _surface(
          InspectorScope(
            doc: doc,
            tick: 1,
            child: const SizedBox(width: 340, child: InspectorHeader()),
          ),
          key: const ValueKey('solo-overlay'),
        ),
      );
      expect(find.text('Muted by Solo'), findsOneWidget);
      expect(find.byKey(const ValueKey('inspector-show')), findsNothing);
      expect(find.byKey(const ValueKey('inspector-unlock')), findsNothing);
    },
  );

  testWidgets(
    'InspectorHost rebuilds subtree when locked, hidden, or soloDimmed changes',
    (tester) async {
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);
      final edits = InspectorEdits(
        onValues: (_, {required live}) {},
        onDrop: () {},
        onKey: (_, _) {},
        onWords: (_, {required live}) => true,
        onAnimateAll: (_) {},
        together: (fn) => fn(),
        onRoute: (_) {},
        onAim: (_) {},
      );
      var builds = 0;
      final probe = Builder(
        builder: (context) {
          InspectorScope.of(context);
          builds++;
          return const SizedBox.shrink();
        },
      );

      Future<void> pumpLayer(InspectedLayer layer) => tester.pumpWidget(
        InspectorHost(
          layer: layer,
          snapshot: const InspectorSnapshot(),
          actions: const CardActions(),
          edits: edits,
          live: live,
          child: probe,
        ),
      );

      await pumpLayer(const InspectedLayer(kind: LayerKind.shape, title: 'A'));
      expect(builds, 1);
      await pumpLayer(
        const InspectedLayer(kind: LayerKind.shape, title: 'A', locked: true),
      );
      expect(builds, 2);
      await pumpLayer(
        const InspectedLayer(kind: LayerKind.shape, title: 'A', hidden: true),
      );
      expect(builds, 3);
      await pumpLayer(
        const InspectedLayer(
          kind: LayerKind.shape,
          title: 'A',
          soloDimmed: true,
        ),
      );
      expect(builds, 4);
    },
  );
}
