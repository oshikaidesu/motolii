// Golden: minimalist Text card + Figma-style `⋯` Type Details popover (Dark & Light).
// Shows 4 columns side by side at real inspector width (340px):
// 1. Minimal default Text card + compact 2-row Backdrop card underneath
// 2. Scoped selection (20x20 vector Alternates + minimal icon decor) + `OT` popover
// 3. `Type` tab popover (6-icon bar + Slant/Split icons + Locale + CPAL + Balance/Dice)
// 4. `Flow` tab popover (shape silhouettes + Tabs) + `Glyphs` tab popover below
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart' show CardDeclaration;
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/cards/text/text_typeset_bar.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/painting/font_files.dart' show loadFontFile;
import 'package:motolii/widgets/gestures/text_gestures.dart' show wordsPicked;

import '../inspector/wgsl_card_fixture.dart' show wgslCard;

const _text = '''
struct Params {
  /// @label(Text) @unit(words)
  text: vec3<f32>,
  /// @label(Styles) @unit(words)
  text_styles: vec3<f32>,
  /// @label(Font) @unit(file)
  file: vec3<f32>,
  /// @label(Size) @ui(bar) @range(0, 2) @unit(px) @default(0.08)
  size: f32,
  /// @label(Tracking) @ui(bipolar) @range(-100, 500) @unit() @default(0)
  letter_spacing: f32,
  /// @label(Line Height) @ui(bar) @range(0.5, 3) @unit(×) @default(1.2)
  line_spacing: f32,
  /// @label(Align) @ui(percent) @range(0, 1) @unit(%) @default(0.5)
  align: f32,
  /// @label(Slant) @ui(bar) @range(0, 20) @unit(°) @default(0)
  italic: f32,
  /// @label(Direction) @enum(horizontal, vertical) @default(0)
  writing: u32,
  /// @label(Metrics) @enum(fixed, proportional, half_width) @default(0)
  metrics: u32,
  /// @label(Kinsoku) @enum(normal, strict, loose, none) @default(0)
  kinsoku: u32,
  /// @label(Hanging) @toggle @range(0, 1) @default(0)
  hanging: u32,
  /// @label(Hyphen) @toggle @range(0, 1) @default(0)
  hyphens: u32,
  /// @label(Auto fit) @toggle @range(0, 1) @default(0)
  auto_fit: u32,
  /// @label(Locale) @enum(auto, ja, zh_hans, zh_hant, ko, en) @default(0)
  text_locale: u32,
  /// @label(Features) @unit(words)
  font_features: vec3<f32>,
  /// @label(Palette) @ui(count) @range(0, 16) @default(0)
  font_palette: u32,
  /// @label(Tab stops) @unit(words)
  tab_stops: vec3<f32>,
  /// @label(Box shape) @unit(words)
  box_shape: vec3<f32>,
  /// @label(Avoid shape) @unit(words)
  avoid_shape: vec3<f32>,
  /// @label(Avoid pad) @ui(bar) @range(0, 2) @unit(×) @default(0.3)
  avoid_pad: f32,
  /// @label(Backdrop) @unit(words)
  text_bg: vec3<f32>,
  /// @label(Backdrop mode) @enum(block, line) @default(0)
  text_bg_mode: u32,
  /// @label(Pad X) @ui(bar) @range(0, 2) @unit(×) @default(0.35)
  text_bg_pad_x: f32,
  /// @label(Pad Y) @ui(bar) @range(0, 2) @unit(×) @default(0.18)
  text_bg_pad_y: f32,
  /// @label(Radius) @ui(bar) @range(0, 1) @unit(×) @default(0.2)
  text_bg_radius: f32,
  /// @label(Wrap) @enum(none, character, word, smart, ellipsis, vertical) @default(0)
  wrap: u32,
  /// @label(Wrap at) @ui(bar) @range(0, 40) @unit(×) @default(12)
  wrap_at: f32,
  /// @label(Split) @enum(none, letters, words, lines) @default(0)
  split: u32,
}
''';

const _glyphStar =
    'M500 80 L610 380 L920 380 L670 570 L760 880 L500 690 L240 880 L330 570 L80 380 L390 380 Z';
const _glyphDiamond = 'M500 90 L880 500 L500 910 L120 500 Z';
const _glyphA =
    'M500 120 L840 880 L710 880 L620 670 L380 670 L290 880 L160 880 Z M430 560 L570 560 L500 370 Z';
const _glyphRing =
    'M500 120 C710 120 880 290 880 500 C880 710 710 880 500 880 C290 880 120 710 120 500 C120 290 290 120 500 120 Z';

