// Golden: LeftDock shelf continuity contact sheets (Dark & Light):
//   Col 1 (310px): ColorsShelf Fill <-> Stroke toggle on Text (Stroke active + quiet width=0 hint + Bento preserved)
//   Col 2 (310px): LooksShelf with real Look preview thumbnail in tiles and footer (no generic files badge)
//   Col 3 (310px): Fonts ShelfPane with header zoom slider at Small (50px)
//   Col 4 (310px): Fonts ShelfPane with header zoom slider at Large (180px)
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/shelves_continuity_golden_test.dart
import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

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
    show compositePresetsAt;
import 'package:motolii/storage/media/guide_translator.dart'
    show GuideTranslator;
import 'package:motolii/storage/project/saved_colors_file.dart' show colorsAt;
import 'package:motolii/widgets/gestures/text_gestures.dart'
    show textClassPicked, wordsPicked;
import 'package:motolii/workspace/dock/colors/color_bento.dart';
import 'package:motolii/workspace/dock/colors/color_palette.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/dock/colors/colors_shelf.dart';
import 'package:motolii/storage/shelf/shelf_tags.dart';
import 'package:motolii/workspace/dock/dock_controllers.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/dock/looks/look_commands.dart';
import 'package:motolii/workspace/dock/looks/looks_shelf.dart';
import 'package:motolii/workspace/dock/shelf_pane.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/dock/common/tile_moving.dart';
import 'package:motolii/workspace/state/extensions/tiles/effect_tiles.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

import '../main_tests_only.dart';

import 'package:motolii/storage/media/picture_files.dart' show imageFile;

class _GoldenBindings implements c.MotoliiBindings {
  int _ticket = 0;
  String presetsRaw = '';
  static final _emptyUtf8 = ''.toNativeUtf8();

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
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_kind_of(Pointer<Utf8> file) => _emptyUtf8;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_effects(Pointer<c.Motolii> m) => _emptyUtf8;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_presets(Pointer<c.Motolii> m) =>
      presetsRaw.toNativeUtf8();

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
  final folders = <String, List<(String, String)>>{};
  @override
  final shelfItems = <String, ShelfItem>{};
  @override
  final shelfListings = <String, List<ShelfItem>>{};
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
    String name = 'Hero Title',
    String text = 'Motion',
    String fill = 'f26d4b',
    String stroke = '',
    double strokeW = 0,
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
          'word': {'background': '141414'},
          'value': {'frame_rate': 60, 'bpm': 0},
        },
        '1': {
          'word': {
            'kind': 'text',
            'name': name,
            'text': text,
            'file': '/fonts/Inter.ttf',
            'fill': fill,
            'stroke': stroke,
            'label': 'none',
          },
          'value': {
            'start': 0.0,
            'duration': -1.0,
            'visible': 1.0,
            'lock': 0.0,
            'parent': 0.0,
            'stroke_width': strokeW,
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

const _goldenFonts = <FontFile>[
  FontFile('Inter', path: '/fonts/Inter.ttf'),
  FontFile(
    'Noto Sans JP',
    path: '/fonts/NotoSansJP-Regular.otf',
    script: 'Japanese',
    sample: '加盟国は、国際連合と協力して',
  ),
  FontFile('Avenir Next', path: '/fonts/AvenirNext.ttc'),
  FontFile('Baskerville', path: '/fonts/Baskerville.ttc'),
  FontFile('Helvetica Neue', path: '/fonts/HelveticaNeue.ttc'),
  FontFile('Menlo', path: '/fonts/Menlo.ttc'),
];

const _goldenTags = <String, Set<String>>{
  '/fonts/Inter.ttf': {'sans'},
  '/fonts/NotoSansJP-Regular.otf': {'japanese', 'sans'},
  '/fonts/AvenirNext.ttc': {'sans'},
  '/fonts/Baskerville.ttc': {'serif'},
  '/fonts/HelveticaNeue.ttc': {'sans', 'bold'},
  '/fonts/Menlo.ttc': {'mono'},
};

Future<void> _registerGoldenFonts() async {
  final inter = await rootBundle.load('fonts/Inter-Regular.ttf');
  final jp = await rootBundle.load('fonts/NotoSansJP-Regular.otf');
  for (final family in const [
    'Inter',
    'Avenir Next',
    'Baskerville',
    'Helvetica Neue',
    'Menlo',
  ]) {
    await (FontLoader(family)..addFont(Future.value(inter))).load();
  }
  await (FontLoader('Noto Sans JP')..addFont(Future.value(jp))).load();
}

/// Renders a deterministic 16:9 gradient preview PNG so LooksShelf shows real Look thumbnails.
Future<void> _writeLookThumbPng(
  File file,
  Color topLeft,
  Color bottomRight,
  Color orb,
) async {
  final rec = ui.PictureRecorder();
  final canvas = ui.Canvas(rec, const ui.Rect.fromLTWH(0, 0, 160, 90));
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, 160, 90),
    ui.Paint()
      ..shader = ui.Gradient.linear(
        const ui.Offset(0, 0),
        const ui.Offset(160, 90),
        [topLeft, bottomRight],
      ),
  );
  canvas.drawCircle(
    const ui.Offset(106, 42),
    24,
    ui.Paint()..color = orb.withValues(alpha: 0.85),
  );
  canvas.drawRRect(
    ui.RRect.fromRectAndRadius(
      const ui.Rect.fromLTWH(20, 56, 68, 12),
      const ui.Radius.circular(4),
    ),
    ui.Paint()..color = const Color(0xCCFFFFFF),
  );
  final pic = rec.endRecording();
  final img = await pic.toImage(160, 90);
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  pic.dispose();
  file.writeAsBytesSync(bytes!.buffer.asUint8List());
}

