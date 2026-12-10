// Tests Colors Bento single-selection (same-color tiles + gradients), Photo palette unique IDs,
// Saved filter inclusion of saved palettes, and quiet fallback hint when selecting a Video layer.
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' show StringUtf8Pointer, Utf8, using;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_bindings.dart' as c;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/storage/project/saved_colors_file.dart' show colorsAt;
import 'package:motolii/workspace/dock/colors/color_bento.dart';
import 'package:motolii/workspace/dock/colors/color_commands.dart';
import 'package:motolii/workspace/dock/colors/color_palette.dart';
import 'package:motolii/workspace/dock/colors/color_saved_bar.dart';
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/dock/colors/colors_shelf.dart';
import 'package:motolii/workspace/dock/colors/photo_palette.dart';
import 'package:motolii/workspace/dock/colors/saved_colors.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

class _TestBindings implements c.MotoliiBindings {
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

  static final _emptyUtf8 = ''.toNativeUtf8();

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_kind_of(Pointer<Utf8> file) => _emptyUtf8;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _TestEngine implements Motolii {
  _TestEngine(this.spy);
  final _TestBindings spy;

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

BoxBorder? _boxBorderOf(WidgetTester tester, Key key) {
  final box = find.descendant(
    of: find.byKey(key),
    matching: find.byType(Container),
  );
  final container = tester.widget<Container>(box.first);
  return (container.decoration as BoxDecoration?)?.border;
}

void main() {
  setUp(() {
    final dir = Directory.systemTemp.createTempSync('motolii_colors_test_');
    colorsAt('${dir.path}/colors.json');
    addTearDown(() {
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
    });
  });

  test('nextPaletteId never collides across delete and re-add cycles', () {
    final saved = SavedColors();
    final id1 = nextPaletteId(saved, stamp: 1000);
    saved.palettes.add(
      ColorPalette(id1, 'A', const [Color(0xFFFF0000)], saved: true),
    );

    final id2 = nextPaletteId(saved, stamp: 1000);
    expect(id2, isNot(equals(id1)));
    saved.palettes.add(
      ColorPalette(id2, 'B', const [Color(0xFF00FF00)], saved: true),
    );

    // Delete first palette, then add again with same stamp -> must not collide with remaining id2.
    saved.palettes.removeAt(0);
    final id3 = nextPaletteId(saved, stamp: 1000);
    expect(id3, isNot(equals(id2)));
  });

  testWidgets(
    'Bento moves active ring between same-color boxes and single-selects gradients',
    (tester) async {
      final ws = WorkspaceController();
      final colors = ColorsController();
      addTearDown(ws.dispose);
      addTearDown(colors.dispose);
      final mem = ShelfMemory();
      final ctx = ShelfContext('Colors', mem, '', ws, (fn) => fn(), () {});
      final commands = ColorCommands(ctx, colors);

      const sameRed = Color(0xFFFF3366);
      const gradA = ShelfGradient('Sunset A', [
        Color(0xFFFF0000),
        Color(0xFF0000FF),
      ], blend: 'oklab');
      const gradB = ShelfGradient(
        'Sunset B',
        [Color(0xFFFF0000), Color(0xFF0000FF)],
        at: [0.0, 1.0],
        blend: 'oklab',
      );
      final boxes = const [
        BentoBox('palA', 0, 1, colour: sameRed),
        BentoBox('palB', 0, 1, colour: sameRed),
        BentoBox('grads', 0, 1, grad: gradA),
        BentoBox('grads', 1, 1, grad: gradB),
      ];

      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 320,
            height: 240,
            child: BentoScrollView(
              controller: scroll,
              grid: true,
              boxes: boxes,
              c: ctx,
              colors: colors,
              commands: commands,
            ),
          ),
        ),
      );

      const kBoxA = ValueKey('colour-box-palA-0');
      const kBoxB = ValueKey('colour-box-palB-0');
      const kGrad0 = ValueKey('colour-grad-0');
      const kGrad1 = ValueKey('colour-grad-1');

      // Tap swatch A -> only A gets the active 2px Grey.g95 border.
      await tester.tap(find.byKey(kBoxA));
      await tester.pump();
      expect(
        _boxBorderOf(tester, kBoxA),
        Border.all(color: Grey.g95, width: 2),
      );
      expect(_boxBorderOf(tester, kBoxB), isNull);

      // Tap swatch B (IDENTICAL color!) -> ring moves immediately from A to B.
      await tester.tap(find.byKey(kBoxB));
      await tester.pump();
      expect(_boxBorderOf(tester, kBoxA), isNull);
      expect(
        _boxBorderOf(tester, kBoxB),
        Border.all(color: Grey.g95, width: 2),
      );

      // Tap gradient 0 -> only grad-0 is active (even though grad-1 has identical stops!).
      await tester.tap(find.byKey(kGrad0));
      await tester.pump();
      expect(_boxBorderOf(tester, kBoxB), isNull);
      expect(
        _boxBorderOf(tester, kGrad0),
        Border.all(color: Grey.g95, width: 2),
      );
      expect(_boxBorderOf(tester, kGrad1), isNull);

      // Tap gradient 1 -> ring moves from grad-0 to grad-1.
      await tester.tap(find.byKey(kGrad1));
      await tester.pump();
      expect(_boxBorderOf(tester, kGrad0), isNull);
      expect(
        _boxBorderOf(tester, kGrad1),
        Border.all(color: Grey.g95, width: 2),
      );

      // Clearing pickedBox (as wheel drag does) removes the active border.
      colors.pickedBox.value = null;
      await tester.pump();
      expect(_boxBorderOf(tester, kGrad1), isNull);
    },
  );

  testWidgets(
    'ColorsShelf shows Saved palettes in Saved filter, quiet fallback hint on Video, and clears stale errors on switch',
    (tester) async {
      final engine = _TestEngine(_TestBindings())
        ..seedLayers({
          1: (kind: 'video', name: 'Hero Clip', fill: ''),
          2: (kind: 'text', name: 'Headline', fill: 'ff6600'),
        });
      final ws = WorkspaceController()
        ..project.join(engine)
        ..select(1);
      final colors = ColorsController();
      colors.saved.palettes.add(
        const ColorPalette('mine_test_1', 'Sunset Photo', [
          Color(0xFFE63946),
          Color(0xFFF1FAEE),
          Color(0xFF457B9D),
        ], saved: true),
      );
      addTearDown(ws.dispose);
      addTearDown(colors.dispose);

      final mem = ShelfMemory()..trouble['fill'] = 'stale engine error';

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Overlay(
            initialEntries: [
              OverlayEntry(
                builder: (_) => SizedBox(
                  width: 320,
                  height: 640,
                  child: StatefulBuilder(
                    builder: (context, setState) {
                      final ctx = ShelfContext(
                        'Colors',
                        mem,
                        '',
                        ws,
                        (fn) => setState(fn),
                        () {},
                      );
                      return WorkspaceScope(
                        ws: ws,
                        child: ColorsShelf(ctx, colors),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      await tester.pump();

      // Selecting Video clears stale trouble['fill'] and shows quiet fallback hint.
      expect(mem.trouble['fill'], isNull);
      expect(
        find.byKey(const ValueKey('colour-fallback-hint')),
        findsOneWidget,
      );
      expect(
        find.text('Hero Clip has no fill — editing new layers'),
        findsOneWidget,
      );

      // Saved filter chip exists and displays the saved photo palette without duplicate keys.
      expect(find.text('Saved'), findsOneWidget);
      await tester.tap(find.text('Saved'));
      await tester.pump();
      expect(
        find.byKey(const ValueKey('colour-box-mine_test_1-0')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('colour-box-mine_test_1-1')),
        findsOneWidget,
      );

      // Switch to Text layer -> fallback hint disappears, and stale error is cleared.
      mem.trouble['fill'] = 'another error';
      ws.select(2);
      await tester.pump();
      expect(mem.trouble['fill'], isNull);
      expect(find.byKey(const ValueKey('colour-fallback-hint')), findsNothing);
      expect(find.text('Fill of Headline'), findsOneWidget);
    },
  );

  testWidgets(
    'ColorSavedBar Photo button always opens picker ignoring stale Media selection',
    (tester) async {
      final ws = WorkspaceController();
      // Simulate a stale Media shelf image selection.
      ws.view['dock.Media'] = ShelfMemory()
        ..sel['Media'] = '/tmp/stale_media_photo.png';
      final colors = ColorsController();
      addTearDown(ws.dispose);
      addTearDown(colors.dispose);
      final ctx = ShelfContext(
        'Colors',
        ShelfMemory(),
        '',
        ws,
        (fn) => fn(),
        () {},
      );
      final commands = ColorCommands(ctx, colors);

      var pickerOpened = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 320,
            child: ColorSavedBar(
              c: ctx,
              colors: colors,
              commands: commands,
              used: const [],
              pickPhoto: () async {
                pickerOpened++;
                return null;
              },
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('colour-photo')));
      await tester.pump();
      expect(pickerOpened, 1);
    },
  );
}
