// Verifies GroupBody mask segmented control (Off/Mask/Exclude) and Timeline compositing role badges.
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart';
import 'package:motolii/inspector/controls/parameter_inference.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_panel.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/skin/tokens.dart';
import 'package:motolii/workspace/state/layer.dart' as ws_layer;
import 'package:motolii/workspace/timeline/timeline_labels.dart';
import 'package:motolii/workspace/timeline/timeline_paint.dart';

CardDeclaration _groupCard() => CardDeclaration.fromParams('Group', const [
  Parameter(
    id: 'group_apply',
    label: 'Apply',
    look: ParameterLook.choice,
    min: 0,
    max: 1,
    def: 0,
    options: ['composite', 'each'],
  ),
  Parameter(
    id: 'group_mask',
    label: 'Mask',
    look: ParameterLook.choice,
    min: 0,
    max: 2,
    def: 0,
    options: ['none', 'mask', 'exclude'],
  ),
  Parameter(
    id: 'group_links',
    label: 'Links',
    look: ParameterLook.choice,
    min: 0,
    max: 0,
    def: 0,
  ),
], toneOf: () => Grey.g56);

void main() {
  testWidgets(
    'GroupBody keeps Composite desk minimal and dynamically unfolds Mask / Each controls on demand',
    (tester) async {
      tester.view.physicalSize = const Size(372, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final live =
          ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
            const {},
            const {},
          ));
      addTearDown(live.dispose);
      final written = <Map<String, double>>[];

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(size: Size(372, 600)),
            child: InspectorHost(
              layer: InspectedLayer(
                kind: LayerKind.shape,
                title: 'Group 1',
                cards: [_groupCard()],
              ),
              snapshot: const InspectorSnapshot(
                numbers: {'v_group_apply': 0, 'v_group_mask': 0},
              ),
              actions: const CardActions(),
              edits: InspectorEdits(
                onValues: (m, {required live}) => written.add(Map.of(m)),
                onDrop: () {},
                onKey: (_, _) {},
                onWords: (_, {required live}) => true,
                onAnimateAll: (_) {},
                together: (tells) => tells(),
                onRoute: (_) {},
                onAim: (_) {},
              ),
              live: live,
              child: const InspectorPanel(width: 372, height: 600),
            ),
          ),
        ),
      );
      await tester.pump();

      // Plain Composite group stays 1 row: Mask segmented bar and Each link tools are hidden.
      expect(
        find.byKey(const ValueKey('group-apply-composite')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('group-apply-each')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-mask-toggle')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-mask-none')), findsNothing);
      expect(find.byKey(const ValueKey('group-link-add')), findsNothing);

      // Tapping Mask toggle enables Mask and unfolds Off | Mask | Exclude.
      await tester.tap(find.byKey(const ValueKey('group-mask-toggle')));
      await tester.pumpAndSettle();
      expect(written.last['v_group_mask'], 1.0);
      expect(find.byKey(const ValueKey('group-mask-none')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-mask-mask')), findsOneWidget);
      expect(find.byKey(const ValueKey('group-mask-exclude')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('group-mask-exclude')));
      await tester.pumpAndSettle();
      expect(written.last['v_group_mask'], 2.0);

      // Tapping Off collapses the mask bar back to a single clean row.
      await tester.tap(find.byKey(const ValueKey('group-mask-none')));
      await tester.pumpAndSettle();
      expect(written.last['v_group_mask'], 0.0);
      expect(find.byKey(const ValueKey('group-mask-none')), findsNothing);

      // Switching to Each unfolds Link layer / property controls dynamically.
      await tester.tap(find.byKey(const ValueKey('group-apply-each')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('group-link-add')), findsOneWidget);
    },
  );

  testWidgets(
    'TimelineLabelRow shows quiet Mask/Excl/Each group badges and Copy Background thumbnail',
    (tester) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TimelineLabelRow(
                  index: 0,
                  depth: 0,
                  row: const TimelineRow(
                    id: 1,
                    name: 'Title Mask',
                    kind: ws_layer.LayerKind.group,
                    inF: 0,
                    outF: 120,
                    keys: [],
                    picked: {},
                    groupCount: 2,
                    groupRole: 'Mask',
                  ),
                  hidden: false,
                  solo: false,
                  lanes: true,
                  onLanes: () {},
                  onSelect: () {},
                  onEye: () {},
                  onSolo: () {},
                  onLock: () {},
                  clip: false,
                  onClip: () {},
                ),
                TimelineLabelRow(
                  index: 1,
                  depth: 0,
                  row: const TimelineRow(
                    id: 2,
                    name: 'Wave Lens',
                    kind: ws_layer.LayerKind.shape,
                    form: 'circle',
                    copyBehind: true,
                    inF: 0,
                    outF: 120,
                    keys: [],
                    picked: {},
                  ),
                  hidden: false,
                  solo: false,
                  lanes: null,
                  onLanes: () {},
                  onSelect: () {},
                  onEye: () {},
                  onSolo: () {},
                  onLock: () {},
                  clip: false,
                  onClip: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Mask · 2'), findsOneWidget);
      expect(find.text('Wave Lens'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TimelineLabelRow hides inactive row icons at rest, reveals them on hover, and keeps active flags visible',
    (tester) async {
      double opacityOf(Key key) {
        final f = find.descendant(
          of: find.byKey(key),
          matching: find.byType(AnimatedOpacity),
        );
        return tester.widget<AnimatedOpacity>(f.first).opacity;
      }

      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: SizedBox(
            width: 280,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TimelineLabelRow(
                  index: 0,
                  depth: 0,
                  row: const TimelineRow(
                    id: 10,
                    name: 'Calm Layer',
                    kind: ws_layer.LayerKind.shape,
                    inF: 0,
                    outF: 120,
                    keys: [],
                    picked: {},
                  ),
                  hidden: false,
                  solo: false,
                  lanes: null,
                  onLanes: () {},
                  onSelect: () {},
                  onEye: () {},
                  onSolo: () {},
                  onLock: () {},
                  clip: false,
                  onClip: () {},
                  onMenu: (_) {},
                ),
                TimelineLabelRow(
                  index: 1,
                  depth: 0,
                  row: const TimelineRow(
                    id: 11,
                    name: 'Locked & Clipped',
                    kind: ws_layer.LayerKind.shape,
                    inF: 0,
                    outF: 120,
                    keys: [],
                    picked: {},
                    locked: true,
                  ),
                  hidden: true,
                  solo: false,
                  lanes: null,
                  onLanes: () {},
                  onSelect: () {},
                  onEye: () {},
                  onSolo: () {},
                  onLock: () {},
                  clip: true,
                  onClip: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      // Default row keeps all inactive controls hidden at rest.
      expect(opacityOf(const ValueKey('ws-tl-eye-10')), 0.0);
      expect(opacityOf(const ValueKey('ws-tl-solo-10')), 0.0);
      expect(opacityOf(const ValueKey('ws-tl-lock-10')), 0.0);
      expect(opacityOf(const ValueKey('ws-tl-clip-10')), 0.0);
      expect(opacityOf(const ValueKey('ws-tl-more-10')), 0.0);

      // Active exceptions (hidden, locked, clipped) remain visible at rest.
      expect(opacityOf(const ValueKey('ws-tl-eye-11')), 1.0);
      expect(opacityOf(const ValueKey('ws-tl-lock-11')), 1.0);
      expect(opacityOf(const ValueKey('ws-tl-clip-11')), 1.0);
      expect(opacityOf(const ValueKey('ws-tl-solo-11')), 0.0);

      // Hovering the calm row smoothly reveals all its action icons.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.text('Calm Layer')));
      await tester.pumpAndSettle();

      expect(opacityOf(const ValueKey('ws-tl-eye-10')), 1.0);
      expect(opacityOf(const ValueKey('ws-tl-solo-10')), 1.0);
      expect(opacityOf(const ValueKey('ws-tl-lock-10')), 1.0);
      expect(opacityOf(const ValueKey('ws-tl-clip-10')), 1.0);
      expect(opacityOf(const ValueKey('ws-tl-more-10')), 1.0);
    },
  );
}