Widget _card({
  required Map<String, double> numbers,
  required Map<String, String> words,
  required Map<String, bool> flags,
  required CardActions actions,
  required ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>
  live,
}) {
  final card = wgslCard('Text', _text, toneOf: () => const Color(0xFF9AA4B2));
  return SizedBox(
    width: 340,
    child: InspectorHost(
      layer: InspectedLayer(
        kind: LayerKind.text,
        title: 'Typography',
        cards: [card],
      ),
      snapshot: InspectorSnapshot(numbers: numbers, words: words, flags: flags),
      actions: actions,
      edits: InspectorEdits(
        onValues: (_, {required live}) {},
        onDrop: () {},
        onKey: (_, _) {},
        onWords: (_, {required live}) => true,
        onAnimateAll: (_) {},
        together: (tells) => tells(),
        onRoute: (_) {},
        onAim: (_) {},
      ),
      live: live,
      child: ValuesCard(card),
    ),
  );
}

InspectorValues _doc({
  Map<String, double> numbers = const {},
  Map<String, String> words = const {},
  Map<String, bool> flags = const {},
}) {
  final d = InspectorValues(LayerKind.text);
  for (final e in numbers.entries) {
    d.set(e.key, e.value);
  }
  for (final e in words.entries) {
    d.strings[e.key] = e.value;
  }
  for (final e in flags.entries) {
    d.flags[e.key] = e.value;
  }
  return d;
}

