// Tests for StrokeDetailsView (live dash ruler + Cap/Join icons) and StageAlignBar (hover guides + distribute gating).
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/fill/stroke_details_view.dart';
import 'package:motolii/inspector/inspector_scope.dart';
import 'package:motolii/inspector/inspector_state.dart'
    show KeyframeState, Kind;
import 'package:motolii/inspector/inspector_values.dart';
import 'package:motolii/inspector/rows/row_info.dart';
import 'package:motolii/workspace/stage/stage_align_bar.dart';
import 'package:motolii/workspace/state/workspace_controller.dart';

void main() {
  group('StrokeDetailsView', () {
    testWidgets('updates cap/join via geometry icons and scrubs dash ruler', (
      tester,
    ) async {
      final doc = InspectorValues(Kind.shape)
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

      expect(find.byKey(const ValueKey('stroke-dash-ruler')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('stroke-cap-1')));
      await tester.pump();
      expect(doc.get('v_cap'), 1.0);

      await tester.tap(find.byKey(const ValueKey('stroke-join-2')));
      await tester.pump();
      expect(doc.get('v_join'), 2.0);

      // Dragging the solid dash ruler pulls out a dash length > 0.
      final ruler = find.byKey(const ValueKey('stroke-dash-ruler'));
      await tester.drag(ruler, const Offset(40, 0));
      await tester.pump();
      expect(doc.get('v_dash'), greaterThan(0.0));
    });
  });

  group('StageAlignBar', () {
    testWidgets(
      'gates distribute icons at >=3 layers and reports hover guide',
      (tester) async {
        final ws = WorkspaceController();
        addTearDown(ws.dispose);
        ws.select(1);
        String? hovered;

        Widget buildBar() => Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: StageAlignBar(ws: ws, onHoverAlign: (h) => hovered = h),
          ),
        );

        await tester.pumpWidget(buildBar());
        expect(
          find.byKey(const ValueKey('ws-stage-align-left')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('ws-stage-align-across')),
          findsNothing,
        );

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await mouse.moveTo(
          tester.getCenter(find.byKey(const ValueKey('ws-stage-align-left'))),
        );
        await tester.pump();
        expect(hovered, 'left');

        // 3 selected layers unlocks distribute icons.
        ws.pickMany([1, 2, 3]);
        await tester.pumpWidget(buildBar());
        expect(
          find.byKey(const ValueKey('ws-stage-align-across')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('ws-stage-align-down')),
          findsOneWidget,
        );
      },
    );
  });
}
