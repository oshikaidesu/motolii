// Golden: advanced typography UI on the Text card at real inspector width (340px).
// Shows side by side:
// 1. Typesetting (Metrics / Kinsoku / Hanging / Hyphen / CPAL Palette) + Flow & Tabs
//    (Freeform Box Shape, Wrap-Around Obstacle + Pad, Tab Stops + Leaders)
// 2. Scoped selection with inline Alternate Glyph Picker & Scoped OpenType (dlig / salt)
// 3. Floating Glyph Palette Popover browsing unencoded glyphs by GID
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart' show CardDeclaration;
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/font_files.dart' show loadFontFile;
import 'package:motolii/widgets/text_gestures.dart' show wordsPicked;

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

// Sample vector outlines in normalized [0..1000] box for crisp cross-platform previews.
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
  final card = CardDeclaration(
    'Text',
    _text,
    toneOf: () => const Color(0xFF9AA4B2),
  );
  return SizedBox(
    width: 340,
    child: InspectorHost(
      layer: InspectedLayer(
        kind: Kind.text,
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

    tester.view.physicalSize = const Size(1440, 820);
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

    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(
          initialEntries: [
            OverlayEntry(
              builder: (_) => MediaQuery(
                data: const MediaQueryData(size: Size(1440, 820)),
                child: RepaintBoundary(
                  key: const ValueKey('typo-golden-root'),
                  child: Container(
                    color: Grey.g07,
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // 1. Typesetting (Locale / Auto-fit / Smart / Balance / Jitter / CPAL) + Backdrop
                        _card(
                          live: live,
                          numbers: const {
                            'v_align': 0.0,
                            'v_metrics': 1,
                            'v_kinsoku': 1,
                            'v_hanging': 1,
                            'v_hyphens': 1,
                            'v_auto_fit': 1,
                            'v_text_locale': 1,
                            'v_font_palette': 1,
                            'v_text_bg_mode': 1,
                            'v_text_bg_pad_x': 0.35,
                            'v_text_bg_pad_y': 0.18,
                            'v_text_bg_radius': 0.3,
                          },
                          words: const {
                            'v_text': '｜東京《とうきょう》¥1,980',
                            'v_text_styles': '',
                            'v_file': 'fonts/NotoColor.otf',
                            'v_text_bg': '#B8E600E6',
                          },
                          flags: const {
                            'text.typeset': true,
                            'text.backdrop': true,
                            'text.smart': true,
                          },
                          actions: CardActions(
                            fontMeta: (_) =>
                                'features: kern liga dlig salt palt jp90\n'
                                'color: colr\n'
                                'palettes: 4',
                            fontGlyphs: sharedGlyphs,
                          ),
                        ),
                        const SizedBox(width: 16),
                        // 2. Scoped selection: Alternate Glyph Picker + Ruby/Emphasis/TCY + Scoped OpenType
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
                          flags: const {'text.ot': true},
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
                        const SizedBox(width: 16),
                        // 3. Flow & Tabs (Freeform Circle Box + Avoid Left + Pad + Tab Stops & Leaders)
                        _card(
                          live: live,
                          numbers: const {'v_align': 0.0, 'v_avoid_pad': 0.3},
                          words: const {
                            'v_text':
                                'Chapter 1\t12.50\nTypography flows cleanly.',
                            'v_text_styles': '',
                            'v_file': 'fonts/Inter-Regular.ttf',
                            'v_box_shape': 'circle',
                            'v_avoid_shape': 'left',
                            'v_tab_stops': '8R:. 14D:-',
                          },
                          flags: const {'text.flow': true},
                          actions: CardActions(
                            fontMeta: (_) => 'features: liga dlig tnum',
                            fontGlyphs: sharedGlyphs,
                          ),
                        ),
                        const SizedBox(width: 16),
                        // 4. Glyph Palette Popover open (tapped below)
                        _card(
                          live: live,
                          numbers: const {'v_align': 0.5},
                          words: const {
                            'v_text': 'Ornament ◌',
                            'v_text_styles': '9 1 glyph-id: 401',
                            'v_file': 'fonts/OrnamentPro.otf',
                          },
                          flags: const {},
                          actions: CardActions(
                            fontMeta: (_) => 'features: liga dlig ss01',
                            fontGlyphs: sharedGlyphs,
                          ),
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

    // Open the Glyph Palette popover on the 4th card so the visual sheet verifies it too.
    await tester.tap(find.byKey(const ValueKey('text:glyphs:open')).last);
    await tester.pumpAndSettle();
  }

  testWidgets('text typography UI golden contact sheet (dark)', (tester) async {
    await pumpSheet(tester, Shade.dark);
    await expectLater(
      find.byType(Overlay),
      matchesGoldenFile('goldens/text_typography_ui.png'),
    );
  });

  testWidgets('text typography UI golden contact sheet (light)', (
    tester,
  ) async {
    await pumpSheet(tester, Shade.light);
    await expectLater(
      find.byType(Overlay),
      matchesGoldenFile('goldens/text_typography_ui_light.png'),
    );
  });
}
