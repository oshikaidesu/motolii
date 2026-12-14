// Tests transparent Stage checkerboard toggle and Vism card preset save/apply/delete.
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/inspected_layer.dart';
import 'package:motolii/inspector/inspector_edits.dart';
import 'package:motolii/inspector/inspector_host.dart';
import 'package:motolii/inspector/inspector_snapshot.dart';
import 'package:motolii/inspector/inspector_state.dart';
import 'package:motolii/inspector/values_card.dart';
import 'package:motolii/skin/inspector_tokens.dart';
import 'package:motolii/storage/project/panel_presets_file.dart'
    show readPanelPresets, writePanelPresets;
import 'package:motolii/workspace/inspector_feed/custom_card_body.dart'
    show buildCardCustomContent;
import 'package:motolii/workspace/stage/selection_handles.dart'
    show edgeAxisForHandle, hitSelectionHandle, selectionHandles;
import 'package:motolii/workspace/stage/stage.dart';
import 'package:motolii/workspace/stage/stage_camera.dart';
import 'package:motolii/workspace/state/stage/art_scene.dart' show ArtBox;
import 'package:motolii/workspace/state/workspace_controller.dart';
import 'package:motolii/workspace/state/workspace_scope.dart';

import '../inspector/wgsl_card_fixture.dart' show wgslCard;

const _testParams = '''
struct Params {
  /// @label(Amount) @ui(bar) @range(0, 1) @default(0.5)
  js_vism_amount: f32,
}
''';

