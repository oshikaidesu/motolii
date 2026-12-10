// Golden: Inspector card guidance contact sheet (340px real width x 3 columns):
//   Col 1: Field.vism on a single unsplit text layer (I/O line + no-op hint + quick repair chips)
//   Col 2: Field.vism with `?` Markdown guide expanded + `Try Example` button
//   Col 3: Follow (missing Leader hint) + raw code card with 0 sliders (`Open Code` hint)
// Run with:
//   flutter test --no-pub --dart-define=MOTOLII_RUN_EVERY_TEST=yes --update-goldens test/golden/card_guidance_golden_test.dart
import 'dart:io';

import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/skin/window_tokens.dart';
import 'package:motolii/storage/media/guide_translator.dart'
    show GuideTranslator;
import 'package:motolii/widgets/painting/app_glyphs.dart' show AppGlyphs;
import 'package:motolii/widgets/primitives/disclosure_triangle.dart';
import 'package:motolii/widgets/painting/glyphs.dart' show Glyph;
import 'package:motolii/widgets/painting/timeline_painters.dart'
    show TimelineGlyphs;
import 'package:motolii/workspace/code/code_guide_view.dart' show CodeGuideView;
import 'package:motolii/workspace/code/code_pane.dart'
    show CodeCellFileStrip, CodeSubCell;

import '../main_tests_only.dart';

Future<void> _loadFonts() async {
  // Load real bundled Noto Sans JP under the UI font family so Japanese Markdown renders cleanly.
  final jp = File('../engine/third_party/noto_sans_jp/NotoSansJP-Regular.otf');
  if (jp.existsSync()) {
    final bytes = jp.readAsBytesSync().buffer.asByteData();
    for (final family in [
      TextStyles.sans,
      TextStyles.mono,
      'NotoSansJP',
      'Roboto',
    ]) {
      final loader = FontLoader(family)..addFont(Future.value(bytes));
      await loader.load();
    }
  }
}

Widget _cardHost(
  List<CardDeclaration> cards, {
  Map<String, double> numbers = const {},
  Map<String, String> words = const {},
  Map<String, bool> flags = const {},
  CardActions actions = const CardActions(),
  List<String> movable = const [],
}) {
  final live = ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>(
    (const {}, const {}),
  );
  return InspectorHost(
    layer: InspectedLayer(
      kind: LayerKind.text,
      title: 'Title',
      cards: cards,
      movable: movable,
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
    child: _StackCards(),
  );
}

class _StackCards extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final doc = InspectorScope.of(context).doc;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (final c in doc.cards) ValuesCard(c)],
    );
  }
}

