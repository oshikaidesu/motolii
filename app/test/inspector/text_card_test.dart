// The Text card holds the layer's text in a box; letters selected there are what Size, Fill, Tracking, Baseline and
// the font's axes change, as After Effects' Character panel does for characters selected in a text layer and as CSS
// does for a span. Expected: a Size dragged with letters 1–2 of "Hello" selected writes one text_styles range
// "1 2 font-size: N%" (characters counted as After Effects' style.setFontSize(value, startIndex, numOfCharacters)
// counts them) and leaves the layer's Size alone; with nothing selected, Size is the layer's; the box shows a
// range's color. Needs no engine.
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/cards/text/text_ranges.dart'
    show charMatchesClassAt, detectedCharClasses;
import 'package:motolii/inspector/controls/link_line.dart' show LinkTo;
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart'
    show textClassPicked, wordsPicked;

import 'wgsl_card_fixture.dart' show wgslCard;

// Text as workspace/inspector_feed/cards.dart writes it from engine/document/card_table.h and values.h.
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

void main() {
  late List<Map<String, double>> numbers;
  late List<Map<String, String>> words;
  late List<bool> stylesLive;
  late List<bool> textLive;
  late List<(String, KeyframeState)> keyedEvents;
  late int drops;

  Future<void> mount(
    WidgetTester tester, {
    String text = 'Hello',
    String styles = '',
    String file = '',
    String fontMeta = '',
    String Function(String, String)? fontAlternates,
    String Function(String, {int offset, int limit, bool unencodedOnly})?
    fontGlyphs,
    String lacks = '',
    String Function(String)? textClasses,
    bool hasTextStyleExpr = false,
    void Function(String?)? onTextStyleExpr,
    void Function(String)? onRoute,
    bool withOverlay = true,
    Map<String, KeyframeState> keyMarks = const {},
  }) async {
    numbers = [];
    words = [];
    stylesLive = [];
    textLive = [];
    keyedEvents = [];
    drops = 0;
    wordsPicked.value = null;
    textClassPicked.value = null;
    addTearDown(() {
      wordsPicked.value = null;
      textClassPicked.value = null;
    });
    tester.view.physicalSize = const Size(372, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final live =
        ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
          const {},
          const {},
        ));
    addTearDown(live.dispose);
    final host = MediaQuery(
      data: const MediaQueryData(size: Size(372, 900)),
      child: InspectorHost(
        layer: InspectedLayer(
          kind: LayerKind.text,
          title: 'Hello',
          cards: [
            wgslCard('Text', _text, toneOf: () => const Color(0xFF9AA4B2)),
          ],
        ),
        snapshot: InspectorSnapshot(
          words: {
            'v_text': text,
            'v_text_styles': styles,
            if (file.isNotEmpty) 'v_file': file,
            if (lacks.isNotEmpty) 'lacks': lacks,
          },
          keyMarks: keyMarks,
        ),
        actions: CardActions(
          fontMeta: fontMeta.isEmpty ? null : (_) => fontMeta,
          fontAlternates: fontAlternates,
          fontGlyphs: fontGlyphs,
          textClasses: textClasses,
          hasTextStyleExpr: hasTextStyleExpr,
          onTextStyleExpr: onTextStyleExpr,
        ),
        edits: InspectorEdits(
          onValues: (changed, {required live}) => numbers.add(Map.of(changed)),
          onDrop: () => drops++,
          onKey: (prop, mark) => keyedEvents.add((prop, mark)),
          onWords: (changed, {required live}) {
            words.add(Map.of(changed));
            if (changed.containsKey('v_text_styles')) stylesLive.add(live);
            if (changed.containsKey('v_text')) textLive.add(live);
            return true;
          },
          onAnimateAll: (_) {},
          together: (tells) => tells(),
          onRoute: onRoute ?? (_) {},
          onAim: (_) {},
        ),
        live: live,
        child: const InspectorPanel(width: 372, height: 900),
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: withOverlay
            ? Overlay(initialEntries: [OverlayEntry(builder: (_) => host)])
            : host,
      ),
    );
    await tester.pump();
  }

  Future<void> dragSize(WidgetTester tester) async {
    final size = find.text('Size');
    expect(size, findsOneWidget);
    await tester.dragFrom(tester.getCenter(size), const Offset(40, 0));
    await tester.pump();
  }

  testWidgets(
    'with letters selected, Size writes a range for those letters only',
    (tester) async {
      await mount(tester);
      expect(find.byKey(const ValueKey('text:box')), findsOneWidget);
      wordsPicked.value = (text: 'Hello', start: 1, end: 3);
      await tester.pump();
      await dragSize(tester);
      final styles = words.lastWhere(
        (w) => w.containsKey('v_text_styles'),
      )['v_text_styles']!;
      final m = RegExp(r'^1 2 font-size: ([0-9.]+)%$').firstMatch(styles);
      expect(m, isNotNull, reason: styles);
      expect(double.parse(m![1]!), greaterThan(100));
      expect(numbers.any((n) => n.containsKey('v_size')), isFalse);
      // The stage follows the drag: its steps come live, and only the last one closes it (one undo step).
      expect(stylesLive.where((l) => l), isNotEmpty);
      expect(stylesLive.last, isFalse);
      // No number was held, so no drop is told: an engine drops a held value, and with none held it refuses, which
      // undoes the step the words were told in.
      expect(drops, 0);
    },
  );

  testWidgets('with nothing selected, Size is the layer\'s', (tester) async {
    await mount(tester);
    await dragSize(tester);
    expect(numbers.any((n) => n.containsKey('v_size')), isTrue);
    expect(words.any((w) => w.containsKey('v_text_styles')), isFalse);
  });

  testWidgets('the box sets a range in its color', (tester) async {
    await mount(tester, styles: '1 2 color: #ff0000');
    final box = find.descendant(
      of: find.byKey(const ValueKey('text:box')),
      matching: find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_Editable',
      ),
    );
    final text = tester.renderObject<RenderEditable>(box).text!;
    final red = <String>[];
    text.visitChildren((span) {
      if (span is TextSpan &&
          span.text != null &&
          span.style?.color == const Color(0xffff0000)) {
        red.add(span.text!);
      }
      return true;
    });
    expect(red, ['el']);
  });

  testWidgets('the stage follows each key typed in the box, one undo step', (
    tester,
  ) async {
    await mount(tester);
    final box = find.descendant(
      of: find.byKey(const ValueKey('text:box')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(box, 'Hallo');
    await tester.pump();
    final typed = [
      for (final w in words)
        if (w['v_text'] != null) w['v_text'],
    ];
    expect(typed, contains('Hallo'), reason: 'told before the box is left');
    expect(textLive.last, isTrue);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(words.last['v_text'], 'Hallo');
    expect(textLive.last, isFalse);
    expect(drops, 0);
  });

  testWidgets(
    'with letters selected, Font shows the cleaned font name their range sets',
    (tester) async {
      await mount(tester, styles: "1 2 font-family: '/fonts/Range.ttf'");
      expect(find.text('Range'), findsNothing);
      expect(find.text('#FFFFFF'), findsNothing);
      expect(find.text('Default'), findsOneWidget);
      wordsPicked.value = (text: 'Hello', start: 1, end: 3);
      await tester.pump();
      expect(find.text('Range'), findsOneWidget);
      expect(find.byKey(const ValueKey('text:scope')), findsOneWidget);
      expect(find.text('2 ch'), findsOneWidget);
      // Reset button appears for styled selection and clears range styles in 1 tap.
      expect(find.byKey(const ValueKey('text:scope:reset')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('text:scope:reset')));
      await tester.pump();
      expect(words.last['v_text_styles'], '');
    },
  );

  testWidgets(
    'typesetting controls toggle direction/wrap on top bar and metrics/kinsoku/hanging/split in fold',
    (tester) async {
      await mount(tester);
      expect(find.text('Wrap at'), findsNothing);
      expect(find.byKey(const ValueKey('text:metrics')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('text:writing')));
      await tester.pump();
      expect(numbers.last['v_writing'], 1);

      await tester.tap(find.byKey(const ValueKey('text:wrap')));
      await tester.pump();
      expect(numbers.last['v_wrap'], 2);
      expect(find.text('Wrap at'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('text:details:open')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('text:metrics')));
      await tester.pump();
      expect(numbers.last['v_metrics'], 1);

      await tester.tap(find.byKey(const ValueKey('text:kinsoku')));
      await tester.pump();
      expect(numbers.last['v_kinsoku'], 1);

      await tester.tap(find.byKey(const ValueKey('text:hanging')));
      await tester.pump();
      expect(numbers.last['v_hanging'], 1);
    },
  );

  testWidgets(
    'missing-glyph notice renders when font lacks characters and routes to Fonts shelf on tap',
    (tester) async {
      final routes = <String>[];
      await mount(
        tester,
        text: 'Hello あい',
        file: '/fonts/Inter.ttf',
        lacks: 'Not in this font: あい. Shown in NotoSansJP',
        onRoute: routes.add,
      );
      expect(find.byKey(const ValueKey('text:lacks')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('text:lacks')));
      await tester.pump();
      expect(routes, contains(LinkTo.fonts.route));
    },
  );

  testWidgets(
    'composite class Reset clears @class rule while preserving other rules',
    (tester) async {
      await mount(
        tester,
        text: 'Hello あいう',
        styles: '@hiragana font-size: 88%\n@upper color: #ff0000',
      );
      await tester.tap(find.byKey(const ValueKey('text:class:hiragana')));
      await tester.pump();
      expect(find.byKey(const ValueKey('text:scope:reset')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('text:scope:reset')));
      await tester.pump();
      expect(words.last['v_text_styles'], '@upper color: #ff0000');
    },
  );

  testWidgets(
    'OpenType metadata exposes supported feature chips and variable axes',
    (tester) async {
      await mount(
        tester,
        file: '/fonts/NotoSansJP-VF.ttf',
        fontMeta: 'features: kern liga palt tnum jp04 vert\naxis: wght\tWeight\t100\t400\t900',
      );
      expect(find.text('Weight'), findsOneWidget);
      expect(find.byKey(const ValueKey('text:details:open')), findsOneWidget);
      expect(find.byKey(const ValueKey('text:ot:tnum')), findsNothing);

      // Open the Type Details popover and switch to the OpenType (`OT`) tab.
      await tester.tap(find.byKey(const ValueKey('text:details:open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('text:details:tab:openType')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('text:ot:tnum')), findsOneWidget);
      expect(find.byKey(const ValueKey('text:ot:jp04')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('text:ot:tnum')));
      await tester.pump();
      expect(words.last['v_font_features'], 'tnum');

      await tester.tap(find.byKey(const ValueKey('text:ot:jp04')));
      await tester.pump();
      expect(words.last['v_font_features'], 'tnum jp04');

      await tester.tap(find.byKey(const ValueKey('text:ot:tnum')));
      await tester.pump();
      expect(words.last['v_font_features'], 'jp04');
    },
  );

  testWidgets(
    'extreme range font-size is clamped inside the preview box so it never bleeds out',
    (tester) async {
      await mount(tester, styles: '0 5 font-size: 1200%');
      final box = find.descendant(
        of: find.byKey(const ValueKey('text:box')),
        matching: find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_Editable',
        ),
      );
      final render = tester.renderObject<RenderEditable>(box);
      var maxFontSize = 0.0;
      render.text!.visitChildren((span) {
        if (span is TextSpan && span.style?.fontSize != null) {
          if (span.style!.fontSize! > maxFontSize) {
            maxFontSize = span.style!.fontSize!;
          }
        }
        return true;
      });
      expect(maxFontSize, lessThanOrEqualTo(26.0));
      expect(
        tester.getSize(find.byKey(const ValueKey('text:box'))).height,
        lessThanOrEqualTo(84.0),
      );
    },
  );

  testWidgets(
    'selecting a composite character class scopes Size to @hiragana without touching layer Size',
    (tester) async {
      await mount(tester, text: 'Hello あいう');
      await tester.tap(find.byKey(const ValueKey('text:class:hiragana')));
      await tester.pump();
      expect(find.text('かな font'), findsOneWidget);

      await dragSize(tester);
      final styles = words.lastWhere(
        (w) => w.containsKey('v_text_styles'),
      )['v_text_styles']!;
      expect(styles, startsWith('@hiragana font-size: '));
      expect(numbers.any((n) => n.containsKey('v_size')), isFalse);
    },
  );

  testWidgets(
    'composite class footer auto-detects Korean Hangul and hides for single-script text',
    (tester) async {
      await mount(tester, text: 'Motolii 안녕 2026');
      expect(find.byKey(const ValueKey('text:class:hangul')), findsOneWidget);
      expect(find.byKey(const ValueKey('text:class:upper')), findsOneWidget);
      expect(find.byKey(const ValueKey('text:class:digit')), findsOneWidget);
      expect(find.byKey(const ValueKey('text:class:kanji')), findsNothing);
      expect(find.byKey(const ValueKey('text:class:hiragana')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('text:class:hangul')));
      await tester.pump();
      expect(find.text('한글 font'), findsOneWidget);
      await dragSize(tester);
      final styles = words.lastWhere(
        (w) => w.containsKey('v_text_styles'),
      )['v_text_styles']!;
      expect(styles, startsWith('@hangul font-size: '));

      // Single-script text omits character-class chips while keeping the scope footer (`All`, `+ /…/`).
      await mount(tester, text: 'あいうえお');
      expect(find.byKey(const ValueKey('text:class:all')), findsOneWidget);
      expect(find.byKey(const ValueKey('text:class:hiragana')), findsNothing);
      expect(find.byKey(const ValueKey('text:regex:add')), findsOneWidget);
    },
  );

  testWidgets(
    'OpenType fold exposes arbitrary font features (ss09, cv12, frac) with font-supplied UI labels',
    (tester) async {
      await mount(
        tester,
        file: '/fonts/Custom-VF.ttf',
        fontMeta:
            'features: kern palt frac ss09 cv12\n'
            'feature: ss09\tOpen four\n'
            'feature: cv12\tSingle-story a\n'
            'axis: wght\tWeight\t100\t400\t900',
      );
      await tester.tap(find.byKey(const ValueKey('text:details:open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('text:details:tab:openType')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('text:ot:frac')), findsOneWidget);
      expect(find.byKey(const ValueKey('text:ot:ss09')), findsOneWidget);
      expect(find.byKey(const ValueKey('text:ot:cv12')), findsOneWidget);
      expect(find.text('Open four'), findsOneWidget);
      expect(find.text('Single-story a'), findsOneWidget);
      // Internal / notebook-managed tags are not duplicated in the fold.
      expect(find.byKey(const ValueKey('text:ot:palt')), findsNothing);
      expect(find.byKey(const ValueKey('text:ot:kern')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('text:ot:ss09')));
      await tester.pump();
      expect(words.last['v_font_features'], 'ss09');
    },
  );

  testWidgets(
    'composite footer uses engine-detected ICU4X classes for arbitrary Unicode scripts',
    (tester) async {
      await mount(
        tester,
        text: 'Hello नमस्ते',
        textClasses: (_) =>
            'upper\tABC\tUppercase Latin\n'
            'lower\tabc\tLowercase Latin\n'
            'devanagari\tन\tDevanagari',
      );
      expect(
        find.byKey(const ValueKey('text:class:devanagari')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('text:class:devanagari')));
      await tester.pump();
      expect(find.text('न font'), findsOneWidget);
      expect(textClassPicked.value, 'devanagari');

      // One-click exit (`×`) clears composite class scope and returns to whole-layer editing.
      await tester.tap(find.byKey(const ValueKey('text:scope:exit')));
      await tester.pump();
      expect(textClassPicked.value, isNull);
      expect(find.byKey(const ValueKey('text:scope')), findsNothing);
    },
  );

  testWidgets(
    'inline regex input normalizes pattern, highlights matching runes, scopes Size, and triggers fx',
    (tester) async {
      final fxScopes = <String?>[];
      await mount(
        tester,
        text: 'Price 2026 USD',
        styles: r'@/USD/ color: #00ff00',
        hasTextStyleExpr: true,
        onTextStyleExpr: fxScopes.add,
      );
      expect(find.byKey(const ValueKey(r'text:regex:/USD/')), findsOneWidget);
      expect(find.byKey(const ValueKey('text:style:fx')), findsOneWidget);

      // Add a new regex rule inline (`\d+` auto-normalizes to `/\d+/`).
      await tester.tap(find.byKey(const ValueKey('text:regex:add')));
      await tester.pump();
      final field = find.descendant(
        of: find.byKey(const ValueKey('text:regex:field')),
        matching: find.byType(EditableText),
      );
      await tester.enterText(field, r'\d+');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();

      expect(textClassPicked.value, r'/\d+/');
      expect(find.text(r'/\d+/ font'), findsOneWidget);

      // Matching runes ('2026') are highlighted inside the notebook box.
      final box = find.descendant(
        of: find.byKey(const ValueKey('text:box')),
        matching: find.byWidgetPredicate(
          (w) => w.runtimeType.toString() == '_Editable',
        ),
      );
      final highlighted = <String>[];
      tester.renderObject<RenderEditable>(box).text!.visitChildren((span) {
        if (span is TextSpan &&
            span.text != null &&
            span.style?.backgroundColor != null) {
          highlighted.add(span.text!);
        }
        return true;
      });
      expect(highlighted, ['2026']);

      // Dragging Size writes `@/\d+/ font-size: ...%` while keeping existing regex rules.
      await dragSize(tester);
      final written = words.lastWhere(
        (w) => w.containsKey('v_text_styles'),
      )['v_text_styles']!;
      expect(written, contains(r'@/USD/ color: #00ff00'));
      expect(written, contains(r'@/\d+/ font-size: '));

      // Tapping `fx` forwards the active regex scope to the host action.
      await tester.tap(find.byKey(const ValueKey('text:style:fx')));
      await tester.pump();
      expect(fxScopes, [r'/\d+/']);
    },
  );

  testWidgets(
    'scoped selection exposes OpenType discretionary ligatures and alternate glyph picker',
    (tester) async {
      await mount(
        tester,
        text: '辻fi',
        file: '/fonts/NotoSansJP-Regular.otf',
        fontMeta: 'features: dlig salt jp90',
        fontAlternates: (_, sample) => sample == '辻'
            ? 'default\t0\t100\tM100 100 L900 100 L900 900 L100 900 Z\n'
                  'jp90\t1\t101\tM150 150 L850 150 L500 850 Z\n'
                  'salt\t2\t102\tM500 100 L900 500 L500 900 L100 500 Z'
            : '',
      );
      wordsPicked.value = (text: '辻fi', start: 0, end: 1);
      await tester.pump();

      // Inline alternate glyph picker renders and applies `'jp90' 1` to the selected character.
      expect(find.byKey(const ValueKey('text:alternates')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('text:alt:jp90:1')));
      await tester.pump();
      expect(
        words.last['v_text_styles'],
        contains("0 1 font-feature-settings: 'jp90' 1"),
      );

      // Scoped OpenType inside `⋯` popover writes discretionary ligatures into `text_styles`, not `font_features`.
      await tester.tap(find.byKey(const ValueKey('text:details:open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('text:ot:dlig')));
      await tester.pump();
      expect(
        words.last['v_text_styles'],
        contains("font-feature-settings: 'jp90' 1, 'dlig' 1"),
      );
    },
  );

  testWidgets(
    'Glyph Palette tab in Type Details popover browses unencoded glyphs and inserts direct glyph-id',
    (tester) async {
      await mount(
        tester,
        text: 'AB',
        file: '/fonts/Test.otf',
        withOverlay: true,
        fontGlyphs:
            (_, {int offset = 0, int limit = 64, bool unencodedOnly = false}) =>
                'total\t2\tunencoded\t1\n'
                '412\t\tM100 100 L900 100 L900 900 L100 900 Z',
      );
      await tester.tap(find.byKey(const ValueKey('text:details:open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('text:details:tab:glyphs')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('text:glyphs:body')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('text:glyph:412')));
      await tester.pump();
      final textWrite = words.lastWhere((w) => w.containsKey('v_text'));
      final stylesWrite = words.lastWhere(
        (w) => w.containsKey('v_text_styles'),
      );
      expect(textWrite['v_text'], 'AB◌');
      expect(stylesWrite['v_text_styles'], contains('2 1 glyph-id: 412'));
    },
  );

  testWidgets(
    'Type Details popover exposes Hyphen toggle and color-font CPAL Palette only when font has palettes',
    (tester) async {
      await mount(
        tester,
        text: 'Hello',
        file: '/fonts/ColorEmoji.ttf',
        fontMeta: 'features: liga\ncolor: colr\npalettes: 3',
      );
      await tester.tap(find.byKey(const ValueKey('text:details:open')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('text:hyphens')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('text:hyphens')));
      await tester.pump();
      expect(numbers.last['v_hyphens'], 1.0);

      expect(find.byKey(const ValueKey('text:palette')), findsOneWidget);
      await tester.tap(find.text('2'));
      await tester.pump();
      expect(numbers.last['v_font_palette'], 1.0);
    },
  );

  testWidgets(
    'Flow tab configures box shape silhouettes, wrap-around obstacles, and tab stops with leaders',
    (tester) async {
      await mount(tester, text: 'Item\t12.50', file: '/fonts/Noto.otf');
      await tester.tap(find.byKey(const ValueKey('text:details:open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('text:details:tab:flow')));
      await tester.pumpAndSettle();

      // Box shape -> Circle (index 1 silhouette)
      await tester.tap(find.byKey(const ValueKey('text:box_shape:1')));
      await tester.pump();
      expect(words.last['v_box_shape'], 'circle');

      // Avoid shape -> Left (index 2 silhouette)
      await tester.tap(find.byKey(const ValueKey('text:avoid_shape:2')));
      await tester.pump();
      expect(words.last['v_avoid_shape'], 'left');

      // Add a tab stop (defaults to 8R:.), type exact position 11.5em, and cycle leader to '-'
      await tester.tap(find.byKey(const ValueKey('text:tabs:add')));
      await tester.pump();
      expect(words.last['v_tab_stops'], '8R:.');

      await tester.tap(find.byKey(const ValueKey('text:tab:0:pos')));
      await tester.pump();
      final posField = find.descendant(
        of: find.byKey(const ValueKey('text:tab:0:pos')),
        matching: find.byType(EditableText),
      );
      await tester.enterText(posField, '11.5');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(words.last['v_tab_stops'], '11.5R:.');

      await tester.tap(find.byKey(const ValueKey('text:tab:0:leader')));
      await tester.pump();
      expect(words.last['v_tab_stops'], '11.5R:-');

      // Switch alignment to Decimal ('.')
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('text:tab:0:align')),
          matching: find.text('.'),
        ),
      );
      await tester.pump();
      expect(words.last['v_tab_stops'], '11.5D:-');

      // Remove tab stop
      await tester.tap(find.byKey(const ValueKey('text:tab:0:remove')));
      await tester.pump();
      expect(words.last['v_tab_stops'], '');
    },
  );

  testWidgets(
    'scoped selection exposes Ruby input, Emphasis dots cycle, and vertical Tatechuyoko',
    (tester) async {
      await mount(tester, text: '東京26', file: '/fonts/NotoSansJP-Regular.otf');
      // Switch to vertical mode so TCY also appears.
      await tester.tap(find.byKey(const ValueKey('text:writing')));
      await tester.pump();

      wordsPicked.value = (text: '東京26', start: 0, end: 2);
      await tester.pump();
      expect(find.byKey(const ValueKey('text:decor:strip')), findsOneWidget);

      // Enter Ruby reading -> writes `0 2 ruby: とうきょう`
      await tester.tap(find.byKey(const ValueKey('text:ruby:btn')));
      await tester.pump();
      final rubyField = find.descendant(
        of: find.byKey(const ValueKey('text:ruby:input')),
        matching: find.byType(EditableText),
      );
      await tester.enterText(rubyField, 'とうきょう');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(words.last['v_text_styles'], contains('0 2 ruby: とうきょう'));

      // Cycle Emphasis dots -> sesame
      await tester.tap(find.byKey(const ValueKey('text:emphasis:btn')));
      await tester.pump();
      expect(words.last['v_text_styles'], contains('emphasis: sesame'));

      // Toggle Tatechuyoko in vertical mode
      await tester.tap(find.byKey(const ValueKey('text:tcy:btn')));
      await tester.pump();
      expect(words.last['v_text_styles'], contains('tatechuyoko: 1'));
    },
  );

  testWidgets(
    'Backdrop strip toggles from footer Bg button and edits color & Block/Line mode',
    (tester) async {
      await mount(tester, text: 'Telop', file: '/fonts/Noto.otf');
      // Unset text_bg starts cleanly Off (no strip, no #FFFFFF leak).
      expect(find.byKey(const ValueKey('text:backdrop:strip')), findsNothing);

      // Click footer `Bg` toggle -> turns on Ink backdrop and reveals 2-row strip.
      await tester.tap(find.byKey(const ValueKey('text:backdrop:toggle')));
      await tester.pump();
      expect(words.last['v_text_bg'], '#16181DE6');
      expect(find.byKey(const ValueKey('text:backdrop:strip')), findsOneWidget);
      expect(find.byKey(const ValueKey('text:backdrop:hex')), findsOneWidget);

      // Switch to Per-line mode (index 1 icon).
      await tester.tap(find.byKey(const ValueKey('text:backdrop:mode:1')));
      await tester.pump();
      expect(numbers.last['v_text_bg_mode'], 1.0);

      // Click Lime swatch (index 4).
      await tester.tap(find.byKey(const ValueKey('text:backdrop:swatch:4')));
      await tester.pump();
      expect(words.last['v_text_bg'], '#B8E600E6');

      // Colors ↗ link exists for full palette/alpha picking.
      expect(
        find.byKey(const ValueKey('text:backdrop:colors')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Type Details popover applies Editorial balance, Jitter dice, Auto-fit, and Locale',
    (tester) async {
      await mount(tester, text: 'かな漢字', file: '/fonts/Noto.otf');
      await tester.tap(find.byKey(const ValueKey('text:details:open')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('text:auto_fit')));
      await tester.pump();
      expect(numbers.last['v_auto_fit'], 1.0);

      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('text:locale')),
          matching: find.text('JP'),
        ),
      );
      await tester.pump();
      expect(numbers.last['v_text_locale'], 1.0);

      await tester.tap(find.byKey(const ValueKey('text:balance:editorial')));
      await tester.pump();
      expect(words.last['v_text_styles'], contains('@hiragana font-size: 90%'));

      await tester.tap(find.byKey(const ValueKey('text:jitter:roll')));
      await tester.pump();
      expect(words.last['v_text_styles'], contains('font-size:'));
    },
  );

  testWidgets(
    'picking an alternate glyph preserves unrelated OpenType features on the selection',
    (tester) async {
      await mount(
        tester,
        text: '辻10',
        styles: "0 1 font-feature-settings: 'tnum' 1",
        file: '/fonts/NotoSansJP-Regular.otf',
        fontAlternates: (_, _) =>
            'default\t0\t100\tM0 0 L100 100 Z\n'
            'jp90\t1\t101\tM0 0 L200 200 Z',
      );
      wordsPicked.value = (text: '辻10', start: 0, end: 1);
      await tester.pump();

      await tester.tap(find.byKey(const ValueKey('text:alt:jp90:1')));
      await tester.pump();
      expect(
        words.last['v_text_styles'],
        contains("font-feature-settings: 'tnum' 1, 'jp90' 1"),
      );

      // Picking Default removes only the alternate group, keeping `tnum`.
      await tester.tap(find.byKey(const ValueKey('text:alt:default:0')));
      await tester.pump();
      expect(
        words.last['v_text_styles'],
        contains("font-feature-settings: 'tnum' 1"),
      );
      expect(words.last['v_text_styles'], isNot(contains('jp90')));
    },
  );

  testWidgets(
    'Smart Typography converts repeated tokens live in the editor and keeps them on blur',
    (tester) async {
      await mount(tester, text: '', file: '/fonts/Inter-Regular.ttf');
      await tester.tap(find.byKey(const ValueKey('text:details:open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('text:smart_type')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('text:details:close')));
      await tester.pumpAndSettle();

      final box = find.descendant(
        of: find.byKey(const ValueKey('text:box')),
        matching: find.byType(EditableText),
      );
      await tester.tap(box);
      await tester.pump();
      await tester.enterText(box, 'A -');
      await tester.pump();
      await tester.enterText(box, 'A ->');
      await tester.pump();
      expect(words.last['v_text'], 'A →');
      await tester.enterText(box, 'A → B -');
      await tester.pump();
      await tester.enterText(box, 'A → B ->');
      await tester.pump();
      expect(words.last['v_text'], 'A → B →');

      // Multi-keystroke long arrows (`--` -> `—`, then `>` -> `⟶`).
      await tester.enterText(box, 'A → B → -');
      await tester.pump();
      await tester.enterText(box, 'A → B → --');
      await tester.pump();
      expect(words.last['v_text'], 'A → B → —');
      await tester.enterText(box, 'A → B → —>');
      await tester.pump();
      expect(words.last['v_text'], 'A → B → ⟶');

      // Leaving focus must NOT revert smart-replaced text back to raw ASCII.
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      expect(words.last['v_text'], 'A → B → ⟶');
    },
  );

  test('prolonged sound mark ー inherits hiragana/katakana from preceding kana (Rust parity)', () {
    bool matchAt(String s, int i, String cls) =>
        charMatchesClassAt(s.runes.toList(), i, cls);

    expect(matchAt('あー', 1, 'hiragana'), isTrue);
    expect(matchAt('あー', 1, 'katakana'), isFalse);
    expect(matchAt('あー', 1, 'punct'), isFalse);
    for (var i = 2; i <= 4; i++) {
      expect(matchAt('ふぁーーー', i, 'hiragana'), isTrue);
      expect(matchAt('ふぁーーー', i, 'katakana'), isFalse);
    }
    expect(matchAt('アー', 1, 'katakana'), isTrue);
    expect(matchAt('アー', 1, 'hiragana'), isFalse);
    expect(matchAt('コーヒー', 1, 'katakana'), isTrue);
    expect(matchAt('コーヒー', 3, 'katakana'), isTrue);
    expect(matchAt('ー', 0, 'punct'), isTrue);
    expect(matchAt('ー', 0, 'katakana'), isFalse);
    expect(matchAt('漢字ー', 2, 'punct'), isTrue);
    expect(matchAt('漢字ー', 2, 'katakana'), isFalse);

    final hiraIds = detectedCharClasses('あーいーーー', '').map((c) => c.id);
    expect(hiraIds, isNot(contains('katakana')));
  });

  testWidgets(
    'TextNotebook shows text keyframe diamond when text is keyable and toggles v_text key',
    (tester) async {
      await mount(
        tester,
        text: 'Hello',
        keyMarks: const {'v_text': KeyframeState.off},
      );
      final keyBtn = find.byKey(const ValueKey('text:key'));
      expect(keyBtn, findsOneWidget);

      await tester.tap(keyBtn);
      await tester.pump();
      expect(keyedEvents, [('v_text', KeyframeState.at)]);

      await tester.tap(keyBtn);
      await tester.pump();
      expect(keyedEvents.last, ('v_text', KeyframeState.anim));
    },
  );
}