void main() {
  setUpAll(() async {
    await loadFontFile('assets/Inter-Regular.ttf');
    await loadFontFile('assets/Inter-Medium.ttf');
    await loadFontFile('assets/Inter-SemiBold.ttf');
  });

  Future<void> pumpSheet(WidgetTester tester, Shade shade) async {
    Grey.shade.value = shade;
    addTearDown(() => Grey.shade.value = Shade.dark);
    wordsPicked.value = (text: '辻fi 組版', start: 0, end: 1);
    addTearDown(() => wordsPicked.value = null);
    final live =
        ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
          const {},
          const {},
        ));
    addTearDown(live.dispose);

    final cardDecl = wgslCard(
      'Text',
      _text,
      toneOf: () => const Color(0xFF9AA4B2),
    );
    final layer = {for (final p in cardDecl.params) p.id: p};

    tester.view.physicalSize = const Size(1400, 620);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    String sharedGlyphs(
      String _, {
      int offset = 0,
      int limit = 64,
      bool unencodedOnly = false,
    }) =>
        'total\t12\tunencoded\t8\n'
        '401\t\t$_glyphStar\n'
        '402\t\t$_glyphDiamond\n'
        '403\t\t$_glyphA\n'
        '404\t\t$_glyphRing\n'
        '405\t\t$_glyphStar\n'
        '406\t\t$_glyphDiamond\n'
        '407\t\t$_glyphA\n'
        '408\t\t$_glyphRing';

    final typeDoc = _doc(
      numbers: const {
        'v_metrics': 1,
        'v_kinsoku': 1,
        'v_hanging': 1,
        'v_hyphens': 0,
        'v_auto_fit': 0,
        'v_text_locale': 1,
        'v_font_palette': 1,
      },
      flags: const {'text.smart': false},
    );
    final flowDoc = _doc(
      words: const {
        'v_box_shape': 'circle',
        'v_avoid_shape': 'left',
        'v_tab_stops': '8R:. 14D:-',
      },
    );
    final otDoc = _doc();

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(
          initialEntries: [
            OverlayEntry(
              builder: (_) => MediaQuery(
                data: const MediaQueryData(size: Size(1400, 620)),
                child: RepaintBoundary(
                  key: const ValueKey('typo-golden-root'),
                  child: Container(
                    color: Grey.g07,
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Col 1: Ultra-minimal default Text card + 2-row Backdrop card below
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _card(
                              live: live,
                              numbers: const {'v_align': 0.0, 'v_metrics': 1},
                              words: const {
                                'v_text': '｜東京《とうきょう》の組版。',
                                'v_text_styles': '',
                                'v_file': 'fonts/NotoSansJP-Regular.otf',
                              },
                              flags: const {},
                              actions: CardActions(
                                fontMeta: (_) => 'features: liga dlig jp90',
                                fontGlyphs: sharedGlyphs,
                              ),
                            ),
                            const SizedBox(height: 16),
                            _card(
                              live: live,
                              numbers: const {
                                'v_align': 0.0,
                                'v_text_bg_mode': 1,
                                'v_text_bg_pad_x': 0.35,
                                'v_text_bg_pad_y': 0.18,
                                'v_text_bg_radius': 0.3,
                              },
                              words: const {
                                'v_text': '¥1,980 自動座布団',
                                'v_text_styles': '',
                                'v_file': 'fonts/NotoColor.otf',
                                'v_text_bg': '#B8E600E6',
                              },
                              flags: const {},
                              actions: CardActions(
                                fontMeta: (_) => 'features: liga dlig\ncolor: colr\npalettes: 4',
                                fontGlyphs: sharedGlyphs,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(width: 16),
                        // Col 2: Scoped selection card (Alt + icon decor) + `OT` popover
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            _card(
                              live: live,
                              numbers: const {
                                'v_align': 0.5,
                                'v_metrics': 1,
                                'v_writing': 1,
                              },
                              words: const {
                                'v_text': '辻fi 組版',
                                'v_text_styles': "0 1 font-feature-settings: 'jp90' 1, 'salt' 2; ruby: つじ; emphasis: sesame; tatechuyoko: 1",
                                'v_file': 'fonts/NotoSansJP-Regular.otf',
                              },
                              flags: const {},
                              actions: CardActions(
                                fontMeta: (_) => 'features: liga dlig calt salt jp04 jp90 trad tnum',
                                fontAlternates: (_, _) =>
                                    'default\t0\t100\t$_glyphA\n'
                                    'jp90\t1\t101\t$_glyphDiamond\n'
                                    'salt\t2\t102\t$_glyphStar\n'
                                    'trad\t1\t103\t$_glyphRing',
                                fontGlyphs: sharedGlyphs,
                              ),
                            ),
                            const SizedBox(height: 8),
                            TextDetailsPopover(
                              doc: otDoc,
                              layer: layer,
                              scoped: true,
                              initialTab: TextDetailsTab.openType,
                              supportedFeatures: const {
                                'liga',
                                'dlig',
                                'calt',
                                'salt',
                                'tnum',
                                'jp04',
                                'jp90',
                                'trad',
                              },
                              featureNames: const {},
                              fontFamily: 'Inter',
                              fontFile: 'fonts/NotoSansJP-Regular.otf',
                              rawFeatures: "'jp90' 1, 'salt' 2",
                              scopeLabel: 'Selection',
                              loadGlyphs: sharedGlyphs,
                              onInsertGlyph: (_) {},
                              onClose: () {},
                            ),
                          ],
                        ),
                        const SizedBox(width: 16),
                        // Col 3: `⋯` Type Details popover (`Type` tab + `Glyphs` tab below)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TextDetailsPopover(
                              doc: typeDoc,
                              layer: layer,
                              scoped: false,
                              initialTab: TextDetailsTab.type,
                              supportedFeatures: const {'liga', 'dlig'},
                              featureNames: const {},
                              fontFamily: 'Inter',
                              fontFile: 'fonts/NotoColor.otf',
                              palettes: 4,
                              colorKind: 'colr',
                              onApplyBalance: (_) {},
                              onRollJitter: (_) {},
                              loadGlyphs: sharedGlyphs,
                              onInsertGlyph: (_) {},
                              onClose: () {},
                            ),
                            const SizedBox(height: 16),
                            TextDetailsPopover(
                              doc: typeDoc,
                              layer: layer,
                              scoped: false,
                              initialTab: TextDetailsTab.glyphs,
                              supportedFeatures: const {'liga', 'dlig'},
                              featureNames: const {},
                              fontFamily: 'Inter',
                              fontFile: 'fonts/OrnamentPro.otf',
                              loadGlyphs: sharedGlyphs,
                              onInsertGlyph: (_) {},
                              onClose: () {},
                            ),
                          ],
                        ),
                        const SizedBox(width: 16),
                        // Col 4: `⋯` Type Details popover (`Flow` tab: shape silhouettes & tabs)
                        TextDetailsPopover(
                          doc: flowDoc,
                          layer: layer,
                          scoped: false,
                          initialTab: TextDetailsTab.flow,
                          supportedFeatures: const {'liga', 'dlig'},
                          featureNames: const {},
                          fontFamily: 'Inter',
                          fontFile: 'fonts/Inter-Regular.ttf',
                          loadGlyphs: sharedGlyphs,
                          onInsertGlyph: (_) {},
                          onClose: () {},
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
    await tester.pumpAndSettle();
  }

  testWidgets('text typography UI golden contact sheet (dark)', (tester) async {
    await pumpSheet(tester, Shade.dark);
    await expectLater(
      find.byKey(const ValueKey('typo-golden-root')),
      matchesGoldenFile('goldens/text_typography_ui.png'),
    );
  });

  testWidgets('text typography UI golden contact sheet (light)', (
    tester,
  ) async {
    await pumpSheet(tester, Shade.light);
    await expectLater(
      find.byKey(const ValueKey('typo-golden-root')),
      matchesGoldenFile('goldens/text_typography_ui_light.png'),
    );
  });
}
