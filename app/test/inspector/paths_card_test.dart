// Paths card operator logic tests: prefixed operator ID splitting, duplicate ID generation,
// safe normalized zigzag amplitude, and declared-only operator availability.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/cards/paths/paths_body.dart';
import 'package:motolii/inspector/cards/paths/paths_stack.dart'
    show splitPathOpId;
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';

import 'wgsl_card_fixture.dart' show wgslCard;

const _paths = '''
struct Params {
  /// @label(Operators) @unit(words)
  path_ops: vec3<f32>,
  /// @label(Round) @ui(bar) @range(0, 1) @unit() @default(0)
  round: f32,
  /// @label(Zig zag) @ui(bar) @range(0, 20) @unit(px) @default(0)
  zigzag: f32,
  // @advanced(Zig zag)
  /// @label(Ridges) @ui(bar) @range(1, 30) @unit() @default(8)
  zigzag_ridges: f32,
}
''';

void main() {
  test('splitPathOpId separates prefixed instance IDs from plain IDs', () {
    expect(splitPathOpId('round'), ('', 'round'));
    expect(splitPathOpId('a1b2c3:round'), ('a1b2c3:', 'round'));
    expect(splitPathOpId('deadbe:zigzag_ridges'), ('deadbe:', 'zigzag_ridges'));
    expect(PathsBody.drawn, containsAll(['path_ops', 'round', 'zigzag']));
  });

  testWidgets(
    'PathsBody writes unique prefixed duplicate IDs, safe normalized zigzag amplitude, and declared-only operators',
    (tester) async {
      final told = <Map<String, double>>[];
      final toldWords = <Map<String, String>>[];
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);

      final card = wgslCard(
        'Paths',
        _paths,
        toneOf: () => const Color(0xFF9AA4B2),
      );
      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFF111111),
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 300,
              child: InspectorHost(
                layer: InspectedLayer(
                  kind: LayerKind.shape,
                  title: 'Star',
                  cards: [card],
                ),
                snapshot: const InspectorSnapshot(
                  numbers: {'v_round': 0.15},
                  words: {'v_path_ops': 'round'},
                ),
                actions: const CardActions(),
                edits: InspectorEdits(
                  onValues: (m, {required live}) => told.add(Map.of(m)),
                  onDrop: () {},
                  onKey: (_, _) {},
                  onWords: (w, {required live}) {
                    toldWords.add(Map.of(w));
                    return true;
                  },
                  onAnimateAll: (_) {},
                  together: (tells) => tells(),
                  onRoute: (_) {},
                  onAim: (_) {},
                ),
                live: live,
                child: PathsBody(card),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('paths-add-operator')));
      await tester.pumpAndSettle();
      // Only declared operators appear in the picker.
      expect(find.byKey(const ValueKey('paths-pick:round')), findsOneWidget);
      expect(find.byKey(const ValueKey('paths-pick:zigzag')), findsOneWidget);
      expect(find.byKey(const ValueKey('paths-pick:bloat')), findsNothing);
      expect(find.byKey(const ValueKey('paths-pick:trim')), findsNothing);

      // Adding duplicate 'round' writes a unique 6-hex prefixed id.
      await tester.tap(find.byKey(const ValueKey('paths-pick:round')));
      await tester.pumpAndSettle();
      final parts = (toldWords.last['v_path_ops'] ?? '').split(' ');
      expect(parts.length, 2);
      expect(parts[0], 'round');
      expect(RegExp(r'^[0-9a-f]{6}:round$').hasMatch(parts[1]), isTrue);

      // Adding 'zigzag' writes a safe normalized amplitude within engine range.
      await tester.tap(find.byKey(const ValueKey('paths-add-operator')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('paths-pick:zigzag')));
      await tester.pumpAndSettle();
      final zigzagVal = told.last['v_zigzag'];
      expect(zigzagVal, isNotNull);
      expect(zigzagVal!, greaterThan(0));
      expect(zigzagVal, lessThanOrEqualTo(0.3));
    },
  );
}
