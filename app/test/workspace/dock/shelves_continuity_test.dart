// Continuity tests for LeftDock shelves:
// - ShelfScrollReveal: bottom tile scrolls clear of newly opened footers and expanded Similar drawers
// - FontDot: 0ms single-tap selection on non-text layers + double-tap apply without 300ms arena delay
// - LooksShelf: user-saved Look Rename & Delete (absent on built-ins) + real LookPreview in footer
// - Fonts zoom: header MiniSlider (hidden on Map) scales specimen font size & tile height
// - ColorsShelf: inline Fill | Stroke segmented toggle on text/shape (absent on solid/video/image),
//   stroke_width==0 quiet hint + auto width 6 on pick, and default Bento layout preserved
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart' show StringUtf8Pointer, Utf8, Utf8Pointer, using;
import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/bridge/motolii.dart';
import 'package:motolii/bridge/motolii_bindings.dart' as c;
import 'package:motolii/bridge/motolii_document.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/storage/fonts/composite_presets_file.dart'
    show compositePresetsAt;
import 'package:motolii/storage/project/saved_colors_file.dart' show colorsAt;
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/gestures/text_gestures.dart'
    show textClassPicked, wordsPicked;
import 'package:motolii/workspace/dock/colors/colors_controller.dart';
import 'package:motolii/workspace/dock/colors/colors_shelf.dart';
import 'package:motolii/workspace/dock/common/shelf_reveal.dart';
import 'package:motolii/storage/shelf/shelf_tags.dart';
import 'package:motolii/workspace/dock/dock_controllers.dart';
import 'package:motolii/workspace/dock/fonts/font_dot.dart';
import 'package:motolii/workspace/dock/fonts/font_file.dart';
import 'package:motolii/workspace/dock/fonts/font_tile.dart';
import 'package:motolii/workspace/dock/fonts/fonts_controller.dart';
import 'package:motolii/workspace/dock/looks/look_commands.dart';
import 'package:motolii/workspace/dock/looks/looks_shelf.dart';
import 'package:motolii/workspace/dock/shelf_pane.dart';
import 'package:motolii/workspace/dock/common/shelf_context.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

typedef _Call = ({
  String call,
  int layer,
  String name,
  String word,
  double number,
});

class _SpyBindings implements c.MotoliiBindings {
  int _ticket = 0;
  final calls = <_Call>[];
  String presetsRaw = '';
  void Function(_Call call)? onLater;

  static final _emptyUtf8 = ''.toNativeUtf8();
  final _allocated = <Pointer<Utf8>>[];

  void dispose() {
    // Kept small per test; test process cleans up native strings at teardown if needed.
  }

  Pointer<Utf8> _utf8(String s) {
    final p = s.toNativeUtf8();
    _allocated.add(p);
    return p;
  }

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
    final entry = (
      call: call == nullptr ? '' : call.toDartString(),
      layer: layer,
      name: name == nullptr ? '' : name.toDartString(),
      word: word == nullptr ? '' : word.toDartString(),
      number: number,
    );
    calls.add(entry);
    onLater?.call(entry);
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

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_kind_of(Pointer<Utf8> file) => _emptyUtf8;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_effects(Pointer<c.Motolii> m) => _emptyUtf8;

