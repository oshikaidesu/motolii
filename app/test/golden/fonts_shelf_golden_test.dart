// Golden: Fonts shelf contact sheets (Dark & Light) at 320px and 372px widths:
//   Col 1 (320px): Composite collapsed + multilingual native specimens + full-width footer
//   Col 2 (320px): Composite expanded (2x3 grid, Kanji/Kana assigned, quiet missing-class hint)
//   Col 3 (372px): Composite expanded (EN) + Related fonts expanded with Map link
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/fonts_shelf_golden_test.dart
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' show StringUtf8Pointer, Utf8, using;
import 'package:flutter/services.dart' show FontLoader, rootBundle;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_bindings.dart' as c;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/fonts/composite_presets_file.dart'
    show compositePresetsAt, compositePresetsKeep;
import 'package:motolii/storage/media/guide_translator.dart'
    show GuideTranslator;
import 'package:motolii/widgets/gestures/text_gestures.dart'
    show textClassPicked, wordsPicked;
import 'package:motolii/storage/shelf/shelf_tags.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/dock/fonts/fonts_shelf.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

import '../main_tests_only.dart';

class _GoldenBindings implements c.MotoliiBindings {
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
  ) => ++_ticket;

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

class _GoldenEngine implements Motolii {
  _GoldenEngine(this.spy);
  final _GoldenBindings spy;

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

