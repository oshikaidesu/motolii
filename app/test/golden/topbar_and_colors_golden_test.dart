// Golden: TopBar (+ button separation, Settings gear at 1x & 3x, Dark/Light) and
// Colors shelf (Video fallback quiet hint, Bento single selection, Saved palettes filter).
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/topbar_and_colors_golden_test.dart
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
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/project/saved_colors_file.dart' show colorsAt;
import 'package:motolii/widgets/painting/app_glyphs.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/workspace/dock/colors/color_palette.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/dock/colors/colors_shelf.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';
import 'package:motolii/workspace/top_bar/top_bar.dart';

import '../main_tests_only.dart';

class _GoldenBindings implements c.MotoliiBindings {
  int _ticket = 0;
  void Function(int layer, String name, String word)? onSay;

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
    final cName = call == nullptr ? '' : call.toDartString();
    if (cName == 'say') {
      onSay?.call(
        layer,
        name == nullptr ? '' : name.toDartString(),
        word == nullptr ? '' : word.toDartString(),
      );
    }
    return ++_ticket;
  }

  @override
  // ignore: non_constant_identifier_names
  int motolii_answer(Pointer<c.Motolii> m, int ticket) => 1;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_answer_why(Pointer<c.Motolii> m) => nullptr;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_error(Pointer<c.Motolii> m) => nullptr;

  static final _emptyUtf8 = ''.toNativeUtf8();

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_kind_of(Pointer<Utf8> file) => _emptyUtf8;

  @override
  // ignore: non_constant_identifier_names
  int motolii_keying(Pointer<c.Motolii> m, int on) => 0;

  @override
  // ignore: non_constant_identifier_names
  double motolii_seconds(Pointer<c.Motolii> m) => 8.0;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _GoldenEngine implements Motolii {
  _GoldenEngine(this.spy) {
    spy.onSay = (layer, name, word) {
      final snap = layerSnapshots[layer];
      if (snap != null) {
        final words = snap['word'] as Map<String, dynamic>?;
        if (words != null) words[name] = word;
      }
    };
  }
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

  void seedLayers(Map<int, ({String kind, String name, String fill})> items) {
    put({
      'document': {
        'layers': items.keys.toList(),
        'seconds': 8.0,
        'size': [1920, 1080],
        'wide': 1920,
        'high': 1080,
        'work': [0.0, 8.0],
        'marks': '',
        'guides': '',
        'settings': '',
      },
      'layer': {
        '0': {
          'word': {'background': '111111'},
          'value': {'frame_rate': 60, 'bpm': 0},
        },
        for (final e in items.entries)
          '${e.key}': {
            'word': {
              'kind': e.value.kind,
              'name': e.value.name,
              'fill': e.value.fill,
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

Widget _glyphSpecimen(String caption, AppGlyphs g) => Column(
  mainAxisSize: MainAxisSize.min,
  children: [
    Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        for (final sz in const [11.0, 14.0, 28.0]) ...[
          Container(
            padding: const EdgeInsets.all(6),
            margin: const EdgeInsets.only(right: 6),
            decoration: BoxDecoration(
              color: WindowTokens.well,
              borderRadius: Shape.round(4),
              border: Border.all(color: WindowTokens.hairline),
            ),
            child: Glyph(g, size: sz, color: Grey.g91),
          ),
        ],
      ],
    ),
    SizedBox(height: Shape.s(4)),
    Text(caption, style: TextStyles.micro(Grey.g63)),
  ],
);

void main() {
  if (skipUnlessEveryTest()) return;

  setUp(() {
    final dir = Directory.systemTemp.createTempSync('motolii_golden_colors_');
    colorsAt('${dir.path}/colors.json');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
  });

  tearDown(() => Grey.shade.value = Shade.dark);

  testWidgets(
    'TopBar (+ separation & gear glyph) — Dark & Light contact sheet',
    (tester) async {
      final engine = _GoldenEngine(_GoldenBindings())
        ..seedLayers({1: (kind: 'text', name: 'Hero Title', fill: 'f5f5f5')});
      final ws = WorkspaceController()
        ..document = 'BrandReel.motolii'
        ..project.join(engine)
        ..select(1);
      addTearDown(ws.dispose);

      tester.view.physicalSize = const Size(1240, 320);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      Widget section(String label, {required bool open}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(4)),
            child: Text(label, style: TextStyles.micro(Grey.g63)),
          ),
          Container(
            height: WindowTokens.topBar,
            decoration: BoxDecoration(
              border: Border.all(color: WindowTokens.line),
            ),
            child: TopBar(settingsOpen: open),
          ),
        ],
      );

      Grey.shade.value = Shade.dark;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (_) => WorkspaceScope(
                  ws: ws,
                  child: ColoredBox(
                    color: WindowTokens.ground,
                    child: Padding(
                      padding: EdgeInsets.all(Shape.s(14)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          section('TopBar · Dark · Default', open: false),
                          SizedBox(height: Shape.s(12)),
                          section(
                            'TopBar · Dark · Settings Open (lit)',
                            open: true,
                          ),
                          SizedBox(height: Shape.s(16)),
                          Row(
                            children: [
                              _glyphSpecimen(
                                'Gear (11 / 14 / 28px)',
                                AppGlyphs.gear,
                              ),
                              SizedBox(width: Shape.s(20)),
                              _glyphSpecimen(
                                'Sun/Light (contrast check)',
                                AppGlyphs.light,
                              ),
                              SizedBox(width: Shape.s(20)),
                              _glyphSpecimen(
                                'Plus (11 / 14 / 28px)',
                                AppGlyphs.plus,
                              ),
                              SizedBox(width: Shape.s(20)),
                              _glyphSpecimen(
                                'Check (close:false)',
                                AppGlyphs.check,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      await expectLater(
        find.byType(ColoredBox).first,
        matchesGoldenFile('goldens/top_bar_dark_states.png'),
      );

      // Light mode parity check.
      Grey.shade.value = Shade.light;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(
            key: const ValueKey('top-bar-light'),
            initialEntries: [
              OverlayEntry(
                builder: (_) => WorkspaceScope(
                  ws: ws,
                  child: ColoredBox(
                    color: WindowTokens.ground,
                    child: Padding(
                      padding: EdgeInsets.all(Shape.s(14)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          section('TopBar · Light · Default', open: false),
                          SizedBox(height: Shape.s(12)),
                          section(
                            'TopBar · Light · Settings Open (lit)',
                            open: true,
                          ),
                          SizedBox(height: Shape.s(16)),
                          Row(
                            children: [
                              _glyphSpecimen(
                                'Gear (11 / 14 / 28px)',
                                AppGlyphs.gear,
                              ),
                              SizedBox(width: Shape.s(20)),
                              _glyphSpecimen(
                                'Sun/Light (contrast check)',
                                AppGlyphs.light,
                              ),
                              SizedBox(width: Shape.s(20)),
                              _glyphSpecimen(
                                'Plus (11 / 14 / 28px)',
                                AppGlyphs.plus,
                              ),
                              SizedBox(width: Shape.s(20)),
                              _glyphSpecimen(
                                'Check (close:false)',
                                AppGlyphs.check,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      await expectLater(
        find.byType(ColoredBox).first,
        matchesGoldenFile('goldens/top_bar_light_states.png'),
      );
    },
  );

  testWidgets(
    'ColorsShelf — Video fallback hint, Bento single selection, Saved palettes',
    (tester) async {
      Grey.shade.value = Shade.dark;

      final engVideo = _GoldenEngine(_GoldenBindings())
        ..seedLayers({1: (kind: 'video', name: 'Intro Clip.mp4', fill: '')});
      final wsVideo = WorkspaceController()
        ..project.join(engVideo)
        ..select(1);
      final colorsVideo = ColorsController();
      final memVideo = ShelfMemory();

      final engText = _GoldenEngine(_GoldenBindings())
        ..seedLayers({
          1: (kind: 'text', name: 'Hero Title', fill: 'ff6b6b 4ecdc4'),
        });
      final wsText = WorkspaceController()
        ..project.join(engText)
        ..select(1);
      final colorsText = ColorsController();
      final memText = ShelfMemory()..chip['Colors'] = 'Gradients';

      final engSaved = _GoldenEngine(_GoldenBindings())
        ..seedLayers({1: (kind: 'shape', name: 'Backdrop', fill: 'e63946')});
      final wsSaved = WorkspaceController()
        ..project.join(engSaved)
        ..select(1);
      final colorsSaved = ColorsController();
      colorsSaved.saved.colors.add(const Color(0xFF2A9D8F));
      colorsSaved.saved.palettes.add(
        const ColorPalette('mine_golden_1', 'Kyoto Dusk', [
          Color(0xFFE63946),
          Color(0xFFF4A261),
          Color(0xFF2A9D8F),
          Color(0xFF264653),
        ], saved: true),
      );
      colorsSaved.paletteShown.value = colorsSaved.palettePressed =
          'mine_golden_1';
      final memSaved = ShelfMemory()..chip['Colors'] = 'Saved';

      addTearDown(() {
        wsVideo.dispose();
        colorsVideo.dispose();
        wsText.dispose();
        colorsText.dispose();
        wsSaved.dispose();
        colorsSaved.dispose();
      });

      Widget col({
        required String caption,
        required WorkspaceController ws,
        required ColorsController ctrl,
        required ShelfMemory mem,
        required Key key,
      }) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(6)),
            child: Text(caption, style: TextStyles.micro(Grey.g63)),
          ),
          Container(
            width: 320,
            height: 620,
            decoration: BoxDecoration(
              color: WindowTokens.body,
              border: Border.all(color: WindowTokens.line),
            ),
            child: StatefulBuilder(
              builder: (context, setState) {
                final c = ShelfContext(
                  'Colors',
                  mem,
                  '',
                  ws,
                  (fn) => setState(fn),
                  () {},
                );
                return WorkspaceScope(
                  ws: ws,
                  child: ColorsShelf(c, ctrl, key: key),
                );
              },
            ),
          ),
        ],
      );

      const kCol1 = ValueKey('colors-col-1');
      const kCol2 = ValueKey('colors-col-2');
      const kCol3 = ValueKey('colors-col-3');

      tester.view.physicalSize = const Size(1020, 680);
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
                        col(
                          caption:
                              'Video Selected · Quiet Hint + Swatch Picked',
                          ws: wsVideo,
                          ctrl: colorsVideo,
                          mem: memVideo,
                          key: kCol1,
                        ),
                        SizedBox(width: Shape.s(14)),
                        col(
                          caption:
                              'Text Selected · Gradient Tile Single-Picked',
                          ws: wsText,
                          ctrl: colorsText,
                          mem: memText,
                          key: kCol2,
                        ),
                        SizedBox(width: Shape.s(14)),
                        col(
                          caption:
                              'Saved Filter · Saved Photo Palette + Footer',
                          ws: wsSaved,
                          ctrl: colorsSaved,
                          mem: memSaved,
                          key: kCol3,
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

      // Tap first starter swatch in Col 1 to verify active single-selection ring.
      final firstBox = find
          .descendant(
            of: find.byKey(kCol1),
            matching: find.byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key as ValueKey<String>).value.startsWith('colour-box-'),
            ),
          )
          .first;
      await tester.tap(firstBox);

      // Tap first gradient tile in Col 2 to verify gradient single-selection ring.
      final firstGrad = find
          .descendant(
            of: find.byKey(kCol2),
            matching: find.byKey(const ValueKey('colour-grad-0')),
          )
          .first;
      await tester.tap(firstGrad);
      wsText.reread();

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      await expectLater(
        find.byType(ColoredBox).first,
        matchesGoldenFile('goldens/colors_shelf_states.png'),
      );
    },
  );
}