  @override
  // ignore: non_constant_identifier_names
  Pointer<Utf8> motolii_presets(Pointer<c.Motolii> m) => _utf8(presetsRaw);

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeEngine implements Motolii {
  _FakeEngine(this.spy) {
    spy.onLater = (entry) {
      if (entry.call == 'say') {
        setWord(entry.layer, entry.name, entry.word);
      } else if (entry.call == 'set') {
        setValue(entry.layer, entry.name, entry.number);
      }
    };
  }

  final _SpyBindings spy;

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

  void seedLayers(
    Map<
      int,
      ({String kind, String name, String fill, String stroke, double strokeW})
    >
    items,
  ) {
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
              'stroke': e.value.stroke,
              'label': 'none',
            },
            'value': {
              'start': 0.0,
              'duration': -1.0,
              'visible': 1.0,
              'lock': 0.0,
              'parent': 0.0,
              'stroke_width': e.value.strokeW,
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

  void setValue(int id, String name, double value) {
    final snap = layerSnapshots[id];
    if (snap == null) return;
    final vals = Map<String, dynamic>.from((snap['value'] as Map?) ?? const {});
    vals[name] = value;
    layerSnapshots[id] = {...snap, 'value': vals};
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

Widget _overlayHost(Widget child, {double width = 320, double height = 600}) =>
    Directionality(
      textDirection: TextDirection.ltr,
      child: Overlay(
        initialEntries: [
          OverlayEntry(
            builder: (_) => Align(
              alignment: Alignment.topLeft,
              child: SizedBox(width: width, height: height, child: child),
            ),
          ),
        ],
      ),
    );

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('motolii_continuity_');
    colorsAt('${tempDir.path}/colors.json');
    compositePresetsAt(File('${tempDir.path}/composite_presets.json'));
    looksOwnFolderOverride = tempDir.path;
    textClassPicked.value = null;
    wordsPicked.value = null;
    Grey.shade.value = Shade.dark;
  });

  tearDown(() {
    looksOwnFolderOverride = null;
    textClassPicked.value = null;
    wordsPicked.value = null;
    Grey.shade.value = Shade.dark;
    if (tempDir.existsSync()) {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    }
  });

  group('ShelfScrollReveal', () {
    testWidgets(
      'scrolls bottom tile clear when footer opens and again when Similar drawer grows',
      (tester) async {
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        int? selected;
        var footerOpen = false;
        var similarOpen = false;
        var revealVersion = 0;

        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 300,
                height: 300,
                child: StatefulBuilder(
                  builder: (context, setState) => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: ListView.builder(
                          controller: scroll,
                          itemCount: 10,
                          itemBuilder: (_, i) => ShelfScrollReveal(
                            selected: selected == i,
                            footerOpen: footerOpen,
                            revealVersion: revealVersion,
                            identity: i,
                            child: GestureDetector(
                              key: ValueKey('tile-$i'),
                              onTap: () => setState(() {
                                selected = i;
                                footerOpen = true;
                              }),
                              child: SizedBox(
                                height: 60,
                                child: Text('Tile $i'),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (footerOpen)
                        GestureDetector(
                          key: const ValueKey('toggle-similar'),
                          onTap: () => setState(() {
                            similarOpen = !similarOpen;
                            if (similarOpen) revealVersion++;
                          }),
                          child: SizedBox(
                            height: similarOpen ? 160 : 80,
                            child: const Text('Footer'),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        // Tile 4 sits at y=[240..300] (exact bottom row of 300px viewport).
        expect(scroll.offset, 0);
        await tester.tap(find.byKey(const ValueKey('tile-4')));
        await tester.pumpAndSettle();

        // Footer (80px) shrank the list to 220px; tile-4 must scroll into view (>= 80px).
        expect(scroll.offset, greaterThanOrEqualTo(79.0));
        final afterFooter = scroll.offset;

        // Expanding Similar adds another 80px to the footer -> tile-4 scrolls further clear!
        await tester.tap(find.byKey(const ValueKey('toggle-similar')));
        await tester.pumpAndSettle();
        expect(scroll.offset, greaterThan(afterFooter + 70.0));
      },
    );
  });

  group('FontDot 0ms single-tap & double-tap', () {
    testWidgets(
      'selects immediately in 1 pump (0ms) on non-text layer and applies on quick double-tap',
      (tester) async {
        final spy = _SpyBindings();
        final engine = _FakeEngine(spy)
          ..seedLayers({
            1: (
              kind: 'shape',
              name: 'Box',
              fill: 'ff0000',
              stroke: '',
              strokeW: 0,
            ),
          });
        final ws = WorkspaceController()
          ..project.join(engine)
          ..select(1);
        final reads = ValueNotifier<int>(0);
        final ctrl = FontsController(reads, ShelfTags());
        addTearDown(() {
          ws.dispose();
          ctrl.dispose();
          reads.dispose();
        });

        const font = FontFile('Avenir Next', path: '/fonts/AvenirNext.ttc');
        final mem = ShelfMemory()..sel['Fonts'] = 'Other';

        await tester.pumpWidget(
          _overlayHost(
            StatefulBuilder(
              builder: (context, setState) {
                final c = ShelfContext(
                  'Fonts',
                  mem,
                  '',
                  ws,
                  (fn) => setState(fn),
                  () {},
                );
                return SizedBox(
                  width: 80,
                  height: 24,
                  child: FontDot(font, c, ctrl),
                );
              },
            ),
          ),
        );

        // Single tap must fire on the very next frame (0ms — no kDoubleTapTimeout wait!).
        await tester.tap(find.byType(FontDot));
        await tester.pump();
        expect(mem.sel['Fonts'], 'Avenir Next');
        expect(spy.calls.where((e) => e.call == 'add'), isEmpty);

        // Quick second tap within kDoubleTapTimeout places a new text layer.
        await tester.tap(find.byType(FontDot));
        await tester.pump();
        expect(spy.calls.where((e) => e.call == 'add'), isNotEmpty);
      },
    );
  });

  group('LooksShelf user Look management & real footer preview', () {
    testWidgets(
      'shows Rename & Delete only for user-saved Looks, mutates files, and uses real LookPreview in footer',
      (tester) async {
        final userLooksDir = Directory('${tempDir.path}/looks')
          ..createSync(recursive: true);
        final builtInDir = Directory('${tempDir.path}/builtin/looks')
          ..createSync(recursive: true);

        final userLook = File('${userLooksDir.path}/Sunset Glow.motolii')
          ..writeAsStringSync('user-look');
        final userPng = File('${userLooksDir.path}/Sunset Glow.png')
          ..writeAsBytesSync(const []);
        final builtInLook = File('${builtInDir.path}/Studio Clean.motolii')
          ..writeAsStringSync('builtin-look');

        final spy = _SpyBindings()
          ..presetsRaw = [
            'Sunset Glow\t${userLook.path}\tLook\t',
            'Studio Clean\t${builtInLook.path}\tLook\t',
          ].join('\n');
        final engine = _FakeEngine(spy)
          ..seedLayers({
            1: (
              kind: 'shape',
              name: 'Card',
              fill: 'ffffff',
              stroke: '',
              strokeW: 0,
            ),
          });
        final ws = WorkspaceController()
          ..project.join(engine)
          ..select(1);
        addTearDown(ws.dispose);

        final mem = ShelfMemory()..sel['Looks'] = userLook.path;

        await tester.pumpWidget(
          _overlayHost(
            StatefulBuilder(
              builder: (context, setState) {
                final c = ShelfContext(
                  'Looks',
                  mem,
                  '',
                  ws,
                  (fn) => setState(fn),
                  () {},
                );
                return WorkspaceScope(ws: ws, child: LooksShelf(c));
              },
            ),
          ),
        );
        await tester.pump();

        // Footer uses real LookPreview, never a hardcoded AppGlyphs.files icon.
        final footerPreview = find.byKey(
          const ValueKey('looks-footer-preview'),
        );
        expect(footerPreview, findsOneWidget);
        expect(
          find.descendant(of: footerPreview, matching: find.byType(Glyph)),
          findsNothing,
        );

        // Right-click built-in Look -> NO Rename / NO Delete.
        final builtInTile = find.byKey(
          ValueKey('ws-look-tile-${builtInLook.path}'),
        );
        await tester.tap(builtInTile, buttons: kSecondaryMouseButton);
        await tester.pump();
        await tester.pump();
        expect(find.text('Apply'), findsWidgets);
        expect(find.text('Rename…'), findsNothing);
        expect(find.text('Delete'), findsNothing);

        // Dismiss menu via Escape.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        await tester.pump();

        // Right-click user Look -> Rename… and Delete ARE present!
        final userTile = find.byKey(ValueKey('ws-look-tile-${userLook.path}'));
        await tester.tap(userTile, buttons: kSecondaryMouseButton);
        await tester.pump();
        await tester.pump();
        expect(find.text('Rename…'), findsOneWidget);
        expect(find.text('Delete'), findsOneWidget);

        // Rename user Look inline -> moves both .motolii and .png on disk and updates tile!
        await tester.tap(find.text('Rename…'));
        await tester.pump();
        await tester.pump();
        await tester.enterText(find.byType(EditableText).first, 'Neon Dusk');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        await tester.pump();

        final renamedFile = File('${userLooksDir.path}/Neon Dusk.motolii');
        final renamedPng = File('${userLooksDir.path}/Neon Dusk.png');
        expect(renamedFile.existsSync(), isTrue);
        expect(renamedPng.existsSync(), isTrue);
        expect(userLook.existsSync(), isFalse);
        expect(userPng.existsSync(), isFalse);
        expect(mem.sel['Looks'], renamedFile.path);
        expect(find.text('Neon Dusk'), findsWidgets);

        // Now right-click renamed user Look and Delete it -> removes files and tile!
        final renamedTile = find.byKey(
          ValueKey('ws-look-tile-${renamedFile.path}'),
        );
        await tester.tap(renamedTile, buttons: kSecondaryMouseButton);
        await tester.pump();
        await tester.pump();
        await tester.tap(find.text('Delete'));
        await tester.pump();
        await tester.pump();

        expect(renamedFile.existsSync(), isFalse);
        expect(renamedPng.existsSync(), isFalse);
        expect(
          find.byKey(ValueKey('ws-look-tile-${renamedFile.path}')),
          findsNothing,
        );
      },
    );
  });

  group('Fonts zoom slider & specimen scaling', () {
    testWidgets(
      'ShelfPane shows zoom slider in list/grid, hides in Map, and fxTileSize scales specimens',
      (tester) async {
        final spy = _SpyBindings();
        final engine = _FakeEngine(spy)
          ..seedLayers({
            1: (
              kind: 'text',
              name: 'Title',
              fill: 'ffffff',
              stroke: '',
              strokeW: 0,
            ),
          });
        final ws = WorkspaceController()
          ..project.join(engine)
          ..select(1);
        final reads = ValueNotifier<int>(0);
        final ctrl = FontsController(reads, ShelfTags())
          ..seedForTest(
            const [
              FontFile('Avenir Next', path: '/fonts/AvenirNext.ttc'),
              FontFile('Menlo', path: '/fonts/Menlo.ttc'),
            ],
            tags: const {
              '/fonts/AvenirNext.ttc': {'sans'},
              '/fonts/Menlo.ttc': {'mono'},
            },
          );
        DockControllers.seedForTest(ws, reads: reads, fonts: ctrl);
        final mem = ShelfMemory()..sel['Fonts'] = 'Avenir Next';
        ws.view['dock.Fonts'] = mem;
        addTearDown(ws.dispose);

        await tester.pumpWidget(
          _overlayHost(
            WorkspaceScope(
              ws: ws,
              child: const ShelfPane('Fonts', 'Search fonts'),
            ),
            width: 340,
            height: 540,
          ),
        );
        await tester.pump();

        // Zoom slider is present in grid/list view.
        expect(
          find.byKey(const ValueKey('ws-fonts-tile-size')),
          findsOneWidget,
        );

        // Measure default (76px) sample font size.
        double sampleFontSize() {
          final texts = tester.widgetList<Text>(find.text(fontSampleLine));
          return texts.first.style!.fontSize!;
        }

        final defaultSize = sampleFontSize();
        expect(defaultSize, closeTo(16.0, 0.1));

        // Zoom down to 50 and up to 180 -> specimen font size tracks smoothly.
        expect(fontZoomScale(50), lessThan(1.0));
        expect(fontZoomScale(76), closeTo(1.0, 0.001));
        expect(fontZoomScale(180), greaterThan(1.5));

        mem.fxTileSize = 180;
        // Rebuild via FontsShelf toggle or controller notification.
        reads.value++;
        await tester.pump();
        final largeSize = sampleFontSize();
        expect(largeSize, greaterThan(defaultSize * 1.6));

        // Switch to Map view -> zoom slider hides!
        await tester.tap(find.byKey(const ValueKey('ws-Fonts-map')));
        await tester.pump();
        expect(find.byKey(const ValueKey('ws-fonts-tile-size')), findsNothing);
      },
    );
  });

  group('ColorsShelf Fill <-> Stroke toggle & Bento preservation', () {
    testWidgets(
      'shows Fill|Stroke on text/shape, switches ws.aim & sets stroke_width on pick, hides on solid/video/image',
      (tester) async {
        final spy = _SpyBindings();
        final engine = _FakeEngine(spy)
          ..seedLayers({
            1: (
              kind: 'text',
              name: 'Hero Title',
              fill: 'ffffff',
              stroke: '',
              strokeW: 0,
            ),
            2: (
              kind: 'shape',
              name: 'Badge',
              fill: '3366ff',
              stroke: '000000',
              strokeW: 4,
            ),
            3: (
              kind: 'solid',
              name: 'Backdrop',
              fill: '111111',
              stroke: '',
              strokeW: 0,
            ),
            4: (kind: 'video', name: 'Clip', fill: '', stroke: '', strokeW: 0),
            5: (
              kind: 'image',
              name: 'Photo',
              fill: '',
              stroke: 'ffffff',
              strokeW: 2,
            ),
          });
        final ws = WorkspaceController()
          ..project.join(engine)
          ..select(1);
        final colors = ColorsController();
        final mem = ShelfMemory();
        addTearDown(() {
          ws.dispose();
          colors.dispose();
        });

        // Default area-proportional Bento is preserved.
        expect(mem.colorGrid, isFalse);

        await tester.pumpWidget(
          _overlayHost(
            StatefulBuilder(
              builder: (context, setState) {
                final c = ShelfContext(
                  'Colors',
                  mem,
                  '',
                  ws,
                  (fn) => setState(fn),
                  () {},
                );
                return WorkspaceScope(ws: ws, child: ColorsShelf(c, colors));
              },
            ),
            width: 320,
            height: 640,
          ),
        );
        await tester.pump();

        // Text layer -> Fill | Stroke segmented toggle is visible, Fill active.
        expect(find.byKey(const ValueKey('colour-aim-toggle')), findsOneWidget);
        expect(find.text('Fill of Hero Title'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('colour-stroke-width-hint')),
          findsNothing,
        );

        // Tap Stroke -> ws.aim switches to 'stroke', header updates, stroke_width==0 hint appears.
        await tester.tap(find.byKey(const ValueKey('colour-aim-stroke')));
        await tester.pump();
        expect(ws.aim, 'stroke');
        expect(find.text('Stroke of Hero Title'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('colour-stroke-width-hint')),
          findsOneWidget,
        );

        // Picking any Bento swatch writes stroke AND auto-sets stroke_width = 6.
        final firstSwatch = find
            .byWidgetPredicate(
              (w) =>
                  w.key is ValueKey<String> &&
                  (w.key as ValueKey<String>).value.startsWith('colour-box-'),
            )
            .first;
        await tester.tap(firstSwatch);
        await tester.pump();
        expect(
          spy.calls.any((e) => e.call == 'say' && e.name == 'stroke'),
          isTrue,
        );
        expect(
          spy.calls.any(
            (e) =>
                e.call == 'set' && e.name == 'stroke_width' && e.number == 6.0,
          ),
          isTrue,
        );

        // Tap Fill -> ws.aim switches back to 'fill'.
        await tester.tap(find.byKey(const ValueKey('colour-aim-fill')));
        await tester.pump();
        expect(ws.aim, 'fill');
        expect(find.text('Fill of Hero Title'), findsOneWidget);

        // Shape layer (stroke_width = 4) -> Fill | Stroke toggle visible; Stroke has NO width=0 hint.
        ws.select(2);
        await tester.pump();
        expect(find.byKey(const ValueKey('colour-aim-toggle')), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('colour-aim-stroke')));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('colour-stroke-width-hint')),
          findsNothing,
        );

        // Solid (Fill only) -> NO Fill|Stroke toggle.
        ws.select(3);
        await tester.pump();
        expect(find.byKey(const ValueKey('colour-aim-toggle')), findsNothing);

        // Video (neither) -> NO Fill|Stroke toggle, quiet fallback hint shown.
        ws.select(4);
        await tester.pump();
        expect(find.byKey(const ValueKey('colour-aim-toggle')), findsNothing);
        expect(
          find.byKey(const ValueKey('colour-fallback-hint')),
          findsOneWidget,
        );

        // Image (Stroke only) -> NO Fill|Stroke toggle.
        ws.select(5);
        await tester.pump();
        expect(find.byKey(const ValueKey('colour-aim-toggle')), findsNothing);
      },
    );
  });
}
