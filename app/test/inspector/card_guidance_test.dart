import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/workspace/state/tiles/effect_code_cards.dart';

void main() {
  group('.vism bundle folder resolution', () {
    test('readVismPack reads main.js, ui.js, README.md, and example.json without vism.json', () {
      final root = Directory.systemTemp.createTempSync('motolii_vism_bundle_');
      addTearDown(() => root.deleteSync(recursive: true));
      final bundle = Directory('${root.path}/WaveField.vism')..createSync();
      File('${bundle.path}/main.js').writeAsStringSync(
        '// WaveField: radial falloff\nfunction each(i, n, t, k) { return { size: 1 }; }\n',
      );
      File('${bundle.path}/ui.js').writeAsStringSync(
        'function renderCard(ctx) { return ui.text("ok"); }\n',
      );
      File('${bundle.path}/README.md')
          .writeAsStringSync('# WaveField\nGuide body.\n');
      File('${bundle.path}/example.json').writeAsStringSync('{"copies":8}\n');

      expect(isVismPackPath(bundle.path), isTrue);
      final pack = readVismPack(bundle.path);
      expect(pack, isNotNull);
      expect(pack!.name, 'WaveField');
      expect(pack.uiFile, '${bundle.path}/ui.js');
      expect(pack.steps, ['${bundle.path}/main.js']);
      expect(pack.readmeFile, '${bundle.path}/README.md');
      expect(pack.exampleFile, '${bundle.path}/example.json');

      final cells = vismPackCells(bundle.path);
      expect(cells.map((c) => c.role).toList(), ['Vism UI', 'Step 1 · JS']);
    });

    test('bundled shelves/expressions/Field.vism resolves cleanly', () {
      final path = '../shelves/expressions/Field.vism';
      if (!Directory(path).existsSync()) return;
      final pack = readVismPack(path);
      expect(pack, isNotNull);
      expect(pack!.name, 'Field');
      expect(pack.uiFile, endsWith('/ui.js'));
      expect(pack.steps, hasLength(1));
      expect(pack.readmeFile, endsWith('/README.md'));
      expect(pack.exampleFile, endsWith('/example.json'));
    });
  });

  group('ValuesCard guide, hint, and quick actions', () {
    testWidgets(
      'shows hint repair chip, I/O summary, and toggles Markdown guide + Try Example',
      (tester) async {
        var fixed = false;
        var tried = false;
        var openedCode = false;

        final card = CardDeclaration.fromParams('Field', const [
          Parameter(
            id: 'js_field_radius',
            label: 'Size',
            look: ParameterLook.bar,
            min: 0,
            max: 4,
            def: 0.8,
          ),
        ], toneOf: () => const Color(0xFF4488FF));
        final doc = InspectorValues(Kind.shape, cards: [card])
          ..numbers['js_field_radius'] = 0.8
          ..actions = CardActions(
            cardEdit: (_, _) =>
                () => openedCode = true,
            cardIoSummary: (_, _) => 'copies → x, y, size',
            cardHint: (_, _) => (
              message: '1 item only — needs multiple copies or children',
              actions: [(label: 'Set copies: 8', run: () => fixed = true)],
            ),
            cardGuide: (_, _) => (
              markdown: '# Field\nRadial falloff over copies.',
              exampleLabel: '8 copies + Radial Field',
              onTryExample: () => tried = true,
            ),
          );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: StatefulBuilder(
              builder: (context, setState) {
                doc.addListener(() => setState(() {}));
                return InspectorScope(
                  doc: doc,
                  tick: 0,
                  child: SingleChildScrollView(child: ValuesCard(card)),
                );
              },
            ),
          ),
        );

        expect(find.text('copies → x, y, size'), findsOneWidget);
        expect(
          find.text('1 item only — needs multiple copies or children'),
          findsOneWidget,
        );

        await tester.tap(find.text('Set copies: 8'));
        expect(fixed, isTrue);

        await tester.tap(find.byKey(const ValueKey('card-code-head:Field')));
        expect(openedCode, isTrue);

        expect(
          find.byKey(const ValueKey('card-guide-body:Field')),
          findsNothing,
        );
        await tester.tap(find.byKey(const ValueKey('card-guide:Field')));
        await tester.pump();

        expect(
          find.byKey(const ValueKey('card-guide-body:Field')),
          findsOneWidget,
        );
        expect(find.text('Radial falloff over copies.'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('card-guide-try-example')));
        expect(tried, isTrue);
      },
    );
  });
}
