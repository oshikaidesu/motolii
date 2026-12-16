// Pure-Dart unit tests for the Fonts shelf: script probe priority, multilingual native specimens,
// filter tag ordering, font file queue cancellation, and composite font preset resolution/persistence.
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/storage/fonts/composite_presets_file.dart'
    show compositePresetsAt, compositePresetsKept;
import 'package:motolii/storage/shelf/shelf_tags.dart';
import 'package:motolii/widgets/painting/font_files.dart';
import 'package:motolii/workspace/dock/fonts/composite_presets.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/font_tile.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/state/media/fonts_service.dart';

const _sampleFonts = <FontFile>[
  FontFile('Avenir Next', path: '/fonts/AvenirNext.ttc'),
  FontFile('Baskerville', path: '/fonts/Baskerville.ttc'),
  FontFile('Century Gothic', path: '/fonts/CenturyGothic.ttf'),
  FontFile('Helvetica Neue', path: '/fonts/HelveticaNeue.ttc'),
  FontFile(
    'Hiragino Sans',
    path: '/fonts/HiraginoSans.ttc',
    script: 'Japanese',
    sample: '加盟国は、国際連合と協力して',
  ),
  FontFile(
    'YuMincho',
    path: '/fonts/YuMincho.ttc',
    script: 'Japanese',
    sample: '加盟国は、国際連合と協力して',
  ),
  FontFile(
    'Geeza Pro',
    path: '/fonts/GeezaPro.ttc',
    script: 'Arabic',
    sample: 'ولما كان من',
  ),
  FontFile(
    'Apple SD Gothic Neo',
    path: '/fonts/AppleSDGothicNeo.ttc',
    script: 'Korean',
    sample: '인간이 폭정과 억압에',
  ),
  FontFile('Menlo', path: '/fonts/Menlo.ttc'),
];

const _sampleTags = <String, Set<String>>{
  '/fonts/AvenirNext.ttc': {'sans', 'russian', 'greek'},
  '/fonts/Baskerville.ttc': {'serif', 'italic'},
  '/fonts/CenturyGothic.ttf': {'sans', 'russian', 'greek'},
  '/fonts/HelveticaNeue.ttc': {'sans', 'bold'},
  '/fonts/HiraginoSans.ttc': {'japanese', 'sans'},
  '/fonts/YuMincho.ttc': {'japanese', 'serif'},
  '/fonts/GeezaPro.ttc': {'arabic', 'sans'},
  '/fonts/AppleSDGothicNeo.ttc': {'korean', 'sans'},
  '/fonts/Menlo.ttc': {'mono', 'russian', 'greek'},
};

