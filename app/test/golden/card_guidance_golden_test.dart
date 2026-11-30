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
import 'package:motolii/storage/guide_translator.dart' show GuideTranslator;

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
      kind: Kind.text,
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
    const totalH = 740.0;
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
                      cardIoSummary: (_, _) => 'copies → x, y, z, size, rotate',
                      cardHint: (_, _) => (
                        message:
                            '1 item only — needs multiple copies or children',
                        actions: [
                          (label: 'Split letters', run: () {}),
                          (label: 'Set copies: 8', run: () {}),
                        ],
                      ),
                      cardGuide: (_, _) => (
                        markdown: fieldReadme,
                        sourceLang: 'en',
                        exampleLabel: '8 copies + Radial Field',
                        onTryExample: () {},
                        onTranslate: (_) async =>
                            (text: fieldReadme, error: null, needsModel: false),
                        onDownloadModel: null,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                col(
                  '2. 複数コピー設定済み（ヒント消去・? で読み物を開く）',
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
                          '8 copies → x, y, z, size, rotate',
                      cardGuide: (_, _) => (
                        markdown: fieldReadme,
                        sourceLang: 'en',
                        exampleLabel: '8 copies + Radial Field',
                        onTryExample: () {},
                        onTranslate: (_) async =>
                            (text: fieldReadme, error: null, needsModel: false),
                        onDownloadModel: null,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                col(
                  '3. Leader 未選択ヒント & スライダー 0 個コード',
                  _cardHost(
                    [followCard, emptyCodeCard],
                    movable: const ['Follow', 'Wiggle Expression'],
                    numbers: const {'js_lag': 0.1},
                    words: const {'js_leader': 'None'},
                    actions: CardActions(
                      onCardEye: (_) {},
                      onCardRemove: (_, _) {},
                      cardEdit: (_, _) => () {},
                      cardIoSummary: (title, _) =>
                          title == 'Follow' ? 'layers + Leader → x, y' : '',
                      cardHint: (title, _) => title == 'Follow'
                          ? (
                              message: 'Pick a Leader layer below to activate',
                              actions: const [],
                            )
                          : (
                              message: 'No sliders declared — open Code or add // --track@',
                              actions: [(label: 'Open Code', run: () {})],
                            ),
                      cardGuide: (title, _) => title == 'Follow'
                          ? (
                              markdown: 'Follow the leader: each goes where Leader goes, delayed by Lag seconds.',
                              sourceLang: 'en',
                              exampleLabel: null,
                              onTryExample: null,
                              onTranslate: null,
                              onDownloadModel: null,
                            )
                          : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(WidgetsApp),
      matchesGoldenFile('goldens/card_guidance_contact.png'),
    );

    // Tap '?' on the second Field card to open the ModalCard editorial guide reader.
    await tester.tap(find.byKey(const ValueKey('card-guide:Field')).at(1));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(WidgetsApp),
      matchesGoldenFile('goldens/card_guide_modal.png'),
    );
  });
}
