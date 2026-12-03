// Tests for A/B version bookmarks and the modified-value 1-click revert dot on InspectorNumberField.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/controls/inspector_number_field.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart'
    show KeyframeState, Kind;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

void main() {
  group('WorkspaceVersions', () {
    test('tracks baseline, pins, and slot capacity cleanly', () {
      final ws = WorkspaceController();
      addTearDown(ws.dispose);
      final v = ws.versions;

      expect(v.baseStep, 0);
      expect(v.activeLabel, 'Saved');
      expect(v.hasEdits, isFalse);

      // Explicit custom pin works even at step 0.
      final pinned = v.pin('Baseline');
      expect(pinned, isNotNull);
      expect(v.bookmarks.length, 1);
      expect(v.hasEdits, isTrue);

      v.resetForProject();
      expect(v.bookmarks, isEmpty);
      expect(v.activeLabel, 'Saved');
    });
  });

  group('InspectorNumberField 1-click revert dot', () {
    testWidgets('appears only when modified and resets to default on click', (
      tester,
    ) async {
      final doc = InspectorValues(Kind.shape)..set('v_blur', 0.0);
      addTearDown(doc.dispose);

      const param = Parameter(
        id: 'blur',
        label: 'Blur',
        look: ParameterLook.bar,
        def: 0.0,
        min: 0.0,
        max: 100.0,
        unit: 'px',
        dec: 1,
      );

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: InspectorScope(
            doc: doc,
            tick: 0,
            child: const RowInfo(
              keys: KeyframeState.off,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 140,
                  height: 44,
                  child: InspectorNumberField(
                    param,
                    id: 'v_blur',
                    caption: 'Blur',
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('revert:v_blur')), findsNothing);

      // Modify parameter away from default.
      doc.set('v_blur', 24.0);
      await tester.pump();
      expect(find.byKey(const ValueKey('revert:v_blur')), findsOneWidget);

      // 1-click revert restores default and hides the dot.
      await tester.tap(find.byKey(const ValueKey('revert:v_blur')));
      await tester.pump();
      expect(doc.get('v_blur'), 0.0);
      expect(find.byKey(const ValueKey('revert:v_blur')), findsNothing);
    });
  });
}