void main() {
  testWidgets('Stage View menu toggles alpha, rulers, navigator, and zoom', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(520, 480);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final ws = WorkspaceController();
    addTearDown(ws.dispose);

    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF000000),
        debugShowCheckedModeBanner: false,
        pageRouteBuilder: <T>(settings, builder) =>
            PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
        home: WorkspaceScope(ws: ws, child: const StagePane()),
      ),
    );
    await tester.pumpAndSettle();

    expect(ws.viewOf('stage.alpha', false), isFalse);
    expect(ws.viewOf('stage.overlay2d', true), isTrue);
    expect(ws.viewOf('stage.rulers', false), isFalse);
    expect(ws.viewOf('stage.navigator', false), isFalse);

    final viewMenu = find.byKey(const ValueKey('ws-stage-view'));
    expect(viewMenu, findsOneWidget);

    await tester.tap(viewMenu);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ws-stage-overlay2d')));
    await tester.pumpAndSettle();
    expect(ws.viewOf('stage.overlay2d', true), isFalse);

    await tester.tap(viewMenu);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ws-stage-overlay2d')));
    await tester.pumpAndSettle();
    expect(ws.viewOf('stage.overlay2d', true), isTrue);

    await tester.tap(viewMenu);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ws-stage-alpha')));
    await tester.pumpAndSettle();
    expect(ws.viewOf('stage.alpha', false), isTrue);

    await tester.tap(viewMenu);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ws-stage-alpha')));
    await tester.pumpAndSettle();
    expect(ws.viewOf('stage.alpha', false), isFalse);

    await tester.tap(viewMenu);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ws-stage-rulers')));
    await tester.pumpAndSettle();
    expect(ws.viewOf('stage.rulers', false), isTrue);

    await tester.tap(find.byKey(const ValueKey('ws-stage-zoom')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ws-stage-zoom-2')));
    await tester.pumpAndSettle();
    expect(ws.viewOf('stage.zoom', 0), 2);
  });

  testWidgets(
    'CameraView mounts interactive 2D edit surface and context menu',
    (tester) async {
      tester.view.physicalSize = const Size(480, 320);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final ws = WorkspaceController();
      addTearDown(ws.dispose);

      await tester.pumpWidget(
        WidgetsApp(
          color: const Color(0xFF000000),
          debugShowCheckedModeBanner: false,
          pageRouteBuilder: <T>(settings, builder) =>
              PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
          home: WorkspaceScope(ws: ws, child: const CameraView()),
        ),
      );
      await tester.pump();
      expect(find.text('2D Edit'), findsOneWidget);
      final surface = find.byKey(const ValueKey('ws-camera-view-surface'));
      expect(surface, findsOneWidget);

      // Secondary click on empty surface opens the shared empty stage context menu.
      final center = tester.getCenter(surface);
      final gesture = await tester.startGesture(
        center,
        buttons: kSecondaryButton,
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ws-menu')), findsOneWidget);
      expect(find.text('Add Adjustment Layer'), findsOneWidget);
    },
  );

  group('selection_handles hit-testing and edge axes', () {
    ArtBox boxAt(Offset c, Size size, {double angle = 0, Offset? anchor}) =>
        ArtBox(c, size, angle, anchor ?? c);

    test(
      'hits corners, sides, turn knob, and outside-corner rotation zone',
      () {
        final b = boxAt(const Offset(100, 100), const Size(100, 80));
        final h = selectionHandles((p) => p, b, knob: true);

        expect(hitSelectionHandle(h, h['corner 0']!), ('scale', 'corner 0'));
        expect(hitSelectionHandle(h, h['corner 2']!), ('scale', 'corner 2'));
        expect(hitSelectionHandle(h, h['side 0']!), ('edge', 'side 0'));
        expect(hitSelectionHandle(h, h['side 1']!), ('edge', 'side 1'));
        expect(hitSelectionHandle(h, h['turn']!), ('turn', 'turn'));

        // Outside top-left corner (50, 60) by (-11, -11): dist > 10px from corner,
        // inside the 14.58px outside-corner rotation zone.
        expect(hitSelectionHandle(h, h['corner 0']! + const Offset(-11, -11)), (
          'turn',
          'turn',
        ));
        // Beyond 14.58px outside corner -> no hit.
        expect(
          hitSelectionHandle(h, h['corner 0']! + const Offset(-18, -18)),
          isNull,
        );
        // Without turn knob, outside-corner zone does not trigger rotation.
        final noKnob = selectionHandles((p) => p, b, knob: false);
        expect(
          hitSelectionHandle(
            noKnob,
            noKnob['corner 0']! + const Offset(-11, -11),
          ),
          isNull,
        );
      },
    );

    test('prioritizes body center on tiny layers (< 24px)', () {
      final tiny = selectionHandles(
        (p) => p,
        boxAt(const Offset(50, 50), const Size(14, 14)),
        knob: true,
      );
      expect(hitSelectionHandle(tiny, const Offset(50, 50)), isNull);
      expect(hitSelectionHandle(tiny, const Offset(54, 50)), isNull);
      // Corner grab just outside the 6px center priority radius still scales.
      expect(
        hitSelectionHandle(tiny, tiny['corner 0']! + const Offset(-2, -2)),
        ('scale', 'corner 0'),
      );
    });

    test('handles anchor pivot gating and crop handles', () {
      final centered = selectionHandles(
        (p) => p,
        boxAt(const Offset(100, 100), const Size(100, 80)),
        knob: true,
      );
      expect(hitSelectionHandle(centered, const Offset(100, 100)), isNull);
      expect(
        hitSelectionHandle(centered, const Offset(100, 100), allowAnchor: true),
        isNull,
      );
      expect(
        hitSelectionHandle(
          centered,
          const Offset(100, 100),
          allowAnchor: true,
          altPressed: true,
        ),
        ('pivot', 'anchor'),
      );

      final offsetAnchor = selectionHandles(
        (p) => p,
        boxAt(
          const Offset(100, 100),
          const Size(100, 80),
          anchor: const Offset(125, 100),
        ),
        knob: true,
      );
      expect(
        hitSelectionHandle(
          offsetAnchor,
          const Offset(125, 100),
          allowAnchor: true,
        ),
        ('pivot', 'anchor'),
      );

      final cropped = selectionHandles(
        (p) => p,
        boxAt(const Offset(100, 100), const Size(120, 100)),
        knob: true,
        crop: const [0.1, 0.1, 0.1, 0.1],
      );
      expect(hitSelectionHandle(cropped, cropped['crop 0']!), (
        'crop 0',
        'crop 0',
      ));
      expect(hitSelectionHandle(cropped, cropped['crop c1']!), (
        'crop c1',
        'crop c1',
      ));
    });

    test('edgeAxisForHandle computes unit resize axes including rotation', () {
      final aligned = selectionHandles(
        (p) => p,
        boxAt(const Offset(100, 100), const Size(100, 80)),
        knob: true,
      );
      final left = edgeAxisForHandle(aligned, 'side 0')!;
      final top = edgeAxisForHandle(aligned, 'side 1')!;
      final right = edgeAxisForHandle(aligned, 'side 2')!;
      final bottom = edgeAxisForHandle(aligned, 'side 3')!;
      expect(left.dx, closeTo(-1, 1e-6));
      expect(left.dy, closeTo(0, 1e-6));
      expect(top.dx, closeTo(0, 1e-6));
      expect(top.dy, closeTo(-1, 1e-6));
      expect(right.dx, closeTo(1, 1e-6));
      expect(right.dy, closeTo(0, 1e-6));
      expect(bottom.dx, closeTo(0, 1e-6));
      expect(bottom.dy, closeTo(1, 1e-6));

      // Rotated 90° clockwise: side 2 (originally right) now points down (0, 1).
      final rotated = selectionHandles(
        (p) => p,
        boxAt(const Offset(100, 100), const Size(100, 80), angle: math.pi / 2),
        knob: true,
      );
      final rotRight = edgeAxisForHandle(rotated, 'side 2')!;
      expect(rotRight.dx, closeTo(0, 1e-6));
      expect(rotRight.dy, closeTo(1, 1e-6));

      expect(edgeAxisForHandle(aligned, 'corner 0'), isNull);
      expect(edgeAxisForHandle(aligned, 'side 9'), isNull);
    });
  });

  testWidgets('Vism card saves, applies, and deletes user presets live', (
    tester,
  ) async {
    const cardName = 'VismLivePresetCardTest';
    writePanelPresets(cardName, const {});
    addTearDown(() => writePanelPresets(cardName, const {}));

    final written = <String, double>{};
    final decl = wgslCard(
      cardName,
      _testParams,
      toneOf: () => InspectorSkin.toneBlend,
    );
    final live =
        ValueNotifier<(Map<String, double>, Map<String, KeyframeState>)>((
          const {},
          const {},
        ));
    addTearDown(live.dispose);

    // Pre-save one preset so the chip bar appears on the card.
    writePanelPresets(cardName, {
      'Preset 1': {'amount': 0.85},
    });

    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xFF000000),
        debugShowCheckedModeBanner: false,
        pageRouteBuilder: <T>(settings, builder) =>
            PageRouteBuilder<T>(pageBuilder: (c, _, _) => builder(c)),
        home: InspectorHost(
          layer: InspectedLayer(
            kind: LayerKind.shape,
            title: 'Layer',
            cards: [decl],
            movable: [cardName],
          ),
          snapshot: const InspectorSnapshot(
            numbers: {'v_js_vism_amount': 0.25},
          ),
          actions: CardActions(
            cardCustomContent: (context, card) => card.name == cardName
                ? buildCardCustomContent(context, card, (
                    uiFile: '$cardName.ui.js',
                    render: (_) => jsonEncode({
                      'ok': true,
                      'ui': {'type': 'text', 'text': 'Custom Vism'},
                    }),
                    action: (_, _) => '{"ok":true,"result":{}}',
                    liveSignal: null,
                    contextExtra: null,
                    applyOps: null,
                  ))
                : null,
          ),
          edits: InspectorEdits(
            onValues: (m, {required live}) => written.addAll(m),
            onDrop: () {},
            onKey: (_, _) {},
            onWords: (_, {required live}) => true,
            onAnimateAll: (_) {},
            together: (tells) => tells(),
            onRoute: (_) {},
            onAim: (_) {},
          ),
          live: live,
          child: ValuesCard(decl),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Tap saved preset chip -> applies 0.85 back to v_js_vism_amount.
    final presetChip = find.byKey(
      const ValueKey('vism-preset:$cardName:Preset 1'),
    );
    expect(presetChip, findsOneWidget);
    await tester.tap(presetChip);
    await tester.pumpAndSettle();
    expect(written['v_js_vism_amount'], closeTo(0.85, 1e-6));

    // Delete preset chip -> clears persisted preset and hides the bar.
    await tester.tap(
      find.byKey(const ValueKey('vism-preset-del:$cardName:Preset 1')),
    );
    await tester.pumpAndSettle();
    expect(readPanelPresets(cardName), isEmpty);
    expect(presetChip, findsNothing);
  });
}