  void seedText({
    required String name,
    required String text,
    required String file,
    String textStyles = '',
  }) {
    put({
      'document': {
        'layers': [1],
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
        '1': {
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

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

// Synthetic font paths pre-registered into Flutter's FontLoader in setUpAll so goldens are 100% deterministic.
const _goldenFonts = <FontFile>[
  FontFile('Inter', path: '/fonts/Inter.ttf'),
  FontFile(
    'Noto Sans JP',
    path: '/fonts/NotoSansJP-Regular.otf',
    script: 'Japanese',
    sample: '加盟国は、国際連合と協力して',
  ),
  FontFile(
    'Hiragino Mincho',
    path: '/fonts/HiraginoMincho.ttc',
    script: 'Japanese',
    sample: '加盟国は、国際連合と協力して',
  ),
  FontFile(
    'Shippori Mincho',
    path: '/fonts/ShipporiMincho.otf',
    script: 'Japanese',
    sample: '加盟国は、国際連合と協力して',
  ),
  FontFile('Menlo', path: '/fonts/Menlo.ttc'),
  FontFile('Avenir Next', path: '/fonts/AvenirNext.ttc'),
  FontFile('Baskerville', path: '/fonts/Baskerville.ttc'),
  FontFile('Helvetica Neue', path: '/fonts/HelveticaNeue.ttc'),
];

const _goldenTags = <String, Set<String>>{
  '/fonts/Inter.ttf': {'sans', 'russian', 'greek'},
  '/fonts/NotoSansJP-Regular.otf': {'japanese', 'sans'},
  '/fonts/HiraginoMincho.ttc': {'japanese', 'serif'},
  '/fonts/ShipporiMincho.otf': {'japanese', 'serif'},
  '/fonts/Menlo.ttc': {'mono', 'russian', 'greek'},
  '/fonts/AvenirNext.ttc': {'sans', 'russian'},
  '/fonts/Baskerville.ttc': {'serif', 'italic'},
  '/fonts/HelveticaNeue.ttc': {'sans', 'bold', 'greek'},
};

Future<void> _registerGoldenFonts() async {
  final inter = await rootBundle.load('fonts/Inter-Regular.ttf');
  final jp = await rootBundle.load('fonts/NotoSansJP-Regular.otf');
  for (final family in const ['Avenir Next', 'Baskerville', 'Helvetica Neue']) {
    await (FontLoader(family)..addFont(Future.value(inter))).load();
  }
  for (final family in const ['Hiragino Mincho', 'Shippori Mincho']) {
    await (FontLoader(family)..addFont(Future.value(jp))).load();
  }
}

({
  WorkspaceController ws,
  FontsController ctrl,
  ShelfMemory mem,
  ValueNotifier<int> reads,
})
_buildColumnData({
  required String layerName,
  required String text,
  required String baseFile,
  required String selectedFamily,
  String textStyles = '',
  Set<String> starred = const {'Noto Sans JP'},
}) {
  final engine = _GoldenEngine(_GoldenBindings())
    ..seedText(
      name: layerName,
      text: text,
      file: baseFile,
      textStyles: textStyles,
    );
  final ws = WorkspaceController()
    ..project.join(engine)
    ..select(1);
  final reads = ValueNotifier<int>(0);
  final ctrl = FontsController(reads, ShelfTags())
    ..seedForTest(_goldenFonts, tags: _goldenTags);
  final mem = ShelfMemory()
    ..sel['Fonts'] = selectedFamily
    ..starred.clear()
    ..starred.addAll(starred);
  return (ws: ws, ctrl: ctrl, mem: mem, reads: reads);
}

Widget _paneFrame({
  required String caption,
  required double width,
  required WorkspaceController ws,
  required FontsController ctrl,
  required ShelfMemory mem,
  required Key shelfKey,
}) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  mainAxisSize: MainAxisSize.min,
  children: [
    Padding(
      padding: EdgeInsets.only(bottom: Shape.s(6)),
      child: Text(caption, style: TextStyles.micro(Grey.g63)),
    ),
    Container(
      width: width,
      height: 620,
      decoration: BoxDecoration(
        color: WindowTokens.body,
        border: Border.all(color: WindowTokens.line),
      ),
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
            child: FontsShelf(c, ctrl, key: shelfKey),
          );
        },
      ),
    ),
  ],
);

Future<void> _pumpContactSheet(
  WidgetTester tester, {
  required Shade shade,
  required String goldenFile,
}) async {
  Grey.shade.value = shade;
  textClassPicked.value = null;
  wordsPicked.value = null;
  GuideTranslator.targetLocaleOverride = 'ja';

  final col1 = _buildColumnData(
    layerName: 'Title',
    text: 'Text',
    baseFile: '/fonts/Inter.ttf',
    selectedFamily: 'Noto Sans JP',
  );
  final col2 = _buildColumnData(
    layerName: 'Title',
    text: 'Text',
    baseFile: '/fonts/Inter.ttf',
    selectedFamily: 'Hiragino Mincho',
    textStyles: "@kanji font-family: '/fonts/NotoSansJP-Regular.otf'\n@hiragana font-family: '/fonts/HiraginoMincho.ttc'",
  );
  final col3 = _buildColumnData(
    layerName: 'Hero Copy',
    text: '表現とかな Aa 24',
    baseFile: '/fonts/Inter.ttf',
    selectedFamily: 'Noto Sans JP',
    textStyles: "@kanji font-family: '/fonts/NotoSansJP-Regular.otf'\n@hiragana font-family: '/fonts/HiraginoMincho.ttc'\n@latin font-family: '/fonts/Menlo.ttc'",
  );
  addTearDown(() {
    col1.ws.dispose();
    col1.ctrl.dispose();
    col1.reads.dispose();
    col2.ws.dispose();
    col2.ctrl.dispose();
    col2.reads.dispose();
    col3.ws.dispose();
    col3.ctrl.dispose();
    col3.reads.dispose();
  });

  const k1 = ValueKey('col-1');
  const k2 = ValueKey('col-2');
  const k3 = ValueKey('col-3');

  tester.view.physicalSize = const Size(1090, 680);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Overlay(
        initialEntries: [
          OverlayEntry(
            builder: (_) => ColoredBox(
              color: WindowTokens.ground,
              child: Padding(
                padding: EdgeInsets.all(Shape.s(14)),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _paneFrame(
                      caption: '320px · Collapsed + Native Specimens',
                      width: 320,
                      ws: col1.ws,
                      ctrl: col1.ctrl,
                      mem: col1.mem,
                      shelfKey: k1,
                    ),
                    SizedBox(width: Shape.s(14)),
                    _paneFrame(
                      caption: '320px · Composite Expanded (Kanji/Kana)',
                      width: 320,
                      ws: col2.ws,
                      ctrl: col2.ctrl,
                      mem: col2.mem,
                      shelfKey: k2,
                    ),
                    SizedBox(width: Shape.s(14)),
                    _paneFrame(
                      caption: '372px · Composite + Related Fonts',
                      width: 372,
                      ws: col3.ws,
                      ctrl: col3.ctrl,
                      mem: col3.mem,
                      shelfKey: k3,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
  await tester.pump();

  // Expand Related fonts in Col 3 and pick hiragana slot in Col 2 (to showcase active slot + quiet hint).
  await tester.tap(
    find.descendant(
      of: find.byKey(k3),
      matching: find.byKey(const ValueKey('ws-fonts-similar-toggle')),
    ),
  );
  await tester.pump();

  // Let root-zone async font-file settlement timers finish so rows render at full contrast deterministically.
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 100)),
  );
  await tester.pump(const Duration(milliseconds: 200));

  await expectLater(
    find.byType(ColoredBox).first,
    matchesGoldenFile(goldenFile),
  );
}

void main() {
  if (skipUnlessEveryTest()) return;

  late Directory presetTempDir;

  setUpAll(_registerGoldenFonts);

  setUp(() {
    presetTempDir = Directory.systemTemp.createTempSync('motolii_golden_');
    compositePresetsAt(File('${presetTempDir.path}/composite_presets.json'));
    // Seed one user-saved custom preset matching Col 3 so the golden showcases both custom and built-in presets.
    compositePresetsKeep([
      (
        id: 'user:mv-telop',
        name: 'MV テロップ',
        base: '/fonts/Inter.ttf',
        classes: const {
          'kanji': '/fonts/NotoSansJP-Regular.otf',
          'hiragana': '/fonts/HiraginoMincho.ttc',
          'latin': '/fonts/Menlo.ttc',
        },
      ),
    ]);
  });

  tearDown(() {
    if (presetTempDir.existsSync()) presetTempDir.deleteSync(recursive: true);
    textClassPicked.value = null;
    wordsPicked.value = null;
    GuideTranslator.targetLocaleOverride = null;
    Grey.shade.value = Shade.dark;
  });

  testWidgets('Fonts shelf contact sheet — Dark (320px & 372px)', (
    tester,
  ) async {
    await _pumpContactSheet(
      tester,
      shade: Shade.dark,
      goldenFile: 'goldens/fonts_shelf_dark.png',
    );
  });

  testWidgets('Fonts shelf contact sheet — Light (320px & 372px)', (
    tester,
  ) async {
    await _pumpContactSheet(
      tester,
      shade: Shade.light,
      goldenFile: 'goldens/fonts_shelf_light.png',
    );
  });

  testWidgets('Fonts shelf active composite slot — Dark (320px & 372px)', (
    tester,
  ) async {
    Grey.shade.value = Shade.dark;
    textClassPicked.value = 'hiragana';
    wordsPicked.value = null;
    GuideTranslator.targetLocaleOverride = 'ja';

    final left = _buildColumnData(
      layerName: 'Title',
      text: 'Text',
      baseFile: '/fonts/Inter.ttf',
      selectedFamily: 'Hiragino Mincho',
      textStyles: "@kanji font-family: '/fonts/NotoSansJP-Regular.otf'\n@hiragana font-family: '/fonts/HiraginoMincho.ttc'",
    );
    final right = _buildColumnData(
      layerName: 'Hero Copy',
      text: '表現とかな Aa 24',
      baseFile: '/fonts/Inter.ttf',
      selectedFamily: 'Noto Sans JP',
      textStyles: "@kanji font-family: '/fonts/NotoSansJP-Regular.otf'\n@hiragana font-family: '/fonts/HiraginoMincho.ttc'\n@latin font-family: '/fonts/Menlo.ttc'",
    );
    addTearDown(() {
      left.ws.dispose();
      left.ctrl.dispose();
      left.reads.dispose();
      right.ws.dispose();
      right.ctrl.dispose();
      right.reads.dispose();
    });

    const kL = ValueKey('slot-left');
    const kR = ValueKey('slot-right');

    tester.view.physicalSize = const Size(740, 680);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(
          initialEntries: [
            OverlayEntry(
              builder: (_) => ColoredBox(
                color: WindowTokens.ground,
                child: Padding(
                  padding: EdgeInsets.all(Shape.s(14)),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _paneFrame(
                        caption: '320px · Active かな Slot + Missing-Char Hint',
                        width: 320,
                        ws: left.ws,
                        ctrl: left.ctrl,
                        mem: left.mem,
                        shelfKey: kL,
                      ),
                      SizedBox(width: Shape.s(14)),
                      _paneFrame(
                        caption:
                            '372px · Active かな Slot + Mixed Text & Similar',
                        width: 372,
                        ws: right.ws,
                        ctrl: right.ctrl,
                        mem: right.mem,
                        shelfKey: kR,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pump();
    await tester.tap(
      find.descendant(
        of: find.byKey(kR),
        matching: find.byKey(const ValueKey('ws-fonts-similar-toggle')),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 200));

    await expectLater(
      find.byType(ColoredBox).first,
      matchesGoldenFile('goldens/fonts_shelf_slot_active_dark.png'),
    );
  });
}
