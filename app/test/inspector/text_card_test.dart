// Core contract smokes for the Text card: selection live v_text_styles + 1 Undo,
// live typing with commit on unfocus, and @class/regex scope routing. Needs no engine.
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart'
    show textClassPicked, wordsPicked;

import 'wgsl_card_fixture.dart' show wgslCard;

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
}
''';

void main() {
  late List<Map<String, double>> numbers;
  late List<Map<String, String>> words;
  late List<bool> stylesLive;
  late List<bool> textLive;
  late int drops;

  Future<void> mount(
    WidgetTester tester, {
    String text = 'Hello',
    String styles = '',
    bool hasTextStyleExpr = false,
    void Function(String?)? onTextStyleExpr,
  }) async {
    numbers = [];
    words = [];
    stylesLive = [];
    textLive = [];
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
          words: {'v_text': text, 'v_text_styles': styles},
        ),
        actions: CardActions(
          hasTextStyleExpr: hasTextStyleExpr,
          onTextStyleExpr: onTextStyleExpr,
        ),
        edits: InspectorEdits(
          onValues: (changed, {required live}) => numbers.add(Map.of(changed)),
          onDrop: () => drops++,
          onKey: (_, _) {},
          onWords: (changed, {required live}) {
            words.add(Map.of(changed));
            if (changed.containsKey('v_text_styles')) stylesLive.add(live);
            if (changed.containsKey('v_text')) textLive.add(live);
            return true;
          },
          onAnimateAll: (_) {},
          together: (tells) => tells(),
          onRoute: (_) {},
          onAim: (_) {},
        ),
        live: live,
        child: const InspectorPanel(width: 372, height: 900),
      ),
    );
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Overlay(initialEntries: [OverlayEntry(builder: (_) => host)]),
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
    'with letters selected, Size writes live v_text_styles and commits in 1 undo step',
    (tester) async {
      await mount(tester);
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
      expect(stylesLive.where((l) => l), isNotEmpty);
      expect(stylesLive.last, isFalse);
      expect(drops, 0);
    },
  );

  testWidgets('live typing updates stage on each key and commits on blur', (
    tester,
  ) async {
    await mount(tester);
    final box = find.descendant(
      of: find.byKey(const ValueKey('text:box')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(box, 'Hallo');
    await tester.pump();
    expect(words.any((w) => w['v_text'] == 'Hallo'), isTrue);
    expect(textLive.last, isTrue);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(words.last['v_text'], 'Hallo');
    expect(textLive.last, isFalse);
    expect(drops, 0);
  });

  testWidgets(
    'inline @class/regex scope normalizes pattern, highlights matching runes, scopes Size, and triggers fx',
    (tester) async {
      final fxScopes = <String?>[];
      await mount(
        tester,
        text: 'Price 2026 USD',
        styles: r'@/USD/ color: #00ff00',
        hasTextStyleExpr: true,
        onTextStyleExpr: fxScopes.add,
      );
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

      await dragSize(tester);
      final written = words.lastWhere(
        (w) => w.containsKey('v_text_styles'),
      )['v_text_styles']!;
      expect(written, contains(r'@/USD/ color: #00ff00'));
      expect(written, contains(r'@/\d+/ font-size: '));

      await tester.tap(find.byKey(const ValueKey('text:style:fx')));
      await tester.pump();
      expect(fxScopes, [r'/\d+/']);
    },
  );
}