void main() {
  late Directory presetTempDir;

  setUp(() {
    presetTempDir = Directory.systemTemp.createTempSync('motolii_presets_');
    compositePresetsAt(File('${presetTempDir.path}/composite_presets.json'));
  });

  tearDown(() {
    if (presetTempDir.existsSync()) presetTempDir.deleteSync(recursive: true);
    resetFontFileQueueForTest();
  });

  group('Script probe priority and native specimens', () {
    test(
      'distinctive scripts precede Latin, and Cyrillic/Greek follow Latin',
      () {
        final raw = <(String, String)>[
          ('Simplified Han', '人人有权享有生命'),
          ('Devanagari', 'चूंकि अगर अन्याययुक्त'),
          ('Arabic', 'ولما كان من'),
          ('Cyrillic', 'принимая во'),
          ('Japanese', '加盟国は、国際連合と協力して'),
          ('Korean', '인간이 폭정과 억압에'),
          ('Greek', 'Όλοι οι άνθρωποι'),
          ('Hebrew', 'גדולה מזו, לא'),
          ('Thai', 'ทุกคนมีสิทธิที่จะได'),
        ];
        final probes = buildFontScriptProbes(raw, fontSampleLine);
        int indexOfScript(String? s) => probes.indexWhere((p) => p.script == s);

        final latinIdx = indexOfScript(null);
        expect(
          indexOfScript('Japanese'),
          lessThan(indexOfScript('Simplified Han')),
        );
        expect(
          indexOfScript('Korean'),
          lessThan(indexOfScript('Simplified Han')),
        );
        expect(indexOfScript('Japanese'), lessThan(latinIdx));
        expect(indexOfScript('Korean'), lessThan(latinIdx));
        expect(indexOfScript('Simplified Han'), lessThan(latinIdx));
        expect(indexOfScript('Arabic'), lessThan(latinIdx));
        expect(indexOfScript('Hebrew'), lessThan(latinIdx));
        expect(indexOfScript('Thai'), lessThan(latinIdx));
        expect(indexOfScript('Devanagari'), lessThan(latinIdx));
        expect(indexOfScript('Cyrillic'), greaterThan(latinIdx));
        expect(indexOfScript('Greek'), greaterThan(latinIdx));
      },
    );

    test('nativeFontSample trusts engine script and never false-matches family substrings', () {
      const centuryGothic = FontFile('Century Gothic', path: '/fonts/cg.ttf');
      const chancery = FontFile('Apple Chancery', path: '/fonts/chancery.ttf');
      const hiragino = FontFile(
        'Hiragino Sans',
        path: '/fonts/hira.ttc',
        script: 'Japanese',
        sample: '加盟国は、国際連合と協力して',
      );
      const geeza = FontFile(
        'Geeza Pro',
        path: '/fonts/geeza.ttc',
        script: 'Arabic',
        sample: 'ولما كان من',
      );

      expect(
        nativeFontSample(centuryGothic, const {'sans'}, list: true),
        fontSampleLine,
      );
      expect(
        nativeFontSample(chancery, const {'script'}, list: true),
        fontSampleLine,
      );
      expect(
        nativeFontSample(hiragino, const {'japanese'}, list: true),
        'あア永 表現 Aa 12',
      );
      expect(
        nativeFontSample(hiragino, const {'japanese'}, list: false),
        'あア永',
      );
      expect(
        nativeFontSample(geeza, const {'arabic'}, list: true),
        'ولما كان من',
      );
    });

    test(
      'sortFontFilterTags puts practical tags ahead of russian and greek',
      () {
        final sorted = sortFontFilterTags({
          'russian': 240,
          'greek': 220,
          'sans': 90,
          'japanese': 24,
          'serif': 40,
          'mono': 12,
        });
        final keys = [for (final e in sorted) e.key];
        expect(keys.indexOf('japanese'), lessThan(keys.indexOf('russian')));
        expect(keys.indexOf('sans'), lessThan(keys.indexOf('russian')));
        expect(keys.indexOf('serif'), lessThan(keys.indexOf('greek')));
        expect(keys.indexOf('mono'), lessThan(keys.indexOf('greek')));
      },
    );

    test('fontFileFamily deferLoad avoids queuing and cancelQueuedFontFile drops queued entries', () {
      resetFontFileQueueForTest();
      expect(fontFileFamily('/tmp/nonexistent-a.ttf', deferLoad: true), isNull);
      expect(queuedFontFileCountForTest, 0);

      fontFileFamily('/tmp/nonexistent-1.ttf');
      fontFileFamily('/tmp/nonexistent-2.ttf');
      fontFileFamily('/tmp/nonexistent-3.ttf');
      expect(isFontQueuedForTest('/tmp/nonexistent-3.ttf'), isTrue);
      cancelQueuedFontFile('/tmp/nonexistent-3.ttf');
      expect(isFontQueuedForTest('/tmp/nonexistent-3.ttf'), isFalse);
    });
  });

  group(
    'Composite font presets (built-in resolution, staging, custom persistence)',
    () {
      test('resolves all 5 built-in presets strictly from installed fonts and omits missing combos', () {
        final presets = resolveBuiltInCompositePresets(
          _sampleFonts,
          tagsOf: (f) => _sampleTags[f.path] ?? const {},
        );
        final ids = [for (final p in presets) p.id];
        expect(
          ids,
          containsAll([
            'builtin:gothic-sans',
            'builtin:mincho-serif',
            'builtin:mincho-clean',
            'builtin:display-mono',
            'builtin:editorial-kana',
          ]),
        );

        final installedPaths = {for (final f in _sampleFonts) f.path!};
        for (final p in presets) {
          expect(installedPaths, contains(p.base));
          for (final path in p.classes.values) {
            expect(installedPaths, contains(path));
          }
        }

        expect(resolveBuiltInCompositePresets([_sampleFonts.first]), isEmpty);

        final latinOnly = resolveBuiltInCompositePresets(const [
          FontFile('Avenir Next', path: '/fonts/AvenirNext.ttc'),
          FontFile('Menlo', path: '/fonts/Menlo.ttc'),
        ], tagsOf: (f) => _sampleTags[f.path] ?? const {});
        expect(latinOnly.length, 1);
        expect(latinOnly.first.id, 'builtin:sans-mono');
        expect(latinOnly.first.base, '/fonts/AvenirNext.ttc');
        expect(latinOnly.first.classes['digit'], '/fonts/Menlo.ttc');
      });

      test('FontsController persists custom presets across reloads, deletes cleanly, and stages pending classes', () {
        final reads = ValueNotifier<int>(0);
        final ctrl = FontsController(reads, ShelfTags());
        addTearDown(() {
          ctrl.dispose();
          reads.dispose();
        });

        final saved = ctrl.saveCustomPreset(
          name: 'MV Title',
          base: '/fonts/HiraginoSans.ttc',
          classes: const {
            'hiragana': '/fonts/YuMincho.ttc',
            'kanji': '/fonts/HiraginoSans.ttc',
          },
        );
        expect(saved.classes, {'hiragana': '/fonts/YuMincho.ttc'});
        expect(compositePresetsKept().length, 1);

        final freshReads = ValueNotifier<int>(0);
        final freshCtrl = FontsController(freshReads, ShelfTags());
        addTearDown(() {
          freshCtrl.dispose();
          freshReads.dispose();
        });
        expect(freshCtrl.customPresets.length, 1);
        expect(freshCtrl.customPresets.first.name, 'MV Title');
        expect(
          freshCtrl.customPresets.first.classes['hiragana'],
          '/fonts/YuMincho.ttc',
        );

        freshCtrl.applyPendingPreset('/fonts/HiraginoSans.ttc', const {
          'latin': '/fonts/HelveticaNeue.ttc',
          'kanji': '/fonts/HiraginoSans.ttc',
        });
        expect(freshCtrl.pendingBaseFont, '/fonts/HiraginoSans.ttc');
        expect(freshCtrl.pendingClassFonts, {
          'latin': '/fonts/HelveticaNeue.ttc',
        });

        freshCtrl.deleteCustomPreset(saved.id);
        expect(freshCtrl.customPresets, isEmpty);
        expect(compositePresetsKept(), isEmpty);
      });
    },
  );
}
