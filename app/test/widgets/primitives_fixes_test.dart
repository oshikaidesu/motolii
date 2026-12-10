// Unit & widget tests for core primitive widget and skin fixes. Needs no engine.
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/code_colors.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/skin/theme.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/custom_ui/panel_node.dart';
import 'package:motolii/widgets/custom_ui/panel_renderer.dart';
import 'package:motolii/widgets/primitives/number_field.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart';
import 'package:motolii/widgets/primitives/mini_slider.dart';

Widget _app(Widget child) => WidgetsApp(
  color: const Color(0xFF000000),
  builder: (_, _) => Actions(
    actions: {DismissIntent: DoNothingAction()},
    child: Overlay(
      initialEntries: [
        OverlayEntry(
          builder: (_) => Center(child: SizedBox(width: 300, child: child)),
        ),
      ],
    ),
  ),
);

void main() {
  tearDown(() {
    Grey.shade.value = Shade.dark;
    ColorTheme.roles.value = const {};
    ColorTheme.shadeSaid.value = null;
  });

  testWidgets('TypedField shows placeholder when empty and hides when typed', (
    tester,
  ) async {
    String? result;
    await tester.pumpWidget(
      _app(
        TypedField(
          text: '',
          placeholder: 'Search...',
          style: TextStyles.name(Grey.g95),
          cursor: Grey.g95,
          standing: true,
          escapes: true,
          onDone: (s) => result = s,
        ),
      ),
    );
    expect(find.text('Search...'), findsOneWidget);
    await tester.tap(find.byType(TypedField));
    await tester.pump();
    tester.testTextInput.enterText('hello');
    await tester.pump();
    expect(find.text('Search...'), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(result, 'hello');
  });

  testWidgets('NumberField ignores Enter and Escape while IME is composing', (
    tester,
  ) async {
    double? typed;
    await tester.pumpWidget(
      _app(
        NumberField(
          value: () => 10,
          text: (v, _) => v.toStringAsFixed(0),
          onType: (v) => typed = v,
        ),
      ),
    );
    await tester.tap(find.byType(NumberField));
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsOneWidget);

    final editable = tester.widget<EditableText>(find.byType(EditableText));
    editable.controller.value = const TextEditingValue(
      text: '42',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 0, end: 2),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.byType(EditableText), findsOneWidget);
    expect(typed, isNull);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(find.byType(EditableText), findsOneWidget);

    editable.controller.value = const TextEditingValue(
      text: '42',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange.empty,
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.byType(EditableText), findsNothing);
    expect(typed, 42);
  });

  testWidgets('MiniSlider handles width <= 0 without NaN/Infinity', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        MiniSlider(
          values: const [0.5],
          width: 0,
          onChanged: (_) {},
          onChangeEnd: (_) {},
        ),
      ),
    );
    expect(find.byType(MiniSlider), findsOneWidget);
  });

  testWidgets(
    'PanelTreeView delegates toggle, select, section, and placeholder',
    (tester) async {
      final events = <(String, Object?, bool)>[];
      final root = PanelNode(
        type: 'column',
        children: const [
          PanelNode(
            type: 'toggle',
            id: 'en',
            label: 'Enable',
            boolValue: false,
          ),
          PanelNode(
            type: 'select',
            id: 'mode',
            stringValue: 'A',
            options: ['A', 'B', 'C'],
          ),
          PanelNode(
            type: 'select',
            id: 'many',
            stringValue: 'One',
            options: ['One', 'Two', 'Three', 'Four', 'Five'],
          ),
          PanelNode(
            type: 'section',
            title: 'Details',
            open: false,
            children: [PanelNode(type: 'text', text: 'Hidden body')],
          ),
          PanelNode(
            type: 'input',
            id: 'note',
            stringValue: '',
            placeholder: 'Type here',
          ),
          PanelNode(
            type: 'fader',
            id: 'gain',
            label: 'Gain',
            numValue: 0.5,
            min: 0,
            max: 1,
          ),
        ],
      );
      await tester.pumpWidget(
        _app(
          PanelTreeView(
            node: root,
            onAction: (id, value, {bool live = false}) =>
                events.add((id, value, live)),
          ),
        ),
      );
      expect(find.text('Type here'), findsOneWidget);
      expect(find.text('Hidden body'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('panel:toggle:en')));
      await tester.pump();
      expect(events.last, ('en', true, false));

      await tester.tap(find.byKey(const ValueKey('panel:opt:mode:B')));
      await tester.pump();
      expect(events.last, ('mode', 'B', false));

      expect(find.byKey(const ValueKey('panel:select:many')), findsOneWidget);

      await tester.tap(find.text('Details'));
      await tester.pumpAndSettle();
      expect(find.text('Hidden body'), findsOneWidget);
    },
  );

  testWidgets(
    'PanelTreeView XY pad commits dragged value without parent rebuild',
    (tester) async {
      final commits = <Map<String, Object?>>[];
      const root = PanelNode(
        type: 'xy',
        id: 'pos',
        label: 'Offset',
        x: 0.0,
        y: 0.0,
        min: -1.0,
        max: 1.0,
      );
      await tester.pumpWidget(
        _app(
          PanelTreeView(
            node: root,
            onAction: (id, value, {bool live = false}) {
              if (!live && value is Map<String, Object?>) commits.add(value);
            },
          ),
        ),
      );
      final pad = find.byKey(const ValueKey('panel:xy:pos'));
      await tester.drag(pad, const Offset(80, 20));
      await tester.pump();
      expect(commits, isNotEmpty);
      expect((commits.last['x'] as double), greaterThan(0.2));
    },
  );

  test('Skin tokens adapt dynamically on shade and role changes', () {
    Grey.shade.value = Shade.dark;
    final darkRule = const InspectorHairline().rule;
    final darkBg = darkCodeStyles['root']!.backgroundColor;

    Grey.shade.value = Shade.light;
    final lightRule = const InspectorHairline().rule;
    final lightBg = lightCodeStyles['root']!.backgroundColor;

    expect(darkRule, isNot(equals(lightRule)));
    expect(darkBg, isNot(equals(lightBg)));
    expect(lightCodeStyles['root']!.color, equals(Grey.g91));

    ColorTheme.roles.value = const {'Background': Color(0xFF102030)};
    final tinted = Grey.g15;
    ColorTheme.roles.value = const {'Background': Color(0xFF301010)};
    final retinted = Grey.g15;
    expect(tinted, isNot(equals(retinted)));
  });
}