Future<void> _warmProvider(ImageProvider provider) {
  final done = Completer<void>();
  final stream = provider.resolve(ImageConfiguration.empty);
  late final ImageStreamListener listener;
  listener = ImageStreamListener(
    (_, _) {
      stream.removeListener(listener);
      if (!done.isCompleted) done.complete();
    },
    onError: (_, _) {
      stream.removeListener(listener);
      if (!done.isCompleted) done.complete();
    },
  );
  stream.addListener(listener);
  return done.future;
}

/// Deterministic FNV-1a Bento packing so golden PNGs never drift across Dart VM string-hash salts.
void _seedDeterministicBento(
  ColorsController colors,
  WorkspaceController ws, {
  required int cols,
}) {
  colors.saved.read();
  final usedCount = <Color, int>{};
  for (final col in usedColors(ws).values) {
    usedCount[col] = (usedCount[col] ?? 0) + 1;
  }
  final used = usedCount.keys.toList();
  final usedTotal = usedCount.values.fold(0, (a, b) => a + b);
  final boxes = <BentoBox>[
    for (final (i, col) in used.indexed)
      BentoBox(
        'used',
        i,
        usedTotal > 0 ? usedCount[col]! * used.length / usedTotal : 1,
        colour: col,
      ),
    for (final p in colors.saved.allPalettes)
      if (!p.saved)
        for (final (i, col) in p.colors.indexed)
          BentoBox(
            p.id,
            i,
            (p.shares?[i] ?? 1 / p.colors.length) * p.colors.length,
            colour: col,
          ),
    for (final (i, g) in colors.saved.allGradients.indexed)
      if (!g.saved) BentoBox('grads', i, 1, grad: g),
  ];
  final key =
      '$cols/${colors.dice}/${[for (final b in boxes) '${b.group}.${b.i}.${b.weight.toStringAsFixed(2)}'].join(',')}';
  final taken = <int, Set<int>>{};
  final laid = <(int, int, int, int)>[];
  bool free(int x, int y, int w, int h) {
    if (x + w > cols) return false;
    for (var j = y; j < y + h; j++) {
      for (var i = x; i < x + w; i++) {
        if (taken[j]?.contains(i) ?? false) return false;
      }
    }
    return true;
  }

  for (final b in boxes) {
    var h = 2166136261;
    for (final code in '${b.group}:${b.i}'.codeUnits) {
      h = ((h ^ code) * 16777619) & 0x7fffffff;
    }
    final r = math.Random(h);
    final shapes = b.grad != null
        ? const [(2, 1), (3, 1), (2, 2)]
        : b.weight >= 1.6
        ? const [(2, 2), (3, 2), (2, 3), (3, 3)]
        : b.weight >= .9
        ? const [(2, 1), (1, 2), (2, 2), (1, 1)]
        : const [(1, 1), (1, 1), (1, 2), (2, 1)];
    final (w0, hh) = shapes[r.nextInt(shapes.length)];
    final w = math.min(w0, cols);
    for (var y = 0; ; y++) {
      final x = [
        for (var x = 0; x < cols; x++)
          if (free(x, y, w, hh)) x,
      ].firstOrNull;
      if (x == null) continue;
      for (var j = y; j < y + hh; j++) {
        taken.putIfAbsent(j, () => {}).addAll([
          for (var i = x; i < x + w; i++) i,
        ]);
      }
      laid.add((x, y, w, hh));
      break;
    }
  }
  colors.laidChunks[key] = laid;
}

