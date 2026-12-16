import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/skin/tokens.dart';
import 'package:motolii/widgets/gestures/ime_guard.dart';
import 'package:motolii/widgets/gestures/text_gestures.dart';
import 'package:motolii/widgets/primitives/mini_slider.dart';
import 'package:motolii/widgets/primitives/number_field.dart';

void main() {
  group('ImeGuard', () {
    test('blocks during composition and within post-confirm grace window', () {
      var now = DateTime(2026, 1, 1, 12, 0, 0, 0);
      final ctrl = TextEditingController();
      final guard = ImeGuard(
        controller: ctrl,
        postConfirmGrace: const Duration(milliseconds: 80),
        clock: () => now,
      );
      addTearDown(() {
        guard.dispose();
        ctrl.dispose();
      });

      expect(guard.isComposing, isFalse);
      expect(guard.recentlyConfirmed, isFalse);
      expect(guard.isActive, isFalse);

      // Start composing Japanese text ("にほん").
      ctrl.value = const TextEditingValue(
        text: 'にほん',
        selection: TextSelection.collapsed(offset: 3),
        composing: TextRange(start: 0, end: 3),
      );
      expect(guard.isComposing, isTrue);
      expect(guard.isActive, isTrue);

      // IME commits "日本" and clears composing right before macOS delivers Enter.
      ctrl.value = const TextEditingValue(
        text: '日本',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange.empty,
      );
      expect(guard.isComposing, isFalse);
      expect(guard.recentlyConfirmed, isTrue);
      expect(guard.isActive, isTrue);

      // Still guarded at +40ms.
      now = now.add(const Duration(milliseconds: 40));
      expect(guard.isActive, isTrue);

      // Allowed once grace window elapses (+80ms total).
      now = now.add(const Duration(milliseconds: 40));
      expect(guard.recentlyConfirmed, isFalse);
      expect(guard.isActive, isFalse);
    });

    test('subsequent non-composing edit clears post-confirm grace early', () {
      final now = DateTime(2026, 1, 1, 12, 0, 0, 0);
      final ctrl = TextEditingController();
      final guard = ImeGuard(controller: ctrl, clock: () => now);
      addTearDown(() {
        guard.dispose();
        ctrl.dispose();
      });

      ctrl.value = const TextEditingValue(
        text: 'あ',
        composing: TextRange(start: 0, end: 1),
      );
      ctrl.value = const TextEditingValue(
        text: '亜',
        composing: TextRange.empty,
      );
      expect(guard.isActive, isTrue);

      // Normal typing after confirm clears the grace flag immediately.
      ctrl.value = const TextEditingValue(
        text: '亜!',
        composing: TextRange.empty,
      );
      expect(guard.isActive, isFalse);
    });
  });

  testWidgets('TypedField does not exit on Escape while composing', (t) async {
    String? result = 'unset';
    final focus = FocusNode();
    addTearDown(focus.dispose);

    await t.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: TypedField(
          text: 'Hello',
          style: TextStyles.name(Grey.g95),
          cursor: Grey.g95,
          focusNode: focus,
          take: true,
          onDone: (said) => result = said,
        ),
      ),
    );
    await t.pump();
    expect(focus.hasFocus, isTrue);
    expect(isEditableTextFocused(), isTrue);

    final state = t.state<EditableTextState>(find.byType(EditableText));
    state.updateEditingValue(
      const TextEditingValue(
        text: 'こんにちは',
        selection: TextSelection.collapsed(offset: 5),
        composing: TextRange(start: 0, end: 5),
      ),
    );
    await t.pump();
    expect(isAnyImeComposing(), isTrue);

    await t.sendKeyDownEvent(LogicalKeyboardKey.escape);
    await t.sendKeyUpEvent(LogicalKeyboardKey.escape);
    await t.pump();

    // Still focused and did not cancel/commit the field while composing.
    expect(focus.hasFocus, isTrue);
    expect(result, 'unset');
  });

  testWidgets('NumberField ignores Enter and Escape while IME is composing', (
    tester,
  ) async {
    double? typed;
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF000000),
        builder: (_, _) => Actions(
          actions: {DismissIntent: DoNothingAction()},
          child: Center(
            child: SizedBox(
              width: 300,
              child: NumberField(
                value: () => 10,
                text: (v, _) => v.toStringAsFixed(0),
                onType: (v) => typed = v,
              ),
            ),
          ),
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
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: MiniSlider(
            values: const [0.5],
            width: 0,
            onChanged: (_) {},
            onChangeEnd: (_) {},
          ),
        ),
      ),
    );
    expect(find.byType(MiniSlider), findsOneWidget);
  });
}
