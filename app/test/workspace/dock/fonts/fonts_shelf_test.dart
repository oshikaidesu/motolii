// Unit and widget tests for the Fonts shelf: composite font header, script probe priority,
// multilingual native specimens, scroll-queue cancellation, and full-width footer.
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' show StringUtf8Pointer, Utf8, Utf8Pointer, using;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_bindings.dart' as c;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/storage/fonts/composite_presets_file.dart'
    show compositePresetsAt, compositePresetsKept;
import 'package:motolii/storage/guide_translator.dart' show GuideTranslator;
import 'package:motolii/widgets/font_files.dart';
import 'package:motolii/widgets/text_gestures.dart'
    show textClassPicked, wordsPicked;
import 'package:motolii/workspace/dock/common/shelf_tags.dart';
import 'package:motolii/workspace/dock/fonts/composite_presets.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/font_tile.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/dock/fonts/fonts_shelf.dart';
import 'package:motolii/workspace/shelf/shelf_context.dart';
import 'package:motolii/workspace/state/media/fonts_service.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

typedef _LaterCall = ({
  String call,
  int layer,
  String name,
  String word,
  double number,
});

class _FakeBindings implements c.MotoliiBindings {
  final calls = <_LaterCall>[];
  int _ticket = 0;

  @override
  // ignore: non_constant_identifier_names
  int motolii_rate(Pointer<c.Motolii> m) => 60;

  @override
  // ignore: non_constant_identifier_names
  int motolii_later(
    Pointer<c.Motolii> m,
    Pointer<Utf8> call,
    int layer,
    Pointer<Utf8> name,
    Pointer<Utf8> word,
    double number,
  ) {
    final cName = call.toDartString();
    final nName = name.toDartString();
    final wWord = word.toDartString();
    calls.add((
      call: cName,
      layer: layer,
      name: nName,
      word: wWord,
      number: number,
    ));
    onLater?.call(cName, layer, nName, wWord, number);
    return ++_ticket;
  }

  void Function(
    String call,
    int layer,
    String name,
    String word,
    double number,
  )?
  onLater;