Future<void> _pumpContinuitySheet(
  WidgetTester tester, {
  required Shade shade,
  required Directory tempDir,
  required String goldenFile,
}) async {
  Grey.shade.value = shade;
  GuideTranslator.targetLocaleOverride = 'en';
  textClassPicked.value = null;
  wordsPicked.value = null;

  // 1. ColorsShelf (Text layer with Fill | Stroke toggle switched to Stroke + Bento)
  final engColors = _GoldenEngine(_GoldenBindings())..seedText();
  final wsColors = WorkspaceController()
    ..project.join(engColors)
    ..select(1);
  wsColors.aim = 'stroke';
  final colorsCtrl = ColorsController();
  for (final cols in const [4, 5, 6]) {
    _seedDeterministicBento(colorsCtrl, wsColors, cols: cols);
  }
  final memColors = ShelfMemory();

  // 2. LooksShelf (real generated PNG previews + monogram Look + real footer preview)
  final looksDir = Directory('${tempDir.path}/looks')
    ..createSync(recursive: true);
  final look1 = File('${looksDir.path}/Sunset Bloom.motolii')
    ..writeAsStringSync('look1');
  final look1Png = File('${looksDir.path}/Sunset Bloom.png');
  final look2 = File('${looksDir.path}/Cyber Teal.motolii')
    ..writeAsStringSync('look2');
  final look2Png = File('${looksDir.path}/Cyber Teal.png');
  final look3 = File('${looksDir.path}/Clean Editorial.motolii')
    ..writeAsStringSync('look3');
  await tester.runAsync(() async {
    await _writeLookThumbPng(
      look1Png,
      const Color(0xFF2B1B3F),
      const Color(0xFFE06D53),
      const Color(0xFFFAD689),
    );
    await _writeLookThumbPng(
      look2Png,
      const Color(0xFF0E232E),
      const Color(0xFF1F7A8C),
      const Color(0xFF8FE3FF),
    );
    await _warmProvider(
      imageFile(look1Png.path, cacheWidth: EffectTiles.readWide),
    );
    await _warmProvider(
      imageFile(look2Png.path, cacheWidth: EffectTiles.readWide),
    );
  });

  final spyLooks = _GoldenBindings()
    ..presetsRaw = [
      'Sunset Bloom\t${look1.path}\tLook\t${look1Png.path}',
      'Cyber Teal\t${look2.path}\tLook\t${look2Png.path}',
      'Clean Editorial\t${look3.path}\tLook\t',
    ].join('\n');
  final engLooks = _GoldenEngine(spyLooks)..seedText();
  final wsLooks = WorkspaceController()
    ..project.join(engLooks)
    ..select(1);
  final memLooks = ShelfMemory()..sel['Looks'] = look1.path;

  // 3 & 4. Fonts ShelfPane (Small 50px vs Large 180px zoom comparison)
  ({WorkspaceController ws, FontsController ctrl, ValueNotifier<int> reads})
  makeFontsPane(double tileSize) {
    final eng = _GoldenEngine(_GoldenBindings())..seedText();
    final ws = WorkspaceController()
      ..project.join(eng)
      ..select(1);
    final reads = ValueNotifier<int>(0);
    final ctrl = FontsController(reads, ShelfTags())
      ..seedForTest(_goldenFonts, tags: _goldenTags);
    final mem = ShelfMemory()
      ..sel['Fonts'] = 'Noto Sans JP'
      ..fxTileSize = tileSize;
    ws.view['dock.Fonts'] = mem;
    DockControllers.seedForTest(ws, reads: reads, fonts: ctrl);
    return (ws: ws, ctrl: ctrl, reads: reads);
  }

  final fontsSmall = makeFontsPane(50);
  final fontsLarge = makeFontsPane(180);

  addTearDown(() {
    wsColors.dispose();
    colorsCtrl.dispose();
    wsLooks.dispose();
    fontsSmall.ws.dispose();
    fontsLarge.ws.dispose();
  });

  Widget frame(String caption, Widget child) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      Padding(
        padding: EdgeInsets.only(bottom: Shape.s(6)),
        child: Text(caption, style: TextStyles.micro(Grey.g63)),
      ),
      Container(
        width: 310,
        height: 620,
        decoration: BoxDecoration(
          color: WindowTokens.body,
          border: Border.all(color: WindowTokens.line),
        ),
        child: child,
      ),
    ],
  );

  tester.view.physicalSize = const Size(1310, 676);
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
                    frame(
                      'Colors · Fill | Stroke (Stroke + Bento)',
                      StatefulBuilder(
                        builder: (_, setState) {
                          final c = ShelfContext(
                            'Colors',
                            memColors,
                            '',
                            wsColors,
                            (fn) => setState(fn),
                            () {},
                          );
                          return WorkspaceScope(
                            ws: wsColors,
                            child: ColorsShelf(c, colorsCtrl),
                          );
                        },
                      ),
                    ),
                    SizedBox(width: Shape.s(14)),
                    frame(
                      'Looks · Real Preview in Tiles & Footer',
                      StatefulBuilder(
                        builder: (_, setState) {
                          final c = ShelfContext(
                            'Looks',
                            memLooks,
                            '',
                            wsLooks,
                            (fn) => setState(fn),
                            () {},
                          );
                          return WorkspaceScope(
                            ws: wsLooks,
                            child: LooksShelf(c),
                          );
                        },
                      ),
                    ),
                    SizedBox(width: Shape.s(14)),
                    frame(
                      'Fonts · Zoom Small (50px)',
                      WorkspaceScope(
                        ws: fontsSmall.ws,
                        child: const ShelfPane('Fonts', 'Search fonts'),
                      ),
                    ),
                    SizedBox(width: Shape.s(14)),
                    frame(
                      'Fonts · Zoom Large (180px)',
                      WorkspaceScope(
                        ws: fontsLarge.ws,
                        child: const ShelfPane('Fonts', 'Search fonts'),
                      ),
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
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 80)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 220));

  await expectLater(
    find.byType(ColoredBox).first,
    matchesGoldenFile(goldenFile),
  );
}

void main() {
  skipUnlessEveryTest();

  late Directory tempDir;

  setUpAll(_registerGoldenFonts);

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('motolii_cont_golden_');
    colorsAt('${tempDir.path}/colors.json');
    compositePresetsAt(File('${tempDir.path}/composite_presets.json'));
    looksOwnFolderOverride = tempDir.path;
  });

  tearDown(() {
    TileMoving.invalidate();
    PaintingBinding.instance.imageCache.clear();
    looksOwnFolderOverride = null;
    textClassPicked.value = null;
    wordsPicked.value = null;
    GuideTranslator.targetLocaleOverride = null;
    Grey.shade.value = Shade.dark;
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  testWidgets('Shelves continuity contact sheet — Dark', (tester) async {
    await _pumpContinuitySheet(
      tester,
      shade: Shade.dark,
      tempDir: tempDir,
      goldenFile: 'goldens/shelves_continuity_dark.png',
    );
  });

  testWidgets('Shelves continuity contact sheet — Light', (tester) async {
    await _pumpContinuitySheet(
      tester,
      shade: Shade.light,
      tempDir: tempDir,
      goldenFile: 'goldens/shelves_continuity_light.png',
    );
  });
}
