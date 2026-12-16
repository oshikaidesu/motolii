import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/storage/media/guide_translator.dart';
import 'package:motolii/storage/shelf/shelf_meta.dart'
    show clearShelfMetaCache, shelfMetaOfFile;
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
}