  @override
  // ignore: non_constant_identifier_names
  int motolii_answer(Pointer<c.Motolii> m, int ticket) => 1;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_answer_why(Pointer<c.Motolii> m) => nullptr;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_error(Pointer<c.Motolii> m) => nullptr;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeEngine implements Motolii {
  _FakeEngine(this.spy);
  final _FakeBindings spy;

  @override
  String get libPath => '';
  @override
  bool get isClosed => false;
  @override
  c.MotoliiBindings get bindings => spy;
  @override
  EngineHandle get handle => nullptr;
  @override
  Map<String, dynamic> documentSnapshot = const {};
  @override
  final layerSnapshots = <int, Map<String, dynamic>>{};
  @override
  bool structureTaken = false;
  @override
  final layersTaken = <int>{};
  @override
  bool layerListTaken = false;
  @override
  final shownOf = <String, Shown?>{};
  @override
  final kindProperties = <String, Set<String>>{};
  @override
  final asked = <int, Set<String>>{};
  @override
  final fontKinds = <String, Set<String>>{};
  @override
  Map<String, dynamic> momentSnapshot = const {'layer': <String, dynamic>{}};
  @override
  String get answerWhy => '';
  @override
  Float64List timeLayout = Float64List(0);
  @override
  final timeIndex = <int, int>{};
  @override
  void takeSnapshots([int taken = 1]) {}
  @override
  final Set<String> shaping = const {};
  @override
  Set<int> watched = const {};
  @override
  void Function({
    required bool document,
    required bool moment,
    required bool cache,
  })?
  listener;
  @override
  List<int> get layers =>
      ((documentSnapshot['layers'] as List<dynamic>?) ?? const []).cast<int>();
  @override
  String whole(String file) => file;

  @override
  T withStrings<T>(List<String> words, T Function(List<Pointer<Utf8>>) call) =>
      using((a) => call([for (final w in words) w.toNativeUtf8(allocator: a)]));

  void seedTextLayer({
    int id = 1,
    String name = 'Title',
    String text = 'Text',
    String file = '/fonts/AvenirNext.ttc',
    String textStyles = '',
  }) {
    put({
      'document': {
        'layers': [id],
        'seconds': 8.0,
        'wide': 1920,
        'high': 1080,
        'work': [0.0, 8.0],
        'marks': '',
        'guides': '',
        'settings': '',
      },
      'layer': {
        '0': {
          'value': {'frame_rate': 60, 'bpm': 0},
        },
        '$id': {
          'word': {
            'kind': 'text',
            'name': name,
            'text': text,
            'file': file,
            'text_styles': textStyles,
            'label': 'none',
          },
          'value': {
            'start': 0.0,
            'duration': -1.0,
            'visible': 1.0,
            'lock': 0.0,
            'parent': 0.0,
          },
          'words': <String, List<String>>{},
          'keys': <double>[],
          'keyTimes': <String, List<double>>{},
          'keyValues': <String, List<double>>{},
          'keyEasings': <String, List<String>>{},
        },
      },
    });
  }

  void seedShapeLayer({int id = 1, String name = 'Rect'}) {
    put({
      'document': {
        'layers': [id],
        'seconds': 8.0,
        'wide': 1920,
        'high': 1080,
        'work': [0.0, 8.0],
        'marks': '',
        'guides': '',
        'settings': '',
      },
      'layer': {
        '0': {
          'value': {'frame_rate': 60, 'bpm': 0},
        },
        '$id': {
          'word': {
            'kind': 'shape',
            'name': name,
            'shape': 'rect',
            'label': 'none',
          },
          'value': {
            'start': 0.0,
            'duration': -1.0,
            'visible': 1.0,
            'lock': 0.0,
            'parent': 0.0,
          },
          'words': <String, List<String>>{},
          'keys': <double>[],
          'keyTimes': <String, List<double>>{},
          'keyValues': <String, List<double>>{},
          'keyEasings': <String, List<String>>{},
        },
      },
    });
  }

  void setWord(int id, String name, String value) {
    final snap = layerSnapshots[id];
    if (snap == null) return;
    final words = Map<String, dynamic>.from((snap['word'] as Map?) ?? const {});
    words[name] = value;
    layerSnapshots[id] = {...snap, 'word': words};
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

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

({
  WorkspaceController ws,
  _FakeBindings spy,
  _FakeEngine engine,
  FontsController controller,
  ShelfMemory mem,
  ValueNotifier<int> reads,
})
_makeHarness({
  bool textSelected = true,
  String text = 'Text',
  String file = '/fonts/AvenirNext.ttc',
  String textStyles = '',
}) {
  final spy = _FakeBindings();
  final engine = _FakeEngine(spy);
  if (textSelected) {
    engine.seedTextLayer(text: text, file: file, textStyles: textStyles);
  } else {
    engine.seedShapeLayer();
  }
  spy.onLater = (call, layer, name, word, _) {
    if (call == 'say') {
      engine.setWord(layer, name, word);
    }
  };
  final ws = WorkspaceController();
  ws.project.join(engine);
  ws.select(1);
  final reads = ValueNotifier<int>(0);
  final controller = FontsController(reads, ShelfTags());
  controller.seedForTest(_sampleFonts, tags: _sampleTags);
  final mem = ShelfMemory()..sel['Fonts'] = 'Avenir Next';
  return (
    ws: ws,
    spy: spy,
    engine: engine,
    controller: controller,
    mem: mem,
    reads: reads,
  );
}

Widget _hostFontsShelf({
  required WorkspaceController ws,
  required FontsController controller,
  required ShelfMemory mem,
  double width = 320,
  double height = 580,
}) => Directionality(
  textDirection: TextDirection.ltr,
  child: Overlay(
    initialEntries: [
      OverlayEntry(
        builder: (_) => Align(
          alignment: Alignment.topLeft,
          child: StatefulBuilder(
            builder: (context, setState) {
              final c = ShelfContext(
                'Fonts',
                mem,
                '',
                ws,
                (fn) => setState(fn),
                () {},
              );
              return WorkspaceScope(
                ws: ws,
                child: SizedBox(
                  width: width,
                  height: height,
                  child: FontsShelf(c, controller),
                ),
              );
            },
          ),
        ),
      ),
    ],
  ),
);

void main() {
  late Directory presetTempDir;

  setUp(() {
    presetTempDir = Directory.systemTemp.createTempSync('motolii_presets_');
    compositePresetsAt(File('${presetTempDir.path}/composite_presets.json'));
    textClassPicked.value = null;
    wordsPicked.value = null;
    GuideTranslator.targetLocaleOverride = 'en';
    Grey.shade.value = Shade.dark;
  });

  tearDown(() {
    if (presetTempDir.existsSync()) presetTempDir.deleteSync(recursive: true);
    textClassPicked.value = null;
    wordsPicked.value = null;
    GuideTranslator.targetLocaleOverride = null;
    Grey.shade.value = Shade.dark;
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

      // Queue > concurrency limit so a third item sits in _queue and can be cancelled.
      fontFileFamily('/tmp/nonexistent-1.ttf');
      fontFileFamily('/tmp/nonexistent-2.ttf');
      fontFileFamily('/tmp/nonexistent-3.ttf');
      expect(isFontQueuedForTest('/tmp/nonexistent-3.ttf'), isTrue);
      cancelQueuedFontFile('/tmp/nonexistent-3.ttf');
      expect(isFontQueuedForTest('/tmp/nonexistent-3.ttf'), isFalse);
    });
  });

  group('FontsShelf composite header, specimens, and footer', () {
    testWidgets(
      'uses latin slot id, parses legacy upper rule, and toggles closed even with rules',
      (tester) async {
        final h = _makeHarness(
          text: '表現とかなAa24',
          textStyles: "@kanji font-family: '/fonts/HiraginoSans.ttc'\n@upper font-family: '/fonts/Menlo.ttc'",
        );
        addTearDown(h.ws.dispose);
        addTearDown(h.controller.dispose);
        addTearDown(h.reads.dispose);

        await tester.pumpWidget(
          _hostFontsShelf(
            ws: h.ws,
            controller: h.controller,
            mem: h.mem,
            width: 320,
          ),
        );
        await tester.pump();

        // Auto-opened because layer already has composite rules.
        expect(
          find.byKey(const ValueKey('ws-fonts-composite-grid')),
          findsOneWidget,
        );
        // Duplicate Favorites button is gone.
        expect(find.byKey(const ValueKey('ws-fonts-favorites')), findsNothing);
        // Legacy @upper rule is displayed in the latin slot (no 'upper' slot exists).
        expect(
          find.byKey(const ValueKey('ws-fonts-class-upper')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey('ws-fonts-class-latin')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('ws-fonts-class-kanji')),
            matching: find.text('Hiragino Sans'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('ws-fonts-class-latin')),
            matching: find.text('Menlo'),
          ),
          findsOneWidget,
        );

        // Fixed 2-column x 3-row geometry check at 320px width (compact <= 170px even with preset strip).
        final headerBox = tester.getSize(
          find.byKey(const ValueKey('ws-fonts-header')),
        );
        expect(headerBox.height, lessThanOrEqualTo(170));
        final ys = {
          for (final k in const [
            'all',
            'kanji',
            'hiragana',
            'katakana',
            'latin',
            'digit',
          ])
            tester
                .getTopLeft(find.byKey(ValueKey('ws-fonts-class-$k')))
                .dy
                .round(),
        };
        expect(ys.length, 3);

        // Dead-click bug fix: tapping the toggle closes the composite panel even when classMap is non-empty!
        await tester.tap(
          find.byKey(const ValueKey('ws-fonts-composite-toggle')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('ws-fonts-composite-grid')),
          findsNothing,
        );

        // Tapping again re-opens it.
        await tester.tap(
          find.byKey(const ValueKey('ws-fonts-composite-toggle')),
        );
        await tester.pump();
        expect(
          find.byKey(const ValueKey('ws-fonts-composite-grid')),
          findsOneWidget,
        );

        // Clicking the slot clear 'x' removes the kanji override without mutating other rules.
        await tester.tap(
          find.byKey(const ValueKey('ws-fonts-class-clear-kanji')),
        );
        await tester.pump();
        final lastSay = h.spy.calls.lastWhere((e) => e.call == 'say');
        expect(lastSay.name, 'text_styles');
        expect(lastSay.word.contains('@kanji'), isFalse);
        expect(lastSay.word.contains('@upper'), isTrue);
      },
    );

    testWidgets('selecting latin slot writes @latin and clears legacy @upper', (
      tester,
    ) async {
      final h = _makeHarness(
        text: 'Hello 表現',
        textStyles: "@upper font-family: '/fonts/Menlo.ttc'",
      );
      addTearDown(h.ws.dispose);
      addTearDown(h.controller.dispose);
      addTearDown(h.reads.dispose);

      await tester.pumpWidget(
        _hostFontsShelf(
          ws: h.ws,
          controller: h.controller,
          mem: h.mem,
          width: 320,
        ),
      );
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('ws-fonts-class-latin')));
      await tester.pump();
      expect(textClassPicked.value, 'latin');

      // Slot specimen switches to Latin specimen across rows.
      expect(find.text('Aa Bb Motolii'), findsWidgets);

      // Tap Century Gothic row to assign to @latin.
      await tester.tap(find.text('Century Gothic  ·  sans'));
      await tester.pump();
      final lastSay = h.spy.calls.lastWhere((e) => e.call == 'say');
      expect(lastSay.name, 'text_styles');
      expect(
        lastSay.word,
        contains("@latin font-family: '/fonts/CenturyGothic.ttf'"),
      );
      expect(lastSay.word, isNot(contains('@upper')));
    });

