// Tests transparent Stage checkerboard toggle and Vism card preset save/apply/delete.
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:motolii/inspector/card_actions.dart';
import 'package:motolii/inspector/card_declaration.dart' show CardDeclaration;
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
import 'package:motolii/workspace/stage/stage.dart';
import 'package:motolii/workspace/stage/stage_camera.dart';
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

  testWidgets('CameraView mounts interactive 2D edit surface', (tester) async {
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
    expect(
      find.byKey(const ValueKey('ws-camera-view-surface')),
      findsOneWidget,
    );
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