void main() {
  if (skipUnlessEveryTest()) return;

  testWidgets('card guidance contact sheet', (tester) async {
    const colW = 340.0;
    const totalW = colW * 3 + 48.0;
    const totalH = 944.0;
    tester.view.physicalSize = const Size(totalW, totalH);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.runAsync(_loadFonts);
    GuideTranslator.targetLocaleOverride = 'ja';
    GuideTranslator.autoTranslate = false;
    addTearDown(() {
      GuideTranslator.targetLocaleOverride = null;
      GuideTranslator.autoTranslate = false;
    });

    final fieldReadme = File('../shelves/expressions/Field.vism/README.md')
        .readAsStringSync()
        .trim();

    final fieldCard = CardDeclaration.fromParams('Field', const [
      Parameter(
        id: 'js_field_radius',
        label: 'Size',
        look: ParameterLook.bar,
        min: 0,
        max: 4,
        def: 0.8,
      ),
      Parameter(
        id: 'js_field_size',
        label: 'Grow',
        look: ParameterLook.bipolar,
        min: -1,
        max: 5,
        def: 0.6,
      ),
      Parameter(
        id: 'js_field_push',
        label: 'Push',
        look: ParameterLook.bipolar,
        min: -2,
        max: 2,
        def: 0.25,
      ),
      Parameter(
        id: 'js_field_rotate',
        label: 'Turn',
        look: ParameterLook.angle,
        min: -180,
        max: 180,
        def: 0,
        advanced: true,
      ),
    ], toneOf: () => InspectorSkin.tonePlace);

    final followCard = CardDeclaration.fromParams('Follow', const [
      Parameter(
        id: 'js_leader',
        label: 'Leader',
        look: ParameterLook.choice,
        options: ['None', 'Circle', 'Headline'],
      ),
      Parameter(
        id: 'js_lag',
        label: 'Lag',
        look: ParameterLook.bar,
        min: 0,
        max: 1,
        def: 0.1,
      ),
    ], toneOf: () => InspectorSkin.tonePlace);

    final emptyCodeCard = CardDeclaration.fromParams(
      'Wiggle Expression',
      const [],
      toneOf: () => InspectorSkin.toneBlend,
    );

    Widget col(String heading, Widget child) => SizedBox(
      width: colW,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: Shape.s(8)),
            child: Text(
              heading,
              style: TextStyles.micro(WindowTokens.accent)
                  .copyWith(fontWeight: FontWeight.w700),
            ),
          ),
          Container(
            decoration: BoxDecoration(
              color: Grey.g13,
              borderRadius: Shape.round(6),
              border: Border.all(color: Grey.g20),
            ),
            child: child,
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      WidgetsApp(
        color: Grey.g07,
        debugShowCheckedModeBanner: false,
        pageRouteBuilder: <T>(settings, builder) =>
            PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
        home: ColoredBox(
          key: const ValueKey('guidance-contact-root'),
          color: Grey.g07,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    col(
                      '1. 配列系を単体レイヤーにかけた直後（前提ヒント）',
                      _cardHost(
                        [fieldCard],
                        movable: const ['Field'],
                        numbers: const {
                          'js_field_radius': 0.8,
                          'js_field_size': 0.6,
                          'js_field_push': 0.25,
                          'js_field_rotate': 0,
                        },
                        actions: CardActions(
                          onCardEye: (_) {},
                          onCardRemove: (_, _) {},
                          cardEdit: (_, _) => () {},
                          cardIoSummary: (_, _) =>
                              'copies → x, y, z, size, rotate',
                          cardOpenGuide: (_, _) => () {},
                          cardHint: (_, _) => (
                            message: '1 item only — needs multiple copies or children',
                            actions: [
                              (label: 'Split letters', run: () {}),
                              (label: 'Set copies: 8', run: () {}),
                            ],
                          ),
                        ),
                      ),
                    ),
                    SizedBox(height: Shape.s(12)),
                    col(
                      '1b. ? を押した直後（スライダー直上に簡易ガイド → Code へ渡せる）',
                      _cardHost(
                        [
                          CardDeclaration.fromParams('Circular Blur', const [
                            Parameter(
                              id: 'angle',
                              label: 'Angle',
                              look: ParameterLook.angle,
                              min: 0,
                              max: 360,
                              def: 24,
                            ),
                            Parameter(
                              id: 'cx',
                              label: 'Center X',
                              look: ParameterLook.bar,
                              min: 0,
                              max: 1,
                              def: 0.5,
                            ),
                          ], toneOf: () => InspectorSkin.toneBlend),
                        ],
                        movable: const ['Circular Blur'],
                        numbers: const {'angle': 24, 'cx': 0.5},
                        actions: CardActions(
                          onCardEye: (_) {},
                          onCardRemove: (_, _) {},
                          cardEdit: (_, _) => () {},
                          cardOpenGuide: (_, _) => () {},
                          cardGuide: (_, _) => (
                            markdown:
                                'Applies a rotational (spin) blur around a center point.\n'
                                '- **Angle**: How far the samples rotate.\n'
                                '- **Center X / Y**: Spin center.',
                            sourceLang: 'en',
                            originalMarkdown: null,
                            exampleLabel: null,
                            onTryExample: null,
                            onTranslate: (_) async =>
                                (text: '', error: null, needsModel: false),
                            onDownloadModel: null,
                            onRewriteWithAgent: () {},
                          ),
                          cardGuideView: (cardName, guide, {onOpenInCode}) =>
                              CodeGuideView(
                                cardName: cardName,
                                guide: guide,
                                compact: true,
                                onOpenInCode: onOpenInCode,
                              ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 12),
                SizedBox(
                  width: colW * 2 + 12,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: EdgeInsets.only(bottom: Shape.s(8)),
                        child: Text(
                          '2. Code タブの .vism/ セル（裏面なし縦積み一覧 ＋ 1行ヘッダーで展開＆推移）',
                          style: TextStyles.micro(WindowTokens.accent)
                              .copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      Container(
                        decoration: BoxDecoration(
                          color: Grey.g07,
                          borderRadius: Shape.round(6),
                          border: Border.all(color: Grey.g20),
                        ),
                        child: ClipRRect(
                          borderRadius: Shape.round(6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                height: Shape.z(26),
                                padding: EdgeInsets.symmetric(
                                  horizontal: WindowTokens.inset,
                                ),
                                decoration: BoxDecoration(
                                  color: WindowTokens.card,
                                  border: Border(
                                    bottom: BorderSide(
                                      color: WindowTokens.line,
                                    ),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    const DisclosureTriangle(
                                      open: true,
                                      hot: false,
                                    ),
                                    SizedBox(width: Shape.s(6)),
                                    Text(
                                      'Field',
                                      style: TextStyles.name(Grey.g91),
                                    ),
                                    SizedBox(width: Shape.s(10)),
                                    Expanded(
                                      child: CodeCellFileStrip(
                                        files: const [
                                          (id: 'main.js', label: 'main.js'),
                                          (id: 'ui.js', label: 'ui.js'),
                                          (
                                            id: 'example.json',
                                            label: 'example.json',
                                          ),
                                          (id: 'guide', label: 'Guide'),
                                        ],
                                        openIds: const {'main.js', 'guide'},
                                        open: true,
                                        onSelect: (_) {},
                                      ),
                                    ),
                                    SizedBox(width: Shape.s(8)),
                                    Glyph(
                                      AppGlyphs.link,
                                      size: 12,
                                      color: Grey.g56,
                                    ),
                                    SizedBox(width: Shape.s(6)),
                                    Glyph(
                                      TimelineGlyphs.eye,
                                      size: 12,
                                      color: Grey.g56,
                                    ),
                                  ],
                                ),
                              ),
                              Container(
                                margin: EdgeInsets.only(
                                  left: WindowTokens.inset + Shape.s(4),
                                ),
                                decoration: BoxDecoration(
                                  border: Border(
                                    left: BorderSide(color: WindowTokens.line),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    CodeSubCell(
                                      id: 'main.js',
                                      label: 'main.js',
                                      role: 'JavaScript',
                                      open: true,
                                      onToggle: () {},
                                      onOpenInIde: () {},
                                      child: Padding(
                                        padding: EdgeInsets.fromLTRB(
                                          Shape.s(10),
                                          Shape.s(8),
                                          WindowTokens.inset,
                                          Shape.s(10),
                                        ),
                                        child: Text(
                                          '// Field: radial falloff over copies\n'
                                          'function each(i, n, t, k, at) {\n'
                                          '  const d = Math.hypot(at.x - k.at_x, at.y - k.at_y);\n'
                                          '  return { size: 1 + falloff(d, k.radius) * k.grow };\n'
                                          '}',
                                          style: TextStyles.micro(Grey.g76)
                                              .copyWith(
                                                fontFamily: TextStyles.mono,
                                                height: 1.55,
                                              ),
                                        ),
                                      ),
                                    ),
                                    CodeSubCell(
                                      id: 'ui.js',
                                      label: 'ui.js',
                                      role: 'Vism UI',
                                      open: false,
                                      topDivider: true,
                                      onToggle: () {},
                                      onOpenInIde: () {},
                                      child: const SizedBox.shrink(),
                                    ),
                                    CodeSubCell(
                                      id: 'example.json',
                                      label: 'example.json',
                                      role: 'Example',
                                      open: false,
                                      topDivider: true,
                                      onToggle: () {},
                                      onOpenInIde: () {},
                                      child: const SizedBox.shrink(),
                                    ),
                                    CodeSubCell(
                                      id: 'guide',
                                      label: 'Guide',
                                      role: 'README.md',
                                      open: true,
                                      topDivider: true,
                                      onToggle: () {},
                                      onOpenInIde: () {},
                                      child: CodeGuideView(
                                        cardName: 'Field',
                                        readmePath: '/tmp/Field.vism/README.md',
                                        onSaveReadme: (_) {},
                                        guide: (
                                          markdown: fieldReadme,
                                          sourceLang: 'en',
                                          originalMarkdown: null,
                                          exampleLabel:
                                              '8 copies + Radial Field',
                                          onTryExample: () {},
                                          onTranslate: (_) async => (
                                            text: fieldReadme,
                                            error: null,
                                            needsModel: false,
                                          ),
                                          onDownloadModel: null,
                                          onRewriteWithAgent: () {},
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Container(
                                height: Shape.z(26),
                                padding: EdgeInsets.symmetric(
                                  horizontal: WindowTokens.inset,
                                ),
                                decoration: BoxDecoration(
                                  color: WindowTokens.card,
                                  border: Border(
                                    top: BorderSide(color: WindowTokens.line),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    const DisclosureTriangle(
                                      open: false,
                                      hot: false,
                                    ),
                                    SizedBox(width: Shape.s(6)),
                                    Text(
                                      'Path Orbit',
                                      style: TextStyles.name(Grey.g91),
                                    ),
                                    SizedBox(width: Shape.s(10)),
                                    Expanded(
                                      child: CodeCellFileStrip(
                                        files: const [
                                          (id: 'main.js', label: 'main.js'),
                                          (id: 'ui.js', label: 'ui.js'),
                                          (
                                            id: 'example.json',
                                            label: 'example.json',
                                          ),
                                          (id: 'guide', label: 'Guide'),
                                        ],
                                        openIds: const {'main.js'},
                                        open: false,
                                        onSelect: (_) {},
                                      ),
                                    ),
                                    SizedBox(width: Shape.s(8)),
                                    Glyph(
                                      AppGlyphs.link,
                                      size: 12,
                                      color: Grey.g56,
                                    ),
                                    SizedBox(width: Shape.s(6)),
                                    Glyph(
                                      TimelineGlyphs.eye,
                                      size: 12,
                                      color: Grey.g56,
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      SizedBox(height: Shape.s(12)),
                      Padding(
                        padding: EdgeInsets.only(bottom: Shape.s(8)),
                        child: Text(
                          '3. Leader 未選択ヒント & スライダー 0 個コード（Inspector 計器盤）',
                          style: TextStyles.micro(WindowTokens.accent)
                              .copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Container(
                              decoration: BoxDecoration(
                                color: Grey.g13,
                                borderRadius: Shape.round(6),
                                border: Border.all(color: Grey.g20),
                              ),
                              child: _cardHost(
                                [followCard],
                                movable: const ['Follow'],
                                numbers: const {'js_lag': 0.1},
                                words: const {'js_leader': 'None'},
                                actions: CardActions(
                                  onCardEye: (_) {},
                                  onCardRemove: (_, _) {},
                                  cardEdit: (_, _) => () {},
                                  cardOpenGuide: (_, _) => () {},
                                  cardIoSummary: (_, _) =>
                                      'layers + Leader → x, y',
                                  cardHint: (_, _) => (
                                    message:
                                        'Pick a Leader layer below to activate',
                                    actions: const [],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Container(
                              decoration: BoxDecoration(
                                color: Grey.g13,
                                borderRadius: Shape.round(6),
                                border: Border.all(color: Grey.g20),
                              ),
                              child: _cardHost(
                                [emptyCodeCard],
                                movable: const ['Wiggle Expression'],
                                actions: CardActions(
                                  onCardEye: (_) {},
                                  onCardRemove: (_, _) {},
                                  cardEdit: (_, _) => () {},
                                  cardHint: (_, _) => (
                                    message: 'No sliders declared — open Code or add // --track@',
                                    actions: [(label: 'Open Code', run: () {})],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('card-guide:Circular Blur')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byKey(const ValueKey('guidance-contact-root')),
      matchesGoldenFile('goldens/card_guidance_contact.png'),
    );
  });
}