    testWidgets(
      'keeps native specimens when Text layer says "Text", shows missing-class hint, and toggles Aa/Text',
      (tester) async {
        final h = _makeHarness(text: 'Text');
        addTearDown(h.ws.dispose);
        addTearDown(h.controller.dispose);
        addTearDown(h.reads.dispose);

        await tester.pumpWidget(
          _hostFontsShelf(
            ws: h.ws,
            controller: h.controller,
            mem: h.mem,
            width: 320,
          ),
        );
        await tester.pump();

        // Default mode shows native specimens even while layer text is "Text".
        expect(find.text('あア永 表現 Aa 12'), findsWidgets);
        expect(find.text('ولما كان من'), findsOneWidget);
        expect(find.text(fontSampleLine), findsWidgets);

        // Switching Aa -> Text shows live layer text.
        await tester.tap(find.byKey(const ValueKey('ws-fonts-mode-layer')));
        await tester.pump();
        expect(find.text('あア永 表現 Aa 12'), findsNothing);

        // Switching back to Aa restores native specimens.
        await tester.tap(find.byKey(const ValueKey('ws-fonts-mode-native')));
        await tester.pump();
        expect(find.text('あア永 表現 Aa 12'), findsWidgets);

        // Open composite and pick hiragana while layer text is "Text" -> quiet hint appears.
        await tester.tap(
          find.byKey(const ValueKey('ws-fonts-composite-toggle')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('ws-fonts-class-hiragana')));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('ws-fonts-class-missing-hint')),
          findsOneWidget,
        );
        expect(find.text('あいうえお とかな'), findsWidgets);
      },
    );

    testWidgets(
      'non-text click only selects for preview without mutating titleFont/bodyFont',
      (tester) async {
        final h = _makeHarness(textSelected: false);
        addTearDown(h.ws.dispose);
        addTearDown(h.controller.dispose);
        addTearDown(h.reads.dispose);

        h.ws.titleFont = '/fonts/OriginalTitle.ttf';
        h.ws.bodyFont = '/fonts/OriginalBody.ttf';

        await tester.pumpWidget(
          _hostFontsShelf(
            ws: h.ws,
            controller: h.controller,
            mem: h.mem,
            width: 320,
          ),
        );
        await tester.pump();

        await tester.tap(find.text('Hiragino Sans  ·  Japanese'));
        await tester.pump();

        expect(h.mem.sel['Fonts'], 'Hiragino Sans');
        expect(h.ws.titleFont, '/fonts/OriginalTitle.ttf');
        expect(h.ws.bodyFont, '/fonts/OriginalBody.ttf');
        expect(h.spy.calls.where((e) => e.call == 'add'), isEmpty);

        // Footer shows Place button and Similar toggle + Map link when expanded.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('ws-fonts-footer-action')),
            matching: find.text('Place'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('ws-fonts-similar-toggle')));
        await tester.pump();
        expect(find.text('Related fonts'), findsOneWidget);
        expect(find.byKey(const ValueKey('ws-fonts-open-map')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('ws-fonts-open-map')));
        await tester.pump();
        expect(h.mem.mapped.contains('Fonts'), isTrue);
      },
    );

    testWidgets(
      'preview word tap switches slot, footer tracks In use per slot, and Reset clears overrides',
      (tester) async {
        final h = _makeHarness(
          text: '表現とかなAa24',
          file: '/fonts/AvenirNext.ttc',
          textStyles: "@kanji font-family: '/fonts/HiraginoSans.ttc'\n@hiragana font-family: '/fonts/YuMincho.ttc'",
        );
        addTearDown(h.ws.dispose);
        addTearDown(h.controller.dispose);
        addTearDown(h.reads.dispose);

        await tester.pumpWidget(
          _hostFontsShelf(
            ws: h.ws,
            controller: h.controller,
            mem: h.mem,
            width: 320,
          ),
        );
        await tester.pump();

        // Base is Avenir Next (selected in mem) -> footer says In use.
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('ws-fonts-footer-action')),
            matching: find.text('In use'),
          ),
          findsOneWidget,
        );

        // Tap hiragana word in live preview -> switches active slot to hiragana.
        await tester.tap(
          find.byKey(const ValueKey('ws-fonts-preview-hiragana')),
        );
        await tester.pump();
        expect(textClassPicked.value, 'hiragana');

        // Footer target now shows "Title › Kana", and Avenir Next is no longer In use for Kana (YuMincho is).
        expect(find.text('Title › Kana'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('ws-fonts-footer-action')),
            matching: find.text('Apply'),
          ),
          findsOneWidget,
        );

        // Tap Reset -> clears all composite font overrides.
        await tester.tap(
          find.byKey(const ValueKey('ws-fonts-composite-reset')),
        );
        await tester.pump();
        expect(textClassPicked.value, isNull);
        final lastSay = h.spy.calls.lastWhere((e) => e.call == 'say');
        expect(lastSay.name, 'text_styles');
        expect(lastSay.word.trim(), isEmpty);
      },
    );

    testWidgets(
      'footer tag click filters font list and Japanese UI shows 合成 and 全体/漢字/かな',
      (tester) async {
        GuideTranslator.targetLocaleOverride = 'ja';
        final h = _makeHarness(
          text: 'Text',
          file: '/fonts/AvenirNext.ttc',
          textStyles: "@kanji font-family: '/fonts/HiraginoSans.ttc'",
        );
        addTearDown(h.ws.dispose);
        addTearDown(h.controller.dispose);
        addTearDown(h.reads.dispose);

        await tester.pumpWidget(
          _hostFontsShelf(
            ws: h.ws,
            controller: h.controller,
            mem: h.mem,
            width: 320,
          ),
        );
        await tester.pump();

        expect(find.text('合成 1'), findsOneWidget);
        expect(find.text('全体'), findsOneWidget);
        expect(find.text('漢字'), findsWidgets);
        expect(find.text('かな'), findsOneWidget);
        expect(find.text('カナ'), findsOneWidget);
        expect(find.text('英字'), findsOneWidget);
        expect(find.text('数字'), findsOneWidget);

        // Clicking a footer tag filters the shelf to that tag.
        await tester.tap(
          find.byKey(const ValueKey('ws-fonts-footer-tag-sans')),
        );
        await tester.pump();
        expect(h.mem.chip['Fonts'], 'sans');
      },
    );
  });

  group('Composite font presets (built-in resolution, 1-click apply, custom persistence)', () {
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

      // With only a single font installed, no broken preset is invented.
      expect(resolveBuiltInCompositePresets([_sampleFonts.first]), isEmpty);

      // Without Japanese fonts, falls back cleanly to available Latin + Mono combos only.
      final latinOnly = resolveBuiltInCompositePresets(const [
        FontFile('Avenir Next', path: '/fonts/AvenirNext.ttc'),
        FontFile('Menlo', path: '/fonts/Menlo.ttc'),
      ], tagsOf: (f) => _sampleTags[f.path] ?? const {});
      expect(latinOnly.length, 1);
      expect(latinOnly.first.id, 'builtin:sans-mono');
      expect(latinOnly.first.base, '/fonts/AvenirNext.ttc');
      expect(latinOnly.first.classes['digit'], '/fonts/Menlo.ttc');
    });

    testWidgets(
      '1-click preset applies base + all classes atomically in one undo block',
      (tester) async {
        final h = _makeHarness(
          text: '表現とかなAa24',
          file: '/fonts/AvenirNext.ttc',
          textStyles: "@kanji font-family: '/fonts/CenturyGothic.ttf'",
        );
        addTearDown(h.ws.dispose);
        addTearDown(h.controller.dispose);
        addTearDown(h.reads.dispose);

        await tester.pumpWidget(
          _hostFontsShelf(
            ws: h.ws,
            controller: h.controller,
            mem: h.mem,
            width: 320,
          ),
        );
        await tester.pump();

        h.spy.calls.clear();
        await tester.tap(
          find.byKey(const ValueKey('ws-fonts-preset-builtin:gothic-sans')),
        );
        await tester.pump();

        // Wrapped in a single together (1 undo step) setting file + text_styles.
        expect(h.spy.calls.first.call, 'together');
        expect(h.spy.calls.first.number, 1);
        expect(h.spy.calls.last.call, 'together');
        final fileSay = h.spy.calls.firstWhere(
          (c) => c.call == 'say' && c.name == 'file',
        );
        final stylesSay = h.spy.calls.firstWhere(
          (c) => c.call == 'say' && c.name == 'text_styles',
        );
        expect(fileSay.word, '/fonts/HiraginoSans.ttc');
        // Stale @kanji override is cleared; @latin and @digit are set to Helvetica Neue.
        expect(stylesSay.word, isNot(contains('@kanji')));
        expect(
          stylesSay.word,
          contains("@latin font-family: '/fonts/HelveticaNeue.ttc'"),
        );
        expect(
          stylesSay.word,
          contains("@digit font-family: '/fonts/HelveticaNeue.ttc'"),
        );
      },
    );

    testWidgets('non-text preset stages pending base + classes for + Text', (
      tester,
    ) async {
      final h = _makeHarness(textSelected: false);
      addTearDown(h.ws.dispose);
      addTearDown(h.controller.dispose);
      addTearDown(h.reads.dispose);

      await tester.pumpWidget(
        _hostFontsShelf(
          ws: h.ws,
          controller: h.controller,
          mem: h.mem,
          width: 320,
        ),
      );
      await tester.pump();

      // Open composite panel and click Gothic x Sans preset while no text layer is selected.
      await tester.tap(find.byKey(const ValueKey('ws-fonts-composite-toggle')));
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey('ws-fonts-preset-builtin:gothic-sans')),
      );
      await tester.pump();

      expect(h.controller.pendingBaseFont, '/fonts/HiraginoSans.ttc');
      expect(
        h.controller.pendingClassFonts['latin'],
        '/fonts/HelveticaNeue.ttc',
      );
      expect(
        h.controller.pendingClassFonts['digit'],
        '/fonts/HelveticaNeue.ttc',
      );

      // Clicking + Text creates the new text layer with the staged Base font.
      await tester.tap(find.byKey(const ValueKey('ws-fonts-add-text')));
      await tester.pump();
      final addCall = h.spy.calls.firstWhere((c) => c.call == 'add');
      expect(addCall.name, 'text');
      expect(addCall.word, '/fonts/HiraginoSans.ttc');
    });

    testWidgets(
      'saves custom preset inline, persists across controller reload, and deletes cleanly',
      (tester) async {
        final h = _makeHarness(
          text: '表現とかなAa24',
          file: '/fonts/HiraginoSans.ttc',
          textStyles: "@hiragana font-family: '/fonts/YuMincho.ttc'",
        );
        addTearDown(h.ws.dispose);
        addTearDown(h.controller.dispose);
        addTearDown(h.reads.dispose);

        await tester.pumpWidget(
          _hostFontsShelf(
            ws: h.ws,
            controller: h.controller,
            mem: h.mem,
            width: 320,
          ),
        );
        await tester.pump();

        // Click + Save to open inline name input (no modal).
        await tester.tap(find.byKey(const ValueKey('ws-fonts-preset-save')));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('ws-fonts-preset-name-field')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const ValueKey('ws-fonts-preset-name-field')),
          'MV Title',
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const ValueKey('ws-fonts-preset-save-confirm')),
        );
        await tester.pump();

        // Persisted on disk and immediately visible in the strip.
        final stored = compositePresetsKept();
        expect(stored.length, 1);
        expect(stored.first.name, 'MV Title');
        expect(stored.first.base, '/fonts/HiraginoSans.ttc');
        expect(stored.first.classes['hiragana'], '/fonts/YuMincho.ttc');
        expect(find.text('MV Title'), findsOneWidget);

        // Reloading into a fresh FontsController restores the saved preset from disk.
        final freshReads = ValueNotifier<int>(0);
        final freshCtrl = FontsController(freshReads, ShelfTags());
        addTearDown(freshReads.dispose);
        addTearDown(freshCtrl.dispose);
        expect(freshCtrl.customPresets.length, 1);
        expect(freshCtrl.customPresets.first.name, 'MV Title');

        // Clicking the quiet 'x' deletes the custom preset from UI and disk.
        final savedId = stored.first.id;
        await tester.tap(
          find.byKey(ValueKey('ws-fonts-preset-delete-$savedId')),
        );
        await tester.pump();
        expect(find.text('MV Title'), findsNothing);
        expect(compositePresetsKept(), isEmpty);
      },
    );
  });
}
