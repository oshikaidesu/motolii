// Tests for StrokeDetailsView (geometric Cap/Join icons + labeled Dash/Gap/Offset fields).
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/cards/fill/stroke_details_view.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart'
    show KeyframeState, LayerKind;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';

void main() {
  group('StrokeDetailsView', () {
    testWidgets('updates cap/join via geometry icons and labels dash fields', (
      tester,
    ) async {
      final doc = InspectorValues(LayerKind.shape)
        ..str('v_stroke', '#F2C94C')
        ..set('v_cap', 0)
        ..set('v_join', 0)
        ..set('v_dash', 0)
        ..set('v_dash_gap', 8)
        ..set('v_dash_offset', 0);
      addTearDown(doc.dispose);

      const details = [
        Parameter(
          id: 'cap',
          label: 'Cap',
          look: ParameterLook.choice,
          options: ['butt', 'round', 'square'],
        ),
        Parameter(
          id: 'join',
          label: 'Join',
          look: ParameterLook.choice,
          options: ['miter', 'round', 'bevel'],
        ),
        Parameter(
          id: 'dash',
          label: 'Dash',
          look: ParameterLook.bar,
          def: 0,
          min: 0,
          max: 100,
          dec: 0,
        ),
        Parameter(
          id: 'dash_gap',
          label: 'Gap',
          look: ParameterLook.bar,
          def: 0,
          min: 0,
          max: 100,
          dec: 0,
        ),
        Parameter(
          id: 'dash_offset',
          label: 'Offset',
          look: ParameterLook.bipolar,
          def: 0,
          min: -100,
          max: 100,
          dec: 0,
        ),
      ];

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: InspectorScope(
            doc: doc,
            tick: 0,
            child: RowInfo(
              keys: KeyframeState.off,
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: 280,
                  child: StrokeDetailsView(
                    doc: doc,
                    colorId: 'v_stroke',
                    details: details,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('Dash'), findsOneWidget);
      expect(find.text('Gap'), findsOneWidget);
      expect(find.text('Offset'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('stroke-cap-1')));
      await tester.pump();
      expect(doc.get('v_cap'), 1.0);

      await tester.tap(find.byKey(const ValueKey('stroke-join-2')));
      await tester.pump();
      expect(doc.get('v_join'), 2.0);
    });
  });
}
