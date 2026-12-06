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
import 'package:motolii/storage/guide_translator.dart';
import 'package:motolii/storage/shelf/shelf_meta.dart'
    show clearShelfMetaCache, shelfMetaOfFile;
import 'package:motolii/workspace/code/code_guide_view.dart';
import 'package:motolii/workspace/code/code_pane.dart'
    show CodeCellFileStrip, CodeSubCell;
import 'package:motolii/workspace/state/extensions/tiles/effect_code_cards.dart';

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

    test('bundled .vism expression packs resolve cleanly from folder or main.js path', () {
      for (final name in const ['Field', 'path_orbit', 'data_bar_chart']) {
        final path = '../shelves/expressions/$name.vism';
        if (!Directory(path).existsSync()) continue;
        expect(isVismPackPath(path), isTrue, reason: name);
        expect(
          isVismPackPath('$path/main.js'),
          isTrue,
          reason: '$name/main.js',
        );
        final pack = readVismPack('$path/main.js');
        expect(pack, isNotNull, reason: name);
        expect(pack!.name, name);
        expect(pack.steps, hasLength(1));
        expect(pack.readmeFile, endsWith('/README.md'));
        expect(pack.exampleFile, endsWith('/example.json'));
      }
    });

    test('shelfMetaOfFile reads multi-line guide from meta.yaml without polluting attribution isEmpty', () {
      final root = Directory.systemTemp.createTempSync('motolii_meta_guide_');
      addTearDown(() {
        clearShelfMetaCache();
        root.deleteSync(recursive: true);
      });
      File('${root.path}/meta.yaml').writeAsStringSync('''
Diagonal Blur:
  author: VIDVOX
  license: MIT
  guide: |
    Blurs along a diagonal axis.
    - **Amount**: Strength of the blur.
  guide_ja: |
    斜め方向にブラーをかけます。
    - **Amount**: ブラーの強さ。

Only Guide:
  guide: |
    Lightweight guide without attribution.
''');
      final full = shelfMetaOfFile('${root.path}/Diagonal Blur.fs');
      expect(full, isNotNull);
      expect(full!.author, 'VIDVOX');
      expect(full.isEmpty, isFalse);
      expect(full.guide, contains('Blurs along a diagonal axis.'));
      expect(full.guide, contains('**Amount**'));
      expect(full.guideFor('ja'), contains('斜め方向にブラーをかけます。'));
      expect(full.guideFor('en'), contains('Blurs along a diagonal axis.'));
      expect(full.guideFor('ko'), contains('Blurs along a diagonal axis.'));

      final guideOnly = shelfMetaOfFile('${root.path}/Only Guide.tgpu.js');
      expect(guideOnly, isNotNull);
      expect(guideOnly!.isEmpty, isTrue);
      expect(guideOnly.guide, 'Lightweight guide without attribution.');
    });

    test('all shipped shelf meta.yaml files parse cleanly via Dart YAML and populate guides', () {
      const dirs = [
        '../shelves/expressions',
        '../shelves/relations',
        '../shelves/behaviours',
        '../shelves/audio_fx',
        '../shelves/solids',
        '../shelves/create/cavalry',
        '../shelves/create/over_footage',
        '../shelves/create/repeats',
        '../shelves/create/shapes',
        '../shelves/effects/blur',
        '../shelves/effects/color',
        '../shelves/effects/distort',
        '../shelves/effects/generate',
        '../shelves/effects/geometry',
        '../shelves/effects/glitch',
        '../shelves/effects/key',
        '../shelves/effects/move',
        '../shelves/effects/stylize',
        '../shelves/effects/transition',
        '../shelves/effects/utility',
      ];
      clearShelfMetaCache();
      addTearDown(clearShelfMetaCache);
      var checked = 0;
      final missing = <String>[];
      for (final d in dirs) {
        final dir = Directory(d);
        if (!dir.existsSync()) continue;
        for (final ent in dir.listSync()) {
          if (ent is! File) continue;
          final name = ent.path.split('/').last;
          if (name.endsWith('.ui.js') || name == 'ui.js') continue;
          if (!RegExp(
            r'\.(fs|js|wgsl|css|af|lua)$',
            caseSensitive: false,
          ).hasMatch(name)) {
            continue;
          }
          checked++;
          final meta = shelfMetaOfFile(ent.path);
          if (meta == null || meta.guide.isEmpty) {
            missing.add(ent.path);
          }
        }
      }
      expect(checked, greaterThan(800));
      expect(
        missing,
        isEmpty,
        reason:
            'Missing or unparseable meta.yaml guide for: ${missing.take(10).join(', ')}',
      );
    });
  });

  group('GuideTranslator markdown protection and caching', () {
    test('protects fenced code, inline code, and link URLs across translation', () {
      const md =
          '# Field\nUse `Copies` >= 8 and [docs](https://example.com/a).\n```js\nconst k = 1;\n```\n';
      final p = protectMarkdown(md);
      expect(p.masked.contains('`Copies`'), isFalse);
      expect(p.masked.contains('https://example.com/a'), isFalse);
      expect(p.masked.contains('const k = 1;'), isFalse);
      expect(restoreMarkdown(p.masked, p.slots), md);
    });

    test('detects English and Japanese guides accurately', () {
      expect(detectGuideLanguage('# Field\nSpatial radial falloff.'), 'en');
      expect(detectGuideLanguage('# Field\nコピー配列を拡大します。'), 'ja');
    });

    test(
      'extractPairModelSpec selects Release build with split CJK vocabs',
      () {
        final registry = {
          'baseUrl': 'https://example.test/bucket',
          'models': {
            'en-ja': [
              {
                'releaseStatus': null,
                'files': {
                  'model': {'path': 'models/en-ja/dev/model.bin.gz'},
                },
              },
              {
                'releaseStatus': 'Release',
                'files': {
                  'model': {'path': 'models/en-ja/rel/model.bin.gz'},
                  'lexicalShortlist': {'path': 'models/en-ja/rel/lex.bin.gz'},
                  'srcVocab': {'path': 'models/en-ja/rel/srcvocab.spm.gz'},
                  'trgVocab': {'path': 'models/en-ja/rel/trgvocab.spm.gz'},
                },
              },
            ],
          },
        };
        final spec = GuideTranslator.extractPairModelSpec(registry, 'en', 'ja');
        expect(spec, isNotNull);
        expect(spec!.baseUrl, 'https://example.test/bucket/');
        expect(spec.files['model'], 'models/en-ja/rel/model.bin.gz');
        expect(spec.files['srcVocab'], 'models/en-ja/rel/srcvocab.spm.gz');
        expect(spec.files['trgVocab'], 'models/en-ja/rel/trgvocab.spm.gz');
      },
    );

    test('live offline Bergamot translates Field.vism/README.md en->ja preserving code spans', () async {
      final prevHttp = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = prevHttp);
      final md = File('../shelves/expressions/Field.vism/README.md')
          .readAsStringSync();
      if (!GuideTranslator.hasLocalModel('en', 'ja')) {
        final dlErr = await GuideTranslator.downloadModel('en', 'ja');
        expect(dlErr, isNull);
      }
      final res = await GuideTranslator.translateMarkdown(
        md,
        fromLang: 'en',
        toLang: 'ja',
      );
      expect(res.error, isNull);
      expect(res.text, isNotNull);
      expect(detectGuideLanguage(res.text!), 'ja');
      expect(res.text!, contains('`Copies`'));
      expect(res.text!, contains('`Field`'));
    }, skip: Platform.environment['MOTOLII_TEST_BERGAMOT'] != '1');
  });

  group('ValuesCard instrument and CodeGuideView', () {
    testWidgets(
      'ValuesCard shows hint/IO and jumps to Code tab for ? and </>',
      (tester) async {
        var fixed = false;
        var openedCode = false;
        var openedGuide = false;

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
            cardGuide: (_, _) => (
              markdown:
                  'Spatial radial falloff over copies.\n- **Size**: Radius.',
              sourceLang: 'en',
              originalMarkdown: null,
              exampleLabel: null,
              onTryExample: null,
              onTranslate: null,
              onDownloadModel: null,
              onRewriteWithAgent: () {},
            ),
            cardGuideView: (cardName, guide, {onOpenInCode}) => CodeGuideView(
              cardName: cardName,
              guide: guide,
              compact: true,
              onOpenInCode: onOpenInCode,
            ),
            cardOpenGuide: (_, _) =>
                () => openedGuide = true,
            cardIoSummary: (_, _) => 'copies → x, y, size',
            cardHint: (_, _) => (
              message: '1 item only — needs multiple copies or children',
              actions: [(label: 'Set copies: 8', run: () => fixed = true)],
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

        // Clicking ? opens the compact guide inline above the sliders first.
        await tester.tap(find.byKey(const ValueKey('card-guide:Field')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('card-guide-panel:Field')),
          findsOneWidget,
        );
        final guideBottom = tester
            .getBottomLeft(find.byKey(const ValueKey('card-guide-panel:Field')))
            .dy;
        final sliderTop = tester.getTopLeft(find.text('Size')).dy;
        expect(guideBottom, lessThanOrEqualTo(sliderTop));

        // Clicking `Open in Code ↗` hands off to the Code tab and closes the inline guide.
        await tester.tap(find.byKey(const ValueKey('card-guide-open-code')));
        await tester.pumpAndSettle();
        expect(openedGuide, isTrue);
        expect(
          find.byKey(const ValueKey('card-guide-panel:Field')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'CodeGuideView translates per app language, toggles original, and runs example',
      (tester) async {
        GuideTranslator.targetLocaleOverride = 'ja';
        GuideTranslator.autoTranslate = false;
        addTearDown(() {
          GuideTranslator.targetLocaleOverride = null;
          GuideTranslator.autoTranslateOverride = null;
        });

        var tried = false;
        var rewrote = false;
        final guide = (
          markdown: '# Field\nRadial falloff over copies.',
          sourceLang: 'en',
          originalMarkdown: null,
          exampleLabel: '8 copies + Radial Field',
          onTryExample: () => tried = true,
          onTranslate: (String lang) async => (
            text: '# Field\nコピーへの放射状フォールオフ。',
            error: null,
            needsModel: false,
          ),
          onDownloadModel: null,
          onRewriteWithAgent: () => rewrote = true,
        );

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: SingleChildScrollView(
              child: CodeGuideView(cardName: 'Field', guide: guide),
            ),
          ),
        );

        expect(find.text('Radial falloff over copies.'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('code-guide-translate')));
        await tester.pumpAndSettle();
        expect(find.text('コピーへの放射状フォールオフ。'), findsOneWidget);

        // Toggle back to original text cleanly.
        await tester.tap(find.byKey(const ValueKey('code-guide-translate')));
        await tester.pumpAndSettle();
        expect(find.text('Radial falloff over copies.'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('code-guide-try-example')));
        expect(tried, isTrue);

        await tester.tap(
          find.byKey(const ValueKey('code-guide-rewrite-agent')),
        );
        expect(rewrote, isTrue);
      },
    );

    testWidgets(
      'CodeCellFileStrip highlights open files, scrolls when narrow, and CodeSubCell toggles independently',
      (tester) async {
        final picked = <String>[];
        var blankTaps = 0;
        var uiOpen = false;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: StatefulBuilder(
              builder: (context, setState) => Align(
                alignment: Alignment.topLeft,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 150,
                      height: 26,
                      child: CodeCellFileStrip(
                        files: const [
                          (id: 'main.js', label: 'main.js'),
                          (id: 'ui.js', label: 'ui.js'),
                          (id: 'helpers.js', label: 'helpers.js'),
                          (id: 'example.json', label: 'example.json'),
                          (id: 'guide', label: 'Guide'),
                        ],
                        openIds: {'main.js', if (uiOpen) 'ui.js'},
                        open: true,
                        onSelect: (id) {
                          picked.add(id);
                          if (id == 'ui.js') setState(() => uiOpen = true);
                        },
                        onBlankTap: () => blankTaps++,
                      ),
                    ),
                    SizedBox(
                      width: 300,
                      child: CodeSubCell(
                        id: 'ui.js',
                        label: 'ui.js',
                        role: 'Vism UI',
                        open: uiOpen,
                        onToggle: () => setState(() => uiOpen = !uiOpen),
                        child: const Text('ui body'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('ui body'), findsNothing);

        await tester.tap(find.byKey(const ValueKey('code-cell-tab:ui.js')));
        await tester.pumpAndSettle();
        expect(picked, ['ui.js']);
        expect(find.text('ui body'), findsOneWidget);

        // Sub-cell header collapses it again independently.
        await tester.tap(find.byKey(const ValueKey('code-subcell-head:ui.js')));
        await tester.pumpAndSettle();
        expect(find.text('ui body'), findsNothing);

        // Drag horizontally to reveal overflowing files on the right.
        await tester.drag(
          find.byType(SingleChildScrollView),
          const Offset(-200, 0),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('code-cell-tab:guide')));
        expect(picked, ['ui.js', 'guide']);
        expect(blankTaps, 0);
      },
    );
  });
}
